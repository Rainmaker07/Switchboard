import Foundation

/// One reading of a thermometer.
struct Sample: Equatable, Sendable {
    /// Seconds since 1970.
    var time: Int
    var temperature: Double
    var humidity: Double?
    var co2: Int?

    var date: Date { Date(timeIntervalSince1970: TimeInterval(time)) }
}

enum Air {
    /// Dew point in °C (Magnus formula).
    static func dewPoint(_ t: Double, _ rh: Double) -> Double {
        let g = log(max(rh, 1) / 100) + 17.62 * t / (243.12 + t)
        return 243.12 * g / (17.62 - g)
    }

    /// Saturation vapour pressure in kPa.
    static func saturationPressure(_ t: Double) -> Double { 0.61078 * exp(17.27 * t / (t + 237.3)) }

    /// Vapour pressure deficit in kPa.
    static func vpd(_ t: Double, _ rh: Double) -> Double { saturationPressure(t) * (1 - rh / 100) }

    /// Grams of water per cubic metre of air.
    static func absoluteHumidity(_ t: Double, _ rh: Double) -> Double {
        saturationPressure(t) * rh * 10 * 2.1674 / (273.15 + t)
    }
}

/// History of one thermometer, stored in a compact file (12 bytes a reading; a year of
/// minute-by-minute readings is about 6 MB). Readings are merged by minute.
struct History: Equatable, Sendable {
    private(set) var samples: [Sample] = []

    /// Adds readings, replacing any from the same minute. Usually the new ones simply go at the end.
    mutating func merge(_ new: [Sample]) {
        let incoming = zip(new, new.dropFirst()).allSatisfy { $0.time <= $1.time } ? new : new.sorted { $0.time < $1.time }
        guard let first = incoming.first else { return }
        let split = index(ofMinute: first.time / 60)
        let tail = Array(samples[split...])
        samples.removeSubrange(split...)
        var i = 0
        for sample in incoming {
            while i < tail.count, tail[i].time / 60 <= sample.time / 60 { put(tail[i]); i += 1 }
            put(sample)
        }
        while i < tail.count { put(tail[i]); i += 1 }
    }

    private mutating func put(_ sample: Sample) {
        guard let last = samples.last, last.time / 60 == sample.time / 60 else { samples.append(sample); return }
        var merged = sample
        merged.humidity = sample.humidity ?? last.humidity
        merged.co2 = sample.co2 ?? last.co2
        samples[samples.count - 1] = merged
    }

    /// The first reading at or after this minute (binary search).
    private func index(ofMinute minute: Int) -> Int {
        var low = 0, high = samples.count
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].time / 60 < minute { low = middle + 1 } else { high = middle }
        }
        return low
    }

    private static let recordSize = 12

    func encoded() -> Data {
        var data = Data(capacity: samples.count * Self.recordSize)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        for s in samples {
            put(UInt32(clamping: s.time))
            put(Int16(clamping: Int((s.temperature * 10).rounded())))
            put(UInt16(s.humidity.map { UInt16(clamping: Int(($0 * 10).rounded())) } ?? .max))
            put(UInt16(s.co2.map { UInt16(clamping: $0) } ?? .max))
            put(UInt16(0))  // spare
        }
        return data
    }

    init(samples: [Sample] = []) { merge(samples) }

    init(data: Data) {
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> UInt16 { UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8 }
        samples = stride(from: 0, through: bytes.count - Self.recordSize, by: Self.recordSize).map { i in
            let time = Int(u16(i)) | Int(u16(i + 2)) << 16
            let humidity = u16(i + 6), co2 = u16(i + 8)
            return Sample(time: time, temperature: Double(Int16(bitPattern: u16(i + 4))) / 10,
                          humidity: humidity == .max ? nil : Double(humidity) / 10,
                          co2: co2 == .max ? nil : Int(co2))
        }
    }

    // Charts ----------------------------------------------------------------

    struct Bucket: Identifiable, Equatable, Sendable {
        let date: Date
        let low: Double
        let average: Double
        let high: Double
        var id: Date { date }
    }

    struct Summary: Equatable, Sendable {
        var buckets: [Bucket] = []
        var low: Double?
        var average: Double?
        var high: Double?
    }

    /// The readings since `start`, squeezed into at most `limit` points for a chart.
    func summary(since start: Date?, limit: Int = 160, value: (Sample) -> Double?) -> Summary {
        let from = start.map { self.index(ofMinute: Int($0.timeIntervalSince1970) / 60) } ?? 0
        let points = samples[from...].compactMap { s in value(s).map { (time: s.time, value: $0) } }
        guard let first = points.first, let last = points.last else { return Summary() }
        let width = max((last.time - first.time) / limit + 1, 60)
        var result = Summary()
        var total = 0.0
        var group: [Double] = []
        var index = 0
        func close() {
            guard !group.isEmpty else { return }
            result.buckets.append(Bucket(date: Date(timeIntervalSince1970: TimeInterval(first.time + index * width)),
                                         low: group.min()!, average: group.reduce(0, +) / Double(group.count), high: group.max()!))
            group.removeAll(keepingCapacity: true)
        }
        for p in points {
            let i = (p.time - first.time) / width
            if i != index { close(); index = i }
            group.append(p.value)
            total += p.value
            result.low = min(result.low ?? p.value, p.value)
            result.high = max(result.high ?? p.value, p.value)
        }
        close()
        result.average = total / Double(points.count)
        return result
    }
}

/// Reads the CSV file the SwitchBot app exports. Columns are found by their names.
enum HistoryCSV {
    enum Failure: LocalizedError {
        case unreadable(header: String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let header): return "No readings found in that file. Its first line is: \(header.prefix(160))"
            }
        }
    }

    private static let dateFormats = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss",
        "dd/MM/yyyy HH:mm:ss", "dd/MM/yyyy HH:mm", "dd.MM.yyyy HH:mm:ss", "dd.MM.yyyy HH:mm", "MMM dd, yyyy HH:mm:ss",
        "MMM dd, yyyy HH:mm",
    ]

    private static func fields(_ line: String, _ separator: Character) -> [String] {
        var out = [""], quoted = false
        for c in line {
            if c == "\"" { quoted.toggle() }
            else if c == separator && !quoted { out.append("") }
            else { out[out.count - 1].append(c) }
        }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func read(_ url: URL) throws -> [Sample] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) ?? String(decoding: data, as: UTF8.self)
        return try parse(text)
    }

    static func parse(_ text: String, timeZone: TimeZone = .current) throws -> [Sample] {
        let lines = text.replacingOccurrences(of: "\u{FEFF}", with: "").split(whereSeparator: \.isNewline).map(String.init)
        let header = lines.first ?? ""
        let separator: Character = [";", "\t"].first { header.contains($0) } ?? ","
        let names = fields(header, separator).map { $0.lowercased() }
        func column(_ test: (String) -> Bool) -> Int? { names.firstIndex(where: test) }
        guard let dateColumn = column({ $0.contains("date") || $0.contains("time") }),
              let temperatureColumn = column({ $0.contains("temp") }) else { throw Failure.unreadable(header: header) }
        let humidityColumn = column { $0.contains("humi") && !$0.contains("abs") }
        let co2Column = column { $0.contains("co2") || $0.contains("co₂") }
        let fahrenheit = names[temperatureColumn].contains("°f") || names[temperatureColumn].contains("fahrenheit")
            || names[temperatureColumn].contains("℉")

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.isLenient = false
        var format: String?
        func date(_ s: String) -> Date? {
            if format != nil, let d = formatter.date(from: s) { return d }  // still set to the format that worked
            for candidate in dateFormats {
                formatter.dateFormat = candidate
                // A two-digit year would otherwise be read as year 26.
                if let d = formatter.date(from: s), d.timeIntervalSince1970 > 0 { format = candidate; return d }
            }
            if let format { formatter.dateFormat = format }
            return nil
        }
        // With a ";" file the decimals are usually commas.
        func number(_ s: String) -> Double? {
            guard let v = Double(separator == "," ? s : s.replacingOccurrences(of: ",", with: ".")),
                  abs(v) < 100_000 else { return nil }  // also refuses "nan"
            return v
        }

        let samples = lines.dropFirst().compactMap { line -> Sample? in
            let f = fields(line, separator)
            guard f.count > max(dateColumn, temperatureColumn), let d = date(f[dateColumn]),
                  var t = number(f[temperatureColumn]) else { return nil }
            if fahrenheit { t = (t - 32) * 5 / 9 }
            func optional(_ i: Int?) -> Double? { i.flatMap { $0 < f.count ? number(f[$0]) : nil } }
            return Sample(time: Int(d.timeIntervalSince1970), temperature: t, humidity: optional(humidityColumn),
                          co2: optional(co2Column).map { Int($0) })
        }
        if samples.isEmpty { throw Failure.unreadable(header: header) }
        return samples
    }
}
