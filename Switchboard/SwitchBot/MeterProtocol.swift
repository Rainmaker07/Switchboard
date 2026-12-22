import Foundation

/// Byte layout of the history stored inside SwitchBot thermometers.
///
/// SwitchBot doesn't document this. It follows the community work in
/// github.com/UzukiLab/SwitchBot.Meter.Web (MIT), OpenWonderLabs/python-host issue 41, and the notes
/// at github.com/calvincramer/co2-switch-bot-ble-ctrl for the CO2 model.
/// Only read commands are sent; nothing on the thermometer is changed.
enum MeterProtocol {
    /// CO2 models use longer commands and records that include CO2.
    enum Dialect { case standard, co2 }

    struct Slot: Equatable, Sendable {
        var number: UInt8
        var newest: Int
        var count: Int
        var interval: Int
        /// Newer models use 4-byte record numbers instead of 2.
        var wide: Bool

        func time(of index: Int) -> Int { newest - (count - 1 - index) * interval }
    }

    static func listSlots(_ d: Dialect) -> [UInt8] {
        d == .co2 ? [0x57, 0x0F, 0x69, 0x08, 0x01] : [0x57, 0x0F, 0x3A]
    }

    static func slotInfo(_ d: Dialect, _ slot: UInt8) -> [UInt8] {
        d == .co2 ? [0x57, 0x0F, 0x69, 0x08, 0x02, slot] : [0x57, 0x0F, 0x3B, slot]
    }

    static func readRecords(_ d: Dialect, _ slot: Slot, index: Int, count: Int) -> [UInt8] {
        var command: [UInt8] = d == .co2 ? [0x57, 0x0F, 0x69, 0x08, 0x03] : [0x57, 0x0F, 0x3C]
        command.append(slot.number)
        let width = slot.wide || d == .co2 ? 4 : 2
        for shift in stride(from: (width - 1) * 8, through: 0, by: -8) { command.append(UInt8((index >> shift) & 0xFF)) }
        command.append(UInt8(count))
        return command
    }

    static func parseSlotList(_ d: Dialect, _ reply: [UInt8]) -> [UInt8] {
        guard reply.count > 2, reply[0] == 1 else { return [] }
        var numbers = Array(reply.dropFirst(2))
        if d == .co2 { numbers = Array(numbers.prefix(Int(reply[1] & 0x0F))) }
        var seen = Set<UInt8>()
        return numbers.filter { seen.insert($0).inserted }
    }

    private static func bigEndian(_ bytes: [UInt8], _ start: Int, _ length: Int) -> Int {
        bytes[start..<start + length].reduce(0) { $0 << 8 | Int($1) }
    }

    static func parseSlot(_ number: UInt8, _ reply: [UInt8]) -> Slot? {
        guard reply.count >= 13, reply[0] == 1 else { return nil }
        let wide = reply.count >= 15
        let count = bigEndian(reply, 9, wide ? 4 : 2)
        let interval = bigEndian(reply, wide ? 13 : 11, 2)
        guard count > 0, count < 2_000_000, interval > 0 else { return nil }
        return Slot(number: number, newest: bigEndian(reply, 5, 4), count: count, interval: interval, wide: wide)
    }

    /// Decodes a reply to `readRecords`. Records come in pairs that share a byte for the decimals.
    static func records(_ d: Dialect, _ reply: [UInt8]) -> [(temperature: Double, humidity: Double, co2: Int?)] {
        guard reply.first == 1 else { return [] }
        let body = Array(reply.dropFirst())
        let size = d == .co2 ? 9 : 5
        func temperature(_ whole: UInt8, _ tenth: UInt8) -> Double {
            let value = Double(Int(whole & 0x7F) * 10 + Int(tenth)) / 10
            return whole & 0x80 != 0 ? value : -value
        }
        var out: [(Double, Double, Int?)] = []
        for i in stride(from: 0, through: body.count - size, by: size) {
            let g = Array(body[i..<i + size])
            if d == .co2 {
                out.append((temperature(g[0], g[2] >> 4), Double(g[1] & 0x7F), bigEndian(g, 5, 2)))
                out.append((temperature(g[3], g[2] & 0x0F), Double(g[4] & 0x7F), bigEndian(g, 7, 2)))
            } else {
                out.append((temperature(g[0], g[2] >> 4), Double(g[1] & 0x7F), nil))
                out.append((temperature(g[3], g[2] & 0x0F), Double(g[4] & 0x7F), nil))
            }
        }
        return out
    }

    /// The first record to ask for when everything up to `synced` is already saved. Always even.
    static func firstIndex(of slot: Slot, after synced: Int?) -> Int {
        guard let synced else { return 0 }
        let missing = max((slot.newest - synced) / slot.interval + 2, 0)
        let start = max(slot.count - missing, 0)
        return start - start % 2
    }

    /// Whether Bluetooth manufacturer data belongs to the device with this cloud id. The data starts with
    /// SwitchBot's company id (0x0969), followed by the device's MAC address.
    static func matches(manufacturerData: Data, deviceID: String) -> Bool {
        let bytes = [UInt8](manufacturerData)
        guard bytes.count >= 8, bytes[0] == 0x69, bytes[1] == 0x09 else { return false }
        let mac = bytes[2..<8].map { String(format: "%02X", $0) }
        let id = deviceID.uppercased()
        return mac.joined() == id || mac.reversed().joined() == id
    }
}
