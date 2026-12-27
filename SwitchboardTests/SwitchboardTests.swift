import XCTest
@testable import Switchboard

final class ColorMathTests: XCTestCase {
    func testRGBToXYAndBackKeepsHue() {
        let xy = ColorMath.rgbToXY(r: 1, g: 0.5, b: 0)
        let rgb = ColorMath.xyToRGB(x: xy.x, y: xy.y)
        XCTAssertGreaterThan(rgb.r, rgb.g)
        XCTAssertGreaterThan(rgb.g, rgb.b)
        XCTAssertLessThan(rgb.b, 0.2)
    }

    func testWhitePointIsNeutral() {
        let rgb = ColorMath.xyToRGB(x: 0.3127, y: 0.3290)
        XCTAssertEqual(rgb.r, rgb.g, accuracy: 0.1)
        XCTAssertEqual(rgb.g, rgb.b, accuracy: 0.1)
    }
}

final class HueDecodingTests: XCTestCase {
    func testSnapshotJoinsLightsToRooms() throws {
        let lights = #"""
        {"data":[{"id":"L1","owner":{"rid":"D1","rtype":"device"},"metadata":{"name":"Floor lamp"},
          "on":{"on":true},"dimming":{"brightness":72.5},"color":{"xy":{"x":0.5,"y":0.41}},
          "color_temperature":{"mirek":366,"mirek_valid":false,"mirek_schema":{"mirek_minimum":153,"mirek_maximum":454}}}]}
        """#
        let rooms = #"""
        {"data":[{"id":"R1","metadata":{"name":"Living room","archetype":"living_room"},
          "children":[{"rid":"D1","rtype":"device"}],"services":[{"rid":"G1","rtype":"grouped_light"}]}]}
        """#
        let scenes = #"""
        {"data":[{"id":"S1","metadata":{"name":"Relax"},"group":{"rid":"R1","rtype":"room"},"status":{"active":"static"},
          "actions":[{"target":{"rid":"L1","rtype":"light"},"action":{"on":{"on":true},"dimming":{"brightness":30},"color_temperature":{"mirek":400}}}]}]}
        """#
        let zones = #"""
        {"data":[{"id":"Z1","id_v1":"/groups/9","metadata":{"name":"Downstairs"},
          "children":[{"rid":"L1","rtype":"light"}],"services":[{"rid":"G9","rtype":"grouped_light"}]}]}
        """#
        let dec = JSONDecoder()
        let snap = HueSnapshot(
            lights: try dec.decode(HueList<HueLightDTO>.self, from: Data(lights.utf8)).data,
            layout: HueLayout(rooms: try dec.decode(HueList<HueRoomDTO>.self, from: Data(rooms.utf8)).data,
                              zones: try dec.decode(HueList<HueRoomDTO>.self, from: Data(zones.utf8)).data,
                              scenes: try dec.decode(HueList<HueSceneDTO>.self, from: Data(scenes.utf8)).data))
        let result = snap.toRooms()
        XCTAssertEqual(result.map(\.kind), [.hue, .zone])
        XCTAssertEqual(result[1].lights.map(\.id), ["L1"])
        XCTAssertEqual(result[1].bridgePath, "/groups/9")
        XCTAssertEqual(result[0].scenes.first?.isActive, true)
        XCTAssertEqual(result[0].lights.first?.mirekRange, 153...454)
        XCTAssertEqual(result[0].name, "Living room")
        XCTAssertEqual(result[0].groupedLightID, "G1")
        XCTAssertEqual(result[0].lights.first?.name, "Floor lamp")
        XCTAssertEqual(result[0].lights.first?.brightness, 72.5)
        XCTAssertEqual(result[0].scenes.map(\.name), ["Relax"])
        XCTAssertEqual(result[0].scenes.first?.states?["L1"], SceneLightState(isOn: true, brightness: 30, xy: nil, mirek: 400))
    }
}

@MainActor
final class StoreTests: XCTestCase {
    func testRoomToggleUpdatesAllLights() {
        let store = HomeStore(demo: true)
        let id = "r2"
        store.setRoom(id, on: false)
        XCTAssertFalse(store.findRoom(id)!.isOn)
        store.setRoom(id, on: true)
        XCTAssertEqual(store.findRoom(id)!.litCount, store.findRoom(id)!.lights.count)
    }

    func testRoomBrightnessNeverZero() {
        let store = HomeStore(demo: true)
        store.setRoomBrightness("r1", 0)
        XCTAssertEqual(store.findRoom("r1")!.brightness, 1, accuracy: 0.5)
        XCTAssertTrue(store.findRoom("r1")!.isOn)
    }
}

final class AppIconTests: XCTestCase {
    func testAlternateIconsAreDeclared() {
        let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any]
        let alternates = icons?["CFBundleAlternateIcons"] as? [String: Any]
        for name in ["Tiles", "Faders", "Hub", "Gauge"] {
            XCTAssertNotNil(alternates?[name], "\(name) should be an alternate icon")
        }
    }

    func testPreviewImagesExist() {
        for option in AppIconOption.all {
            XCTAssertNotNil(UIImage(named: option.preview), "\(option.preview) missing")
        }
    }
}

final class TuyaTests: XCTestCase {
    private func device(_ json: String) throws -> TuyaDevice {
        try JSONDecoder().decode(TuyaDevice.self, from: Data(json.utf8))
    }

    func testSignatureMatchesReference() {
        // Expected values computed independently with Python's hmac/hashlib using the documented algorithm.
        XCTAssertEqual(
            TuyaClient.sign(clientID: "abc", accessToken: "", t: "1700000000000", method: "GET", body: nil,
                            pathAndQuery: "/v1.0/token?grant_type=1", secret: "secret"),
            "9AF3E82AD68E6CCD4AD861F718E75D445CE0298F9CD4C2D87E265CD17FC187CA")
        XCTAssertEqual(
            TuyaClient.sign(clientID: "abc", accessToken: "tok123", t: "1700000000000", method: "POST",
                            body: Data(#"{"commands":[]}"#.utf8), pathAndQuery: "/v1.0/iot-03/devices/d1/commands", secret: "secret"),
            "5C088552BB05C15358FC40E6193285B1D0DAD508844045B112D4E210CEA09464")
    }

    func testColourDeviceMapsToLight() throws {
        let d = try device(#"""
        {"id":"d1","name":"Desk strip","category":"dj","online":true,"status":[
          {"code":"switch_led","value":true},{"code":"work_mode","value":"colour"},
          {"code":"bright_value_v2","value":505},{"code":"temp_value_v2","value":500},
          {"code":"colour_data_v2","value":"{\"h\":120,\"s\":1000,\"v\":800}"}]}
        """#)
        XCTAssertTrue(d.isLight)
        let l = d.toLight()
        XCTAssertEqual(l.id, "tuya:d1")
        XCTAssertEqual(l.source, .tuya)
        XCTAssertTrue(l.isOn)
        XCTAssertFalse(l.isWhiteMode)
        XCTAssertEqual(l.brightness, 80, accuracy: 0.01)  // colour mode: brightness is the colour value
        XCTAssertTrue(l.supportsColor)
        XCTAssertLessThanOrEqual(abs((l.mirek ?? 0) - 327), 1)
    }

    func testWhiteDeviceBrightnessAndCommands() throws {
        let d = try device(#"""
        {"id":"d2","name":"Garden","category":"dj","status":[
          {"code":"switch_led","value":false},{"code":"work_mode","value":"white"},
          {"code":"bright_value_v2","value":505},{"code":"temp_value_v2","value":0}]}
        """#)
        let l = d.toLight()
        XCTAssertFalse(l.isOn)
        XCTAssertTrue(l.isWhiteMode)
        XCTAssertFalse(l.supportsColor)
        XCTAssertEqual(l.brightness, 50.5, accuracy: 0.01)
        let cmds = TuyaCommands.brightness(l, percent: 50.5)
        XCTAssertEqual(cmds.map(\.code), ["switch_led", "bright_value_v2"])
        if case .int(let raw) = cmds[1].value { XCTAssertEqual(raw, 505) } else { XCTFail("expected int") }
    }

    func testCeilingFanLightUsesLightSwitchAndLargeRanges() throws {
        let d = try device(#"""
        {"id":"f1","name":"Ceiling fan","category":"fsd","online":true,"status":[
          {"code":"light","value":true},{"code":"bright_value","value":505},{"code":"temp_value","value":500},
          {"code":"fan_switch","value":true},{"code":"fan_speed","value":3}]}
        """#)
        XCTAssertTrue(d.isLight)
        let l = d.toLight()
        XCTAssertTrue(l.isOn)
        XCTAssertEqual(l.tuya?.powerCode, "light")
        XCTAssertEqual(l.tuya?.hasWorkMode, false)
        XCTAssertEqual(l.brightness, 50.5, accuracy: 0.01)  // 10...1000 scale, not 25...255
        XCTAssertTrue(l.supportsTemperature)
        XCTAssertFalse(l.supportsColor)
        XCTAssertEqual(TuyaCommands.power(l, on: false).map(\.code), ["light"])
        // No work_mode data point, so none is sent.
        XCTAssertEqual(TuyaCommands.temperature(l, mirek: 300).map(\.code), ["light", "temp_value"])
    }

    func testNonLightIsIgnored() throws {
        XCTAssertFalse(try device(#"{"id":"p1","name":"Plug","status":[{"code":"switch_1","value":true}]}"#).isLight)
    }

    func testColourCommandBodyCanBeStringEncoded() {
        let cmd = [TuyaCommand(code: "colour_data_v2", value: .hsv(h: 1, s: 2, v: 3))]
        let asString = String(data: TuyaClient.body(cmd, hsvAsString: true), encoding: .utf8) ?? ""
        XCTAssertTrue(asString.contains(#"\"h\":1"#), asString)
        let asObject = String(data: TuyaClient.body(cmd, hsvAsString: false), encoding: .utf8) ?? ""
        XCTAssertTrue(asObject.contains(#""h":1"#) && !asObject.contains(#"\""#), asObject)
    }

    @MainActor
    func testDemoHasTuyaRoomAndRoomToggleAffectsIt() {
        let store = HomeStore(demo: true)
        let room = store.findRoom("tuya-room")
        XCTAssertEqual(room?.lights.count, 2, "the plug is in the kitchen")
        XCTAssertEqual(room?.lights.contains { $0.source == .hue }, false)
        store.setRoom("tuya-room", on: false)
        XCTAssertFalse(store.findRoom("tuya-room")!.isOn)
    }
}

final class ClimateTests: XCTestCase {
    private let acJSON = #"""
    {"id":"ac1","name":"Portable AC","category":"kt","online":true,"status":[
      {"code":"switch","value":true},{"code":"mode","value":"cold"},{"code":"temp_set","value":22},
      {"code":"temp_current","value":26},{"code":"fan_speed_enum","value":"mid"}]}
    """#

    func testAirConditionerIsClimateNotLight() throws {
        let d = try JSONDecoder().decode(TuyaDevice.self, from: Data(acJSON.utf8))
        XCTAssertTrue(d.isClimate)
        XCTAssertFalse(d.isLight)
        let c = try XCTUnwrap(d.toClimate(spec: nil))
        XCTAssertEqual(c.id, "tuya:ac1")
        XCTAssertTrue(c.isOn)
        XCTAssertEqual(c.target, 22)
        XCTAssertEqual(c.current, 26)
        XCTAssertEqual(c.mode, "cold")
        XCTAssertEqual(c.fan, "mid")
        XCTAssertEqual(c.codes.fan, "fan_speed_enum")
    }

    func testSpecificationOverridesDefaults() throws {
        let json = #"""
        {"functions":[
          {"code":"mode","values":"{\"range\":[\"cold\",\"hot\"]}"},
          {"code":"temp_set","values":"{\"min\":160,\"max\":300,\"scale\":1,\"step\":10}"},
          {"code":"fan_speed_enum","values":"{\"range\":[\"low\",\"high\"]}"}]}
        """#
        let spec = TuyaSpec(try JSONDecoder().decode(TuyaSpecResponse.self, from: Data(json.utf8)))
        XCTAssertEqual(spec.modes, ["cold", "hot"])
        XCTAssertEqual(spec.fans, ["low", "high"])
        XCTAssertEqual(spec.targetScale, 1)
        let d = try JSONDecoder().decode(TuyaDevice.self, from: Data(#"{"id":"a","name":"AC","status":[{"code":"switch","value":false},{"code":"temp_set","value":225}]}"#.utf8))
        let c = try XCTUnwrap(d.toClimate(spec: spec))
        XCTAssertEqual(c.target, 22.5, accuracy: 0.001)
        XCTAssertEqual(c.minTemp, 16, accuracy: 0.001)
        XCTAssertEqual(c.maxTemp, 30, accuracy: 0.001)
        // Commands use the device's scaled integers.
        if case .int(let raw) = ClimateCommands.target(c, temp: 24).first!.value { XCTAssertEqual(raw, 240) } else { XCTFail("expected int") }
    }

    @MainActor
    func testDemoAirConditionerControls() {
        let store = HomeStore(demo: true)
        XCTAssertEqual(store.climate.count, 1)
        store.setClimateTarget("tuya:ac1", 99)
        XCTAssertEqual(store.findClimate("tuya:ac1")?.target, 30)  // clamped to the device range
        store.setClimatePower("tuya:ac1", on: false)
        XCTAssertEqual(store.findClimate("tuya:ac1")?.isOn, false)
    }
}
