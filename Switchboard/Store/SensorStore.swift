import SwiftUI
import Observation

/// SwitchBot thermometers: current values from the cloud, history from Bluetooth, CSV files and
/// the values seen while the app is open. History is kept on the phone, and read only when it is looked at.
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
    /// What came of the last download or import, for each thermometer.
    private(set) var messages: [String: String] = [:]
    private(set) var nearby: [String: [NearbyMeter]] = [:]
    private(set) var alerts: [String: ClimateAlert] = [:]

    /// Gets the account's other devices.
    @ObservationIgnored weak var home: HomeStore? {
        didSet { home?.alsoRefresh = { [weak self] in await self?.refreshIfOlder(than: 30) } }
    }

    private var client: SwitchBotClient?
    @ObservationIgnored private var bluetooth: MeterBluetooth?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private let folder: URL
    /// Counts the changes to each history file, to notice one made while the file was being read.
    @ObservationIgnored private var changes: [String: Int] = [:]

    private static let alertsKey = "climateAlerts"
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

    private func loadAlerts() {
        alerts = UserDefaults.standard.data(forKey: Self.alertsKey)
            .flatMap { try? JSONDecoder().decode([String: ClimateAlert].self, from: $0) } ?? [:]
    }

    private func restore() {
        loadAlerts()  // also without an account, so that connecting again doesn't overwrite them
        guard let saved = SwitchBotClient.saved else { return }
        client = saved
        connected = true
        thermometers = Keychain.decode([Thermometer].self, Thermometer.listKey) ?? []
        statuses = Keychain.decode([String: SensorStatus].self, Thermometer.statusesKey) ?? [:]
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
        loadAlerts()
    }

    func connect(token: String, secret: String) async throws {
        let client = SwitchBotClient(token: token, secret: secret)
        let list = try await client.devices().compactMap(\.thermometer)
        leaveDemo()
        home?.leaveDemo()  // don't mix real thermometers with demo lights
        self.client = client
        Keychain.set(token, for: HomeStore.switchBotTokenAccount)
        Keychain.set(secret, for: HomeStore.switchBotSecretAccount)
        connected = true
        error = nil
        setList(list)
        lastRefresh = .distantPast  // in case a refresh for the previous account is still finishing
        await refresh()
        start()
        home?.startPolling()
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
        [HomeStore.switchBotTokenAccount, HomeStore.switchBotSecretAccount, Thermometer.listKey, Thermometer.statusesKey].forEach(Keychain.delete)
        Task { [home] in await home?.updateSwitchBot(nil, []) }
    }

    private func setList(_ list: [Thermometer]) {
        thermometers = list
        Keychain.encode(list, for: Thermometer.listKey)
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

    /// For coming back to the app: lights and locks may have been changed elsewhere meanwhile.
    func refreshIfOlder(than seconds: TimeInterval) async {
        if connected, Date().timeIntervalSince(lastRefresh) >= seconds { await refresh() }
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
            let devices = try await client.devices()
            guard client == self.client else { return }
            let list = devices.compactMap(\.thermometer)
            if list != thermometers { setList(list) }
            let others = Task { [home] in await home?.updateSwitchBot(client, devices) }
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
            Keychain.encode(statuses, for: Thermometer.statusesKey)
            await checkAlerts()
            await others.value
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
        if (status.temperature ?? 0) == 0, (status.humidity ?? 0) == 0 {
            // The cloud has nothing (no hub in range), so keep the last reading and its date.
            status.temperature = statuses[id]?.temperature
            status.humidity = statuses[id]?.humidity
            status.date = statuses[id]?.date ?? status.date
            statuses[id] = status
            return
        }
        statuses[id] = status
        if let t = status.temperature {
            add([Sample(time: Int(status.date.timeIntervalSince1970), temperature: t,
                        humidity: status.humidity, co2: status.co2)], to: id)
        }
    }

    // MARK: Alerts

    func setAlert(_ alert: ClimateAlert, for id: String) {
        alerts[id] = alert.isEmpty ? nil : alert
        saveAlerts()
    }

    private func saveAlerts() {
        if !isDemo { UserDefaults.standard.set(try? JSONEncoder().encode(alerts), forKey: Self.alertsKey) }
    }

    /// Warns about readings that crossed a limit.
    private func checkAlerts() async {
        var warnings: [(String, String)] = []
        for meter in thermometers {
            // An old reading says nothing about now.
            guard var alert = alerts[meter.id], let status = statuses[meter.id], status.date.timeIntervalSinceNow > -900 else { continue }
            warnings += alert.check(status, unit: home?.layout.temperatureUnit ?? TemperatureUnit()).map { (home?.layout.names[meter.id] ?? meter.name, $0) }
            if alerts[meter.id] != alert { alerts[meter.id] = alert }
        }
        saveAlerts()
        for (name, text) in warnings { await Notifications.warn(name, text) }
    }

    // MARK: History

    private func file(_ id: String) -> URL {
        folder.appending(path: id.filter { $0.isLetter || $0.isNumber } + ".history")
    }

    /// Reads a history file, and tidies it up if many readings in it have been replaced by newer ones.
    private nonisolated static func read(_ url: URL) -> History {
        guard let data = try? Data(contentsOf: url) else { return History() }
        let history = History(data: data)
        let tidy = history.encoded()
        if data.count > tidy.count + 12_000 { try? tidy.write(to: url, options: .atomic) }
        return history
    }

    /// Reads the history of a thermometer, if that hasn't happened yet.
    func loadHistory(_ id: String) async {
        guard !isDemo else { return }
        let url = file(id)
        while histories[id] == nil {
            let version = changes[id]
            let loaded = await withCheckedContinuation { done in
                Self.disk.async { done.resume(returning: Self.read(url)) }
            }
            if changes[id] == version, histories[id] == nil { histories[id] = loaded }
        }
    }

    /// Adds readings and saves them. `synced` marks how far the Bluetooth download has got; it is
    /// only remembered once the readings are safely stored.
    func add(_ samples: [Sample], to id: String, synced: Int? = nil) {
        guard let last = samples.max(by: { $0.time < $1.time }) else { return }
        histories[id]?.merge(samples)
        if let status = statuses[id], status.temperature == nil || last.date > status.date {
            statuses[id]?.temperature = last.temperature
            statuses[id]?.humidity = last.humidity
            statuses[id]?.date = last.date
        }
        guard !isDemo else { return }
        changes[id, default: 0] += 1
        let url = file(id)
        Self.disk.async { [folder] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try History.append(samples, to: url)
                if let synced { Self.save(String(synced), Self.syncedKey, id) }
            } catch {}
        }
    }

    /// Adds the readings from a CSV file exported by the SwitchBot app.
    func importCSV(_ url: URL, into id: String) {
        messages[id] = "Importing…"
        Task {
            do {
                let samples = try await Task.detached { try HistoryCSV.read(url) }.value
                add(samples, to: id)
                messages[id] = "Imported \(samples.count) readings."
            } catch {
                messages[id] = error.localizedDescription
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

    func clearMessage(_ id: String) {
        messages[id] = nil
        nearby[id] = nil
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    func downloadHistory(_ meter: Thermometer, picked: UUID? = nil) {
        guard download == nil, !isDemo else { return }
        download = Download(deviceID: meter.id)
        clearMessage(meter.id)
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
                messages[meter.id] = count == 0 ? "Already up to date." : "Downloaded \(count) readings."
            } catch is CancellationError {
                messages[meter.id] = "Stopped. What arrived is saved."
            } catch {
                messages[meter.id] = error.localizedDescription
                nearby[meter.id] = bluetooth.nearby
            }
            download = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
