import Foundation

/// Limits for one thermometer. Each limit warns once, and again only after things were back to normal.
struct ClimateAlert: Codable, Equatable {
    var minTemperature: Double?
    var maxTemperature: Double?
    var minHumidity: Double?
    var maxHumidity: Double?
    /// The limits that are currently crossed.
    private(set) var active: Set<String> = []

    init(minTemperature: Double? = nil, maxTemperature: Double? = nil, minHumidity: Double? = nil, maxHumidity: Double? = nil) {
        self.minTemperature = minTemperature
        self.maxTemperature = maxTemperature
        self.minHumidity = minHumidity
        self.maxHumidity = maxHumidity
    }

    var isEmpty: Bool { [minTemperature, maxTemperature, minHumidity, maxHumidity].allSatisfy { $0 == nil } }

    /// The warnings to show for a new reading.
    mutating func check(_ status: SensorStatus, unit: TemperatureUnit = TemperatureUnit()) -> [String] {
        var warnings: [String] = []
        /// `sign` is 1 for an upper limit and -1 for a lower one.
        func test(_ key: String, _ value: Double?, _ limit: Double?, _ sign: Double, _ margin: Double,
                  isTemperature: Bool = false, _ text: (String, String) -> String) {
            guard let value, let limit else { active.remove(key); return }
            let over = (value - limit) * sign
            if over > 0, !active.contains(key) {
                active.insert(key)
                let shown = isTemperature ? unit : TemperatureUnit()
                warnings.append(text(String(format: "%.1f", shown.value(value)), String(format: "%g", (shown.value(limit) * 10).rounded() / 10)))
            } else if over <= -margin { active.remove(key) }
        }
        test("t+", status.temperature, maxTemperature, 1, 0.5, isTemperature: true) { "It is \($0)°, above your limit of \($1)°." }
        test("t-", status.temperature, minTemperature, -1, 0.5, isTemperature: true) { "It is \($0)°, below your limit of \($1)°." }
        test("h+", status.humidity, maxHumidity, 1, 2) { "Humidity is \($0)%, above your limit of \($1)%." }
        test("h-", status.humidity, minHumidity, -1, 2) { "Humidity is \($0)%, below your limit of \($1)%." }
        return warnings
    }
}
