import XCTest
@testable import Switchboard

@MainActor
final class StoreBehaviourTests: XCTestCase {
    private let lamp = TuyaDevice(id: "a", name: "Lamp", category: "dj",
                                  status: [.init(code: "switch_led", value: .bool(false)),
                                           .init(code: "bright_value_v2", value: .int(500))])

    func testCommandIsNotUndoneByAStaleReading() {
        let store = HomeStore()
        store.load(devices: [lamp])
        store.setLight("tuya:a", in: "tuya-room", on: true)
        XCTAssertEqual(store.light("tuya:a", in: "tuya-room")?.isOn, true)
        store.applyReadings(["a": [.init(code: "switch_led", value: .bool(false))]])  // taken before the lamp caught up
        XCTAssertEqual(store.light("tuya:a", in: "tuya-room")?.isOn, true)
    }

    func testReadingsUpdateUntouchedLights() {
        let store = HomeStore()
        store.load(devices: [lamp])
        store.applyReadings(["a": [.init(code: "switch_led", value: .bool(true))]])
        XCTAssertEqual(store.light("tuya:a", in: "tuya-room")?.isOn, true)
    }

    func testRoomBrightnessLeavesOffLightsOff() {
        let store = HomeStore(demo: true)
        store.setRoomBrightness("r2", 30)
        XCTAssertEqual(store.light("l6", in: "r2")?.isOn, false)
        XCTAssertEqual(store.light("l3", in: "r2")?.brightness, 30)
    }

    func testAirConditionerWithDisplayLightIsNotALamp() throws {
        let json = #"{"id":"c","name":"AC","category":"kt","status":[{"code":"switch","value":true},{"code":"temp_set","value":225},{"code":"light","value":true}]}"#
        let ac = try JSONDecoder().decode(TuyaDevice.self, from: Data(json.utf8))
        XCTAssertFalse(ac.isLight)
        XCTAssertEqual(ac.toClimate(spec: nil)?.target, 22.5, "tenths are recognised without the specification")
    }

    func testDeviceListSurvivesSaving() throws {
        let device = TuyaDevice(id: "a", name: "Lamp", category: "dj", online: true,
                                status: [.init(code: "colour_data_v2", value: .object(["h": .int(1), "s": .int(2), "v": .int(3)]))],
                                local_key: "0123456789abcdef")
        let back = try JSONDecoder().decode([TuyaDevice].self, from: JSONEncoder().encode([device]))
        XCTAssertEqual(back.first?.local_key, "0123456789abcdef")
        XCTAssertEqual(back.first?.status?.first?.value, device.status?.first?.value)
    }

    func testSuspendedDataCenterErrorExplainsTheFix() {
        let error = TuyaError.api(code: 28841107, message: "No permission. The data center is suspended.")
        XCTAssertTrue(error.localizedDescription.contains("Remove ALL data centers"))
    }

    func testBridgeAddressIsCleanedUp() {
        XCTAssertEqual(HueClient.normalizedHost(" http://192.168.1.2/ "), "192.168.1.2")
    }

    func testVersionComesFromTheProject() {
        XCTAssertEqual(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, "0.5.0")
    }
}
