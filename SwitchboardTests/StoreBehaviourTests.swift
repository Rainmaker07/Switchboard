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
        store.setLight("tuya:a", on: true)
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
        let before = store.findRoom("r2")!
        store.setRoomBrightness("r2", 30)
        let after = store.findRoom("r2")!
        XCTAssertEqual(store.light("l6", in: "r2")?.isOn, false)
        XCTAssertEqual(after.brightness, 30, accuracy: 0.5)
        XCTAssertEqual(after.lights[0].brightness / after.lights[1].brightness,
                       before.lights[0].brightness / before.lights[1].brightness, accuracy: 0.01, "lamps keep their differences")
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

    func testEventStreamTellsWhatChanged() {
        let line = #"data: [{"creationtime":"2026-12-24T10:00:00Z","data":[{"id":"1","owner":{"rid":"r","rtype":"room"},"type":"grouped_light"},{"id":"2","type":"light"}],"id":"3","type":"update"}]"#
        XCTAssertEqual(HueClient.changedTypes(inEvent: line), ["grouped_light", "light"], "the owner's type is not a change")
        XCTAssertEqual(HueClient.changedTypes(inEvent: "data: nonsense"), [])
    }

    func testLightsWithoutARoomAndPlugsAreKept() throws {
        let json = #"{"data":[{"id":"L1","owner":{"rid":"D1","rtype":"device"},"metadata":{"name":"Plug"},"on":{"on":true}}]}"#
        let lights = try JSONDecoder().decode(HueList<HueLightDTO>.self, from: Data(json.utf8)).data
        let rooms = HueSnapshot(lights: lights, layout: HueLayout(rooms: [], zones: [], scenes: [])).toRooms()
        XCTAssertEqual(rooms.map(\.name), ["Other lights"])
        XCTAssertEqual(rooms.first?.lights.first?.dimmable, false)
        XCTAssertEqual(rooms.first?.brightness, 100)
    }

    func testBridgeAddressIsCleanedUp() {
        XCTAssertEqual(HueClient.normalizedHost(" http://192.168.1.2/ "), "192.168.1.2")
    }

    func testVersionComesFromTheProject() {
        XCTAssertEqual(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, "0.9.0")
    }
}
