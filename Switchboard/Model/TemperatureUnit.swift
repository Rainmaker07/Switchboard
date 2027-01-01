import Foundation

/// Degrees Celsius or Fahrenheit. Everything is kept in Celsius; only what is shown is converted.
struct TemperatureUnit: Equatable, Sendable {
    var fahrenheit = false

    var symbol: String { fahrenheit ? "°F" : "°C" }

    func value(_ celsius: Double) -> Double { fahrenheit ? celsius * 9 / 5 + 32 : celsius }
    func celsius(_ value: Double) -> Double { fahrenheit ? (value - 32) * 5 / 9 : value }

    /// "21.4°". With no digits given, whole numbers are written without a decimal.
    func text(_ celsius: Double, digits: Int? = 1) -> String {
        let shown = value(celsius)
        // A Celsius device shown in Fahrenheit has no use for decimals.
        let places = digits ?? (fahrenheit || shown == shown.rounded() ? 0 : 1)
        return String(format: "%.\(places)f°", shown)
    }
}
