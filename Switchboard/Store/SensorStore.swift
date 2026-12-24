import SwiftUI
import Observation

/// SwitchBot thermometers: current values from the cloud, history from Bluetooth, CSV files and
/// the values seen while the app is open. History is kept on the phone.
@Observable
@MainActor
final class SensorStore {
    struct Download: Equatable {
        var deviceID: String
        var done = 0
        var total = 0
        var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
    }

    private(set) var thermometers: [Thermometer] = []
    private(set) var statuses: [String: SensorStatus] = [:]
    private(set) var histories: [String: History] = [:]
    private(set) var connected = false
    private(set) var isDemo = false
    var error: String?
    private(set) var download: Download?
    private(set) var downloadMessage: String?
    private(set) var nearby: [NearbyMeter] = []

    private var client: SwitchBotClient?
    @ObservationIgnored private var bluetooth: MeterBluetooth?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private let folder: URL

    private static let tokenAccount = "switchBotToken"
    private static let secretAccount = "switchBotSecret"
    private static let listKey = "switchBotThermometers"
    private nonisolated static let syncedKey = "switchBotSynced"
    private nonisolated static let peripheralKey = "switchBotPeripherals"
    /// The cloud allows 10,000 requests a day; every 5 minutes is far below that.
    private static let interval: TimeInterval = 300
    private static let retryInterval: TimeInterval = 60
    /// Reads and writes the history files, in order and off the main thread.
    private static let disk = DispatchQueue(label: "thermometer.history", qos: .utility)

    init(demo: Bool = false, folder: URL? = nil) {
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: "thermometers")
        if demo { useDemo() }
    }

    static func make() -> SensorStore {
        if CommandLine.arguments.contains("-demo") { return SensorStore(demo: true) }
        let store = SensorStore()
        store.restore()
        return store
    }

    private func restore() {
        guard let token = Keychain.get(Self.tokenAccount), let secret = Keychain.get(Self.secretAccount) else { return }
        client = SwitchBotClient(token: token, secret: secret)
        connected = true
        if let data = UserDefaults.standard.data(forKey: Self.listKey),
           let list = try? JSONDecoder().decode([Thermometer].self, from: data) {
            thermometers = list
        }
        Task { await loadHistories() }
    }

    func useDemo() {
        guard !isDemo, !connected else { return }
        isDemo = true
        thermometers = DemoData.thermometers
        statuses = DemoData.statuses
        histories = DemoData.histories(now: Date())
    }

    func leaveDemo() {
        guard isDemo else { return }
        isDemo = false
        thermometers = []
        statuses = [:]
        histories = [:]
    }

    func connect(token: String, secret: String) async throws {
        let client = SwitchBotClient(token: token, secret: secret)
        let list = try await client.thermometers()
        leaveDemo()
        self.client = client
        Keychain.set(token, for: Self.tokenAccount)
        Keychain.set(secret, for: Self.secretAccount)
        connected = true
        error = nil
        setList(list)
        lastRefresh = .distantPast  // in case a refresh for the previous account is still finishing
        await refresh()
        start()
    }

    /// Forgets the account. The downloaded history stays on the phone.
    func disconnect() {
        cancelDownload()
        stop()
        client = nil
        connected = false
        thermometers = []
        statuses = [:]
        histories = [:]
        error = nil
        Keychain.delete(Self.tokenAccount)
        Keychain.delete(Self.secretAccount)
        UserDefaults.standard.removeObject(forKey: Self.listKey)
    }

    private func setList(_ list: [Thermometer]) {
        thermometers = list
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: Self.listKey)
    }

    // MARK: Current values

    func start() {
        guard connected, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshIfDue()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func refreshIfDue() async {
        if Date().timeIntervalSince(lastRefresh) >= Self.interval { await refresh() }
    }

    /// Runs one refresh at a time. It carries on if the caller goes away, e.g. when a pull-to-refresh is cancelled.
    func refresh() async {
        if let refreshTask { return await refreshTask.value }
        let task = Task {
            await performRefresh()
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func performRefresh() async {
        guard let client else { return }
        lastRefresh = Date()
        do {
            let list = try await client.thermometers()
            guard client == self.client else { return }
            if list != thermometers { setList(list) }
            await loadHistories()
            let results = await withTaskGroup(of: (String, Result<SensorStatus, Error>).self,
                                              returning: [(String, Result<SensorStatus, Error>)].self) { group in
                for id in list.map(\.id) {
                    group.addTask {
                        do { return (id, .success(try await client.status(id))) } catch { return (id, .failure(error)) }
                    }
                }
                var all: [(String, Result<SensorStatus, Error>)] = []
                for await result in group { all.append(result) }
                return all
            }
            guard client == self.client else { return }
            var failure: Error?
            for (id, result) in results {
                switch result {
                case .success(let status): record(status, for: id)
                case .failure(let error): failure = error
                }
            }
            report(failure)
        } catch {
            if client == self.client { report(error) }
        }
    }

    private func report(_ failure: Error?) {
        error = failure?.localizedDescription
        if failure != nil { lastRefresh = Date().addingTimeInterval(Self.retryInterval - Self.interval) }
    }

    private func record(_ new: SensorStatus, for id: String) {
        var status = new
        if (status.temperature ?? 0) == 0, (status.humidity ?? 0) == 0 {  // the cloud has nothing yet (no hub in range)
            status.temperature = nil
            status.humidity = nil
        }
        statuses[id] = status
        if let t = status.temperature {
            add([Sample(time: Int(status.date.timeIntervalSince1970), temperature: t,
                        humidity: status.humidity, co2: status.co2)], to: id)
        }
    }

    // MARK: History

    private func file(_ id: String) -> URL {
        folder.appending(path: id.filter { $0.isLetter || $0.isNumber } + ".history")
    }

    private nonisolated static func read(_ url: URL) -> History {
        (try? Data(contentsOf: url)).map { History(data: $0) } ?? History()
    }

    private func loadHistories() async {
        for id in thermometers.map(\.id) where histories[id] == nil {
            let url = file(id)
            let loaded = await withCheckedContinuation { done in
                Self.disk.async { done.resume(returning: Self.read(url)) }
            }
            if histories[id] == nil, thermometers.contains(where: { $0.id == id }) { histories[id] = loaded }
        }
    }

    /// Adds readings and saves them. `synced` marks how far the Bluetooth download has got; it is
    /// only remembered once the readings are safely stored.
    func add(_ samples: [Sample], to id: String, synced: Int? = nil) {
        guard !samples.isEmpty else { return }
        let url = file(id)
        var history = histories[id] ?? (isDemo ? History() : Self.disk.sync { Self.read(url) })
        history.merge(samples)
        histories[id] = history
        guard !isDemo else { return }
        Self.disk.async { [folder, history] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try history.encoded().write(to: url, options: .atomic)
                if let synced { Self.save(String(synced), Self.syncedKey, id) }
            } catch {}
        }
    }

    /// Adds the readings from a CSV file exported by the SwitchBot app.
    func importCSV(_ url: URL, into id: String) {
        downloadMessage = "Importing…"
        Task {
            do {
                let samples = try await Task.detached { try HistoryCSV.read(url) }.value
                add(samples, to: id)
                downloadMessage = "Imported \(samples.count) readings."
            } catch {
                downloadMessage = error.localizedDescription
            }
        }
    }

    // MARK: Bluetooth

    private func saved(_ key: String, _ id: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[id]
    }

    private nonisolated static func save(_ value: String, _ key: String, _ id: String) {
        var all = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        all[id] = value
        UserDefaults.standard.set(all, forKey: key)
    }

    func clearDownloadMessage() {
        downloadMessage = nil
        nearby = []
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    func downloadHistory(_ meter: Thermometer, picked: UUID? = nil) {
        guard download == nil, !isDemo else { return }
        download = Download(deviceID: meter.id)
        downloadMessage = nil
        nearby = []
        let bluetooth = self.bluetooth ?? MeterBluetooth()
        self.bluetooth = bluetooth
        let known = saved(Self.peripheralKey, meter.id).flatMap(UUID.init(uuidString:))
        let synced = saved(Self.syncedKey, meter.id).flatMap { Int($0) }
        UIApplication.shared.isIdleTimerDisabled = true  // a locked phone would interrupt the download
        downloadTask = Task {
            var count = 0
            var newest = synced ?? 0
            do {
                let peripheral = try await bluetooth.download(
                    deviceID: meter.id, dialect: meter.measuresCO2 ? .co2 : .standard, picked: picked, known: known,
                    after: synced
                ) { samples, done, total in
                    count += samples.count
                    newest = max(newest, samples.last?.time ?? 0)
                    // Saved as we go, so that an interrupted download carries on where it stopped.
                    self.add(samples, to: meter.id, synced: newest)
                    self.download = Download(deviceID: meter.id, done: done, total: total)
                }
                Self.save(peripheral.uuidString, Self.peripheralKey, meter.id)
                downloadMessage = count == 0 ? "Already up to date." : "Downloaded \(count) readings."
            } catch is CancellationError {
                downloadMessage = "Stopped. What arrived is saved."
            } catch {
                downloadMessage = error.localizedDescription
                nearby = bluetooth.nearby
            }
            download = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
