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
    struct CT: Decodable { let mirek: Int?; let mirek_valid: Bool? }
    let id: String
    let owner: HueRef
    let metadata: HueMeta
    let on: On?
    let dimming: Dimming?
    let color: ColorBlock?
    let color_temperature: CT?
}

struct HueRoomDTO: Decodable {
    let id: String
    let metadata: HueMeta
    let children: [HueRef]
    let services: [HueRef]
}

struct HueSceneDTO: Decodable {
    let id: String
    let metadata: HueMeta
    let group: HueRef
}

struct HueSnapshot {
    var lights: [HueLightDTO]
    var rooms: [HueRoomDTO]
    var scenes: [HueSceneDTO]
    /// Ids of devices the bridge currently can't reach.
    var offlineDevices: Set<String> = []

    /// Joins the three resource lists into app models.
    func toRooms() -> [HueRoom] {
        rooms.map { room in
            let deviceIDs = Set(room.children.map(\.rid))
            let lights = self.lights
                .filter { deviceIDs.contains($0.owner.rid) }
                .map { dto -> HueLight in
                    let whiteMode = dto.color_temperature?.mirek_valid ?? false
                    return HueLight(
                        id: dto.id,
                        name: dto.metadata.name,
                        isOn: dto.on?.on ?? false,
                        brightness: dto.dimming?.brightness ?? 100,
                        xy: dto.color.map { XY(x: $0.xy.x, y: $0.xy.y) },
                        mirek: dto.color_temperature?.mirek ?? (dto.color_temperature != nil ? 366 : nil),
                        isWhiteMode: whiteMode,
                        online: !offlineDevices.contains(dto.owner.rid)
                    )
                }
            let scenes = self.scenes
                .filter { $0.group.rid == room.id }
                .map { HueScene(id: $0.id, name: $0.metadata.name) }
            return HueRoom(
                id: room.id,
                name: room.metadata.name,
                archetype: room.metadata.archetype ?? "other",
                groupedLightID: room.services.first(where: { $0.rtype == "grouped_light" })?.rid,
                lights: lights,
                scenes: scenes
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    init(host: String, appKey: String?) {
        self.host = host
        self.appKey = appKey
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
        let (data, _) = try await session.data(from: url("api/0/config"))
        return try JSONDecoder().decode(Config.self, from: data).bridgeid.lowercased()
    }

    // Pairing ---------------------------------------------------------------

    /// Registers this app with the bridge. The user must press the link button first.
    func pair() async throws -> String {
        var req = URLRequest(url: try url("api"))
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
        var req = URLRequest(url: try url("clip/v2/\(path)"))
        req.httpMethod = method
        req.setValue(appKey, forHTTPHeaderField: "hue-application-key")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HueError.badResponse("Bridge returned HTTP \(http.statusCode).")
        }
        return data
    }

    private func list<T: Decodable>(_ type: T.Type, _ resource: String) async throws -> [T] {
        let data = try await request("resource/\(resource)")
        return try JSONDecoder().decode(HueList<T>.self, from: data).data
    }

    /// Rooms and scenes change rarely, so they are fetched separately from the lights.
    func layout() async throws -> (rooms: [HueRoomDTO], scenes: [HueSceneDTO]) {
        async let rooms = list(HueRoomDTO.self, "room")
        async let scenes = list(HueSceneDTO.self, "scene")
        return try await (rooms, scenes)
    }

    func lights() async throws -> [HueLightDTO] { try await list(HueLightDTO.self, "light") }

    func offlineDevices() async throws -> Set<String> {
        struct Link: Decodable { let owner: HueRef; let status: String }
        return Set(try await list(Link.self, "zigbee_connectivity").filter { $0.status != "connected" }.map(\.owner.rid))
    }

    /// Listens to the bridge's event stream until it ends. Calls `onEvent` with nil once connected,
    /// then with each change the bridge reports.
    func watchEvents(_ onEvent: @escaping @MainActor (String?) -> Void) async throws {
        guard let appKey else { return }
        var req = URLRequest(url: try url("eventstream/clip/v2"), timeoutInterval: 3600)
        req.setValue(appKey, forHTTPHeaderField: "hue-application-key")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw HueError.badResponse("No event stream.") }
        await onEvent(nil)
        for try await line in bytes.lines where line.hasPrefix("data:") { await onEvent(line) }
    }

    func putLight(_ id: String, _ body: [String: Any]) async throws {
        _ = try await request("resource/light/\(id)", method: "PUT", body: body)
    }

    func putGroupedLight(_ id: String, _ body: [String: Any]) async throws {
        _ = try await request("resource/grouped_light/\(id)", method: "PUT", body: body)
    }

    func recallScene(_ id: String) async throws {
        _ = try await request("resource/scene/\(id)", method: "PUT", body: ["recall": ["action": "active"]])
    }
}
