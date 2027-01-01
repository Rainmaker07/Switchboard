import Foundation

// MARK: - Wire types (Hue CLIP API v2)

struct HueList<T: Decodable>: Decodable {
    let data: [T]
    let errors: [HueAPIError]?
}

struct HueAPIError: Decodable { let description: String }
struct HueRef: Decodable, Hashable { let rid: String; let rtype: String }
struct HueMeta: Decodable { let name: String; let archetype: String? }

struct HueLightDTO: Decodable {
    struct On: Decodable { let on: Bool }
    struct Dimming: Decodable { let brightness: Double }
    struct ColorBlock: Decodable { struct P: Decodable { let x: Double; let y: Double }; let xy: P }
    struct CT: Decodable {
        struct Schema: Decodable { let mirek_minimum: Int; let mirek_maximum: Int }
        let mirek: Int?; let mirek_valid: Bool?; let mirek_schema: Schema?
    }
    let id: String
    var id_v1: String?
    let owner: HueRef
    let metadata: HueMeta
    let on: On?
    let dimming: Dimming?
    let color: ColorBlock?
    let color_temperature: CT?
}

/// A room (its children are devices) or a zone (its children are lights).
struct HueRoomDTO: Decodable {
    let id: String
    var id_v1: String?
    let metadata: HueMeta
    let children: [HueRef]
    let services: [HueRef]
}

struct HueSceneDTO: Decodable {
    let id: String
    let metadata: HueMeta
    let group: HueRef
    struct Status: Decodable { let active: String? }
    var status: Status?

    struct Step: Decodable {
        struct Action: Decodable {
            struct Gradient: Decodable { struct Point: Decodable { let color: HueLightDTO.ColorBlock }; let points: [Point] }
            struct White: Decodable { let mirek: Int? }
            var on: HueLightDTO.On?
            var dimming: HueLightDTO.Dimming?
            var color: HueLightDTO.ColorBlock?
            var color_temperature: White?
            var gradient: Gradient?
        }
        let target: HueRef
        let action: Action
    }
    var actions: [Step]?

    var states: [String: SceneLightState]? {
        actions.map { steps in
            Dictionary(steps.map { step in
                let a = step.action, xy = (a.color ?? a.gradient?.points.first?.color)?.xy
                return (step.target.rid, SceneLightState(isOn: a.on?.on, brightness: a.dimming?.brightness,
                                                         xy: xy.map { XY(x: $0.x, y: $0.y) }, mirek: a.color_temperature?.mirek))
            }, uniquingKeysWith: { _, b in b })
        }
    }
}

/// What changes rarely and is therefore fetched separately from the lights.
struct HueLayout {
    var rooms: [HueRoomDTO]
    var zones: [HueRoomDTO]
    var scenes: [HueSceneDTO]
}

struct HueSnapshot {
    var lights: [HueLightDTO]
    var layout: HueLayout
    /// Ids of devices the bridge currently can't reach.
    var offlineDevices: Set<String> = []

    static let unsortedID = "hue-unassigned"

    /// Joins the lists into app models: rooms, then lights without a room, then zones.
    func toRooms() -> [Room] {
        var unassigned = lights
        func models(_ list: [HueRoomDTO], _ kind: Room.Kind) -> [Room] {
            list.map { room -> Room in
                let children = Set(room.children.map(\.rid))
                func belongs(_ l: HueLightDTO) -> Bool { children.contains(l.owner.rid) || children.contains(l.id) }
                if kind == .hue { unassigned.removeAll(where: belongs) }
                return Room(
                    id: room.id,
                    name: room.metadata.name,
                    archetype: room.metadata.archetype ?? "other",
                    groupedLightID: room.services.first { $0.rtype == "grouped_light" }?.rid,
                    lights: lights.filter(belongs).map(model),
                    scenes: layout.scenes.filter { $0.group.rid == room.id }.map {
                        HueScene(id: $0.id, name: $0.metadata.name, isActive: ($0.status?.active ?? "inactive") != "inactive",
                                 states: $0.states)
                    },
                    kind: kind,
                    bridgePath: room.id_v1
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        var result = models(layout.rooms, .hue)
        if !unassigned.isEmpty {
            result.append(Room(id: Self.unsortedID, name: "Other lights", archetype: "other", groupedLightID: nil,
                               lights: unassigned.map(model), scenes: [], kind: .unsorted))
        }
        return result + models(layout.zones, .zone)
    }

    private func model(_ dto: HueLightDTO) -> Light {
        Light(
            id: dto.id,
            name: dto.metadata.name,
            isOn: dto.on?.on ?? false,
            brightness: dto.dimming?.brightness ?? 100,
            xy: dto.color.map { XY(x: $0.xy.x, y: $0.xy.y) },
            mirek: dto.color_temperature.map { $0.mirek ?? 366 },
            isWhiteMode: dto.color_temperature?.mirek_valid ?? false,
            online: !offlineDevices.contains(dto.owner.rid),
            dimmable: dto.dimming != nil,
            kind: dto.metadata.archetype == "plug" ? .plug : .lamp,
            mirekRange: dto.color_temperature?.mirek_schema.flatMap {
                $0.mirek_minimum < $0.mirek_maximum ? $0.mirek_minimum...$0.mirek_maximum : nil
            } ?? 153...500,
            bridgePath: dto.id_v1
        )
    }
}

enum HueError: LocalizedError {
    case linkButtonNotPressed
    case badResponse(String)
    case noBridgeFound

    var errorDescription: String? {
        switch self {
        case .linkButtonNotPressed: return "Press the round link button on your Hue Bridge, then try again."
        case .badResponse(let s): return s
        case .noBridgeFound: return "No Hue Bridge found on this network."
        }
    }
}

// MARK: - Client

/// Talks to one Hue Bridge over its local HTTPS API.
/// The bridge presents a certificate from Signify's private CA, so server trust is
/// accepted for the configured bridge host only.
final class HueClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    let host: String
    private let appKey: String?
    /// Set once in `init`: requests run concurrently, so it must not be created on first use.
    private var session: URLSession!
    private static let timeout: TimeInterval = 8

    init(host: String, appKey: String?) {
        self.host = host
        self.appKey = appKey
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3600  // for the event stream; ordinary requests set their own
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           challenge.protectionSpace.host == host,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    // Addresses -------------------------------------------------------------

    /// Turns what someone typed ("http://192.168.1.2/ ") into a bare host.
    static func normalizedHost(_ text: String) -> String {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for scheme in ["https://", "http://"] where host.lowercased().hasPrefix(scheme) { host.removeFirst(scheme.count) }
        return String(host.prefix { $0 != "/" })
    }

    private func url(_ path: String) throws -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-:[]"))
        guard !host.isEmpty, host.unicodeScalars.allSatisfy(allowed.contains),
              let url = URL(string: "https://\(host)/\(path)") else {
            throw HueError.badResponse("\"\(host)\" is not a valid bridge address.")
        }
        return url
    }

    /// Ends the session, which otherwise keeps this client alive.
    func invalidate() { session.invalidateAndCancel() }

    // Discovery -------------------------------------------------------------

    struct Bridge: Decodable { let id: String; let internalipaddress: String }

    static func discover() async throws -> [Bridge] {
        let url = URL(string: "https://discovery.meethue.com")!
        let (data, _) = try await URLSession.shared.data(from: url)
        let bridges = try JSONDecoder().decode([Bridge].self, from: data)
        if bridges.isEmpty { throw HueError.noBridgeFound }
        return bridges
    }

    /// The bridge's permanent id, used to find it again if the router gives it a new address.
    func bridgeID() async throws -> String {
        struct Config: Decodable { let bridgeid: String }
        let (data, _) = try await session.data(for: URLRequest(url: url("api/0/config"), timeoutInterval: Self.timeout))
        return try JSONDecoder().decode(Config.self, from: data).bridgeid.lowercased()
    }

    // Pairing ---------------------------------------------------------------

    /// Registers this app with the bridge. The user must press the link button first.
    func pair() async throws -> String {
        var req = URLRequest(url: try url("api"), timeoutInterval: Self.timeout)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: ["devicetype": "switchboard#iphone"])
        let (data, _) = try await session.data(for: req)
        struct Item: Decodable {
            struct Success: Decodable { let username: String }
            struct Failure: Decodable { let type: Int; let description: String }
            let success: Success?
            let error: Failure?
        }
        let items = try JSONDecoder().decode([Item].self, from: data)
        if let key = items.first?.success?.username { return key }
        if items.first?.error?.type == 101 { throw HueError.linkButtonNotPressed }
        throw HueError.badResponse(items.first?.error?.description ?? "Pairing failed.")
    }

    // Resources -------------------------------------------------------------

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Data {
        guard let appKey else { throw HueError.badResponse("Not paired with a bridge.") }
        var req = URLRequest(url: try url("clip/v2/\(path)"), timeoutInterval: Self.timeout)
        req.httpMethod = method
        req.setValue(appKey, forHTTPHeaderField: "hue-application-key")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var (data, resp) = try await session.data(for: req)
        // The bridge turns requests away when many arrive at once, e.g. "all lights off" with many rooms.
        for pause in [0.4, 1.0, 2.0] {
            guard let status = (resp as? HTTPURLResponse)?.statusCode, status == 429 || status == 503 else { break }
            try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            (data, resp) = try await session.data(for: req)
        }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HueError.badResponse(http.statusCode == 403
                ? "The Hue Bridge no longer accepts this app. Disconnect it in Settings and pair again."
                : "Bridge returned HTTP \(http.statusCode).")
        }
        return data
    }

    private func list<T: Decodable>(_ type: T.Type, _ resource: String) async throws -> [T] {
        let data = try await request("resource/\(resource)")
        return try JSONDecoder().decode(HueList<T>.self, from: data).data
    }

    func layout() async throws -> HueLayout {
        async let rooms = list(HueRoomDTO.self, "room")
        async let zones = list(HueRoomDTO.self, "zone")
        async let scenes = list(HueSceneDTO.self, "scene")
        return try await HueLayout(rooms: rooms, zones: zones, scenes: scenes)
    }

    func lights() async throws -> [HueLightDTO] { try await list(HueLightDTO.self, "light") }

    func offlineDevices() async throws -> Set<String> {
        struct Link: Decodable { let owner: HueRef; let status: String }
        return Set(try await list(Link.self, "zigbee_connectivity").filter { $0.status != "connected" }.map(\.owner.rid))
    }

    /// The kinds of resource ("light", "room", …) that an event stream line says have changed.
    static func changedTypes(inEvent line: String) -> Set<String> {
        struct Event: Decodable {
            struct Change: Decodable { let type: String }
            let data: [Change]
        }
        let json = Data(line.dropFirst("data:".count).utf8)
        return Set(((try? JSONDecoder().decode([Event].self, from: json)) ?? []).flatMap(\.data).map(\.type))
    }

    /// Listens to the bridge's event stream until it ends. Calls `onEvent` with nil once connected,
    /// then with the kinds of resource that changed.
    func watchEvents(_ onEvent: @escaping @MainActor (Set<String>?) -> Void) async throws {
        guard let appKey else { return }
        var req = URLRequest(url: try url("eventstream/clip/v2"), timeoutInterval: 3600)
        req.setValue(appKey, forHTTPHeaderField: "hue-application-key")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw HueError.badResponse("No event stream.") }
        await onEvent(nil)
        for try await line in bytes.lines where line.hasPrefix("data:") {
            await onEvent(Self.changedTypes(inEvent: line))
        }
    }

    /// Changes a resource such as "light/<id>" or "grouped_light/<id>".
    func put(_ resource: String, _ body: [String: Any]) async throws {
        _ = try await request("resource/\(resource)", method: "PUT", body: body)
    }

    // Timers ----------------------------------------------------------------

    /// Asks the bridge to switch a light ("/lights/3") or room ("/groups/1") off later, which works without
    /// the phone. Only the bridge's older API can do this. Returns the id needed to cancel it.
    func scheduleOff(_ path: String, after seconds: Int) async throws -> String {
        guard let appKey else { throw HueError.badResponse("Not paired with a bridge.") }
        struct Item: Decodable { struct Success: Decodable { let id: String }; let success: Success? }
        var req = URLRequest(url: try url("api/\(appKey)/schedules"), timeoutInterval: Self.timeout)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: Self.scheduleBody(path, after: seconds, appKey: appKey))
        let (data, _) = try await session.data(for: req)
        guard let id = try JSONDecoder().decode([Item].self, from: data).first?.success?.id else {
            throw HueError.badResponse("The bridge didn't accept the timer.")
        }
        return id
    }

    static func scheduleBody(_ path: String, after seconds: Int, appKey: String) -> [String: Any] {
        let s = min(max(seconds, 1), 86_399)
        return ["name": "Switchboard timer",
                "localtime": String(format: "PT%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60),
                "command": ["address": "/api/\(appKey)\(path)" + (path.hasPrefix("/groups") ? "/action" : "/state"),
                            "method": "PUT", "body": ["on": false]] as [String: Any]]
    }

    func cancelSchedule(_ id: String) async throws {
        guard let appKey else { return }
        var req = URLRequest(url: try url("api/\(appKey)/schedules/\(id)"), timeoutInterval: Self.timeout)
        req.httpMethod = "DELETE"
        _ = try await session.data(for: req)
    }
}
