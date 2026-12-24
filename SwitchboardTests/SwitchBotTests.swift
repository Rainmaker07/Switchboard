import XCTest
@testable import Switchboard

final class SwitchBotTests: XCTestCase {
    private func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { i in
            let start = hex.index(hex.startIndex, offsetBy: i)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    func testSignatureMatchesReference() {
        // Computed independently with Python's hmac/hashlib/base64.
        XCTAssertEqual(SwitchBotClient.signature(token: "token", secret: "secret", timestamp: "1700000000000", nonce: "nonce"),
                       "Ho/pm1Q6hyf9kroxzCu/cSBo7lGKad4tesq6eb2CpUg=")
    }

    func testStatusAcceptsNumbersAsText() throws {
        let json = #"{"temperature":"21.5","humidity":48,"battery":90,"version":"V2.9","CO2":700}"#
        let status = try JSONDecoder().decode(SwitchBotClient.StatusBody.self, from: Data(json.utf8)).status
        XCTAssertEqual(status.temperature, 21.5)
        XCTAssertEqual(status.humidity, 48)
        XCTAssertEqual(status.co2, 700)
        XCTAssertEqual(status.version, "V2.9")
    }

    /// The example reply published with the CO2 meter notes.
    func testDecodesCO2Records() {
        let records = MeterProtocol.records(.co2, bytes("0199307799300285028c993088993002770272"))
        XCTAssertEqual(records.map(\.temperature), [25.7, 25.7, 25.8, 25.8])
        XCTAssertEqual(records.map(\.humidity), [48, 48, 48, 48])
        XCTAssertEqual(records.compactMap(\.co2), [645, 652, 631, 626])
    }

    func testDecodesStandardRecordsBelowZero() {
        let records = MeterProtocol.records(.standard, bytes("01953237053C"))
        XCTAssertEqual(records.map(\.temperature), [21.3, -5.7])
        XCTAssertEqual(records.map(\.humidity), [50, 60])
    }

    func testSlotInfoAndCommands() throws {
        let narrow = try XCTUnwrap(MeterProtocol.parseSlot(0, bytes("016a000000" + "6a000e10" + "001f" + "0078")))
        XCTAssertEqual(narrow.count, 31)
        XCTAssertEqual(narrow.interval, 120)
        XCTAssertFalse(narrow.wide)
        XCTAssertEqual(narrow.time(of: 30), 0x6a000e10)
        XCTAssertEqual(narrow.time(of: 29), 0x6a000e10 - 120)
        XCTAssertEqual(MeterProtocol.readRecords(.standard, narrow, index: 8, count: 6), bytes("570f3c00000806"))

        let wide = try XCTUnwrap(MeterProtocol.parseSlot(1, bytes("016a9e1a4b6a9e1f730000000c0078")))
        XCTAssertEqual(wide.count, 12)
        XCTAssertEqual(MeterProtocol.readRecords(.co2, wide, index: 8, count: 4), bytes("570f690803010000000804"))
        XCTAssertEqual(MeterProtocol.parseSlotList(.co2, bytes("015101000403 02".replacingOccurrences(of: " ", with: ""))), [1])
    }

    func testOnlyNewRecordsAreRequested() {
        let slot = MeterProtocol.Slot(number: 0, newest: 10_000, count: 100, interval: 60, wide: false)
        XCTAssertEqual(MeterProtocol.firstIndex(of: slot, after: nil), 0)
        XCTAssertEqual(MeterProtocol.firstIndex(of: slot, after: 10_000 - 600), 88)
        XCTAssertEqual(MeterProtocol.firstIndex(of: slot, after: 0), 0)
    }

    func testThermometerIsRecognisedByItsAddress() {
        let data = Data(bytes("6909b0e9feb8d4e236e4"))
        XCTAssertTrue(MeterProtocol.matches(manufacturerData: data, deviceID: "B0E9FEB8D4E2"))
        XCTAssertFalse(MeterProtocol.matches(manufacturerData: data, deviceID: "000000000000"))
    }

    func testHistoryMergesAndSurvivesSaving() {
        var history = History(samples: [Sample(time: 600, temperature: -3.5, humidity: 40)])
        history.merge([Sample(time: 1200, temperature: 21, humidity: nil, co2: 500),
                       Sample(time: 610, temperature: -3.4, humidity: nil)])
        XCTAssertEqual(history.samples.count, 2, "the same minute is one reading")
        XCTAssertEqual(history.samples[0].humidity, 40)
        XCTAssertEqual(History(data: history.encoded()), history)
        let summary = history.summary(since: nil) { $0.temperature }
        XCTAssertEqual(summary.low, -3.4)
        XCTAssertEqual(summary.high, 21)
    }

    func testMergeInterleavesOutOfOrderReadings() {
        func s(_ minute: Int, _ t: Double) -> Sample { Sample(time: minute * 60, temperature: t) }
        var history = History(samples: [s(10, 1), s(20, 2), s(30, 3)])
        history.merge([s(40, 4)])
        history.merge([s(25, 9), s(5, 8), s(20, 7)])
        XCTAssertEqual(history.samples, [s(5, 8), s(10, 1), s(20, 7), s(25, 9), s(30, 3), s(40, 4)])
        XCTAssertEqual(history.summary(since: Date(timeIntervalSince1970: 25 * 60)) { $0.temperature }.low, 3)
    }

    func testLongHistoryStaysFast() {
        var history = History(samples: (0..<100_000).map { Sample(time: $0 * 60, temperature: 20, humidity: 50) })
        let start = Date()
        for i in 0..<200 { history.merge([Sample(time: (100_000 + i) * 60, temperature: 21)]) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(history.samples.count, 100_200)
    }

    @MainActor
    func testHistoryIsKeptBetweenLaunches() {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        SensorStore(folder: folder).add([Sample(time: 600, temperature: 20)], to: "ABC")
        let next = SensorStore(folder: folder)
        next.add([Sample(time: 1200, temperature: 21)], to: "ABC")
        XCTAssertEqual(next.histories["ABC"]?.samples.map(\.temperature), [20, 21])
    }

    func testStatusWithoutANumberIsIgnored() throws {
        let status = try JSONDecoder().decode(SwitchBotClient.StatusBody.self,
                                              from: Data(#"{"temperature":"nan","battery":"inf"}"#.utf8)).status
        XCTAssertNil(status.temperature)
        XCTAssertNil(status.battery)
    }

    func testImportsCSV() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let comma = "Date,Temperature_Celsius(°C),Relative_Humidity(%),Abs Humidity(g/m³)\n2026-12-01 10:00,21.5,48,9.1\n"
        XCTAssertEqual(try HistoryCSV.parse(comma, timeZone: utc),
                       [Sample(time: 1_796_119_200, temperature: 21.5, humidity: 48)])
        let european = "Timestamp;Temperature(°F);Humidity\n01.12.2026 10:00;69,8;50\n"
        let sample = try XCTUnwrap(HistoryCSV.parse(european, timeZone: utc).first)
        XCTAssertEqual(sample.time, 1_796_119_200)
        XCTAssertEqual(sample.temperature, 21, accuracy: 0.001)
        XCTAssertThrowsError(try HistoryCSV.parse("hello\nworld"))
    }

    func testDewPoint() {
        XCTAssertEqual(Air.dewPoint(20, 50), 9.3, accuracy: 0.1)
        XCTAssertEqual(Air.absoluteHumidity(20, 50), 8.6, accuracy: 0.1)
    }

    @MainActor
    func testDemoHasThermometersWithHistory() {
        let sensors = SensorStore(demo: true)
        XCTAssertEqual(sensors.thermometers.count, 2)
        XCTAssertGreaterThan(sensors.histories["DEMO00000001"]?.samples.count ?? 0, 1000)
    }
}
