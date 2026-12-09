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
          "color_temperature":{"mirek":366,"mirek_valid":false}}]}
        """#
        let rooms = #"""
        {"data":[{"id":"R1","metadata":{"name":"Living room","archetype":"living_room"},
          "children":[{"rid":"D1","rtype":"device"}],"services":[{"rid":"G1","rtype":"grouped_light"}]}]}
        """#
        let scenes = #"""
        {"data":[{"id":"S1","metadata":{"name":"Relax"},"group":{"rid":"R1","rtype":"room"}}]}
        """#
        let dec = JSONDecoder()
        let snap = HueSnapshot(
            lights: try dec.decode(HueList<HueLightDTO>.self, from: Data(lights.utf8)).data,
            rooms: try dec.decode(HueList<HueRoomDTO>.self, from: Data(rooms.utf8)).data,
            scenes: try dec.decode(HueList<HueSceneDTO>.self, from: Data(scenes.utf8)).data)
        let result = snap.toRooms()
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].name, "Living room")
        XCTAssertEqual(result[0].groupedLightID, "G1")
        XCTAssertEqual(result[0].lights.first?.name, "Floor lamp")
        XCTAssertEqual(result[0].lights.first?.brightness, 72.5)
        XCTAssertEqual(result[0].scenes.map(\.name), ["Relax"])
    }
}

@MainActor
final class StoreTests: XCTestCase {
    func testRoomToggleUpdatesAllLights() {
        let store = HueStore(demo: true)
        let id = "r2"
        store.setRoom(id, on: false)
        XCTAssertFalse(store.findRoom(id)!.isOn)
        store.setRoom(id, on: true)
        XCTAssertEqual(store.findRoom(id)!.litCount, store.findRoom(id)!.lights.count)
    }

    func testRoomBrightnessNeverZero() {
        let store = HueStore(demo: true)
        store.setRoomBrightness("r1", 0)
        XCTAssertEqual(store.findRoom("r1")!.brightness, 1)
        XCTAssertTrue(store.findRoom("r1")!.isOn)
    }
}

final class AppIconTests: XCTestCase {
    func testAlternateIconsAreDeclared() {
        let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any]
        let alternates = icons?["CFBundleAlternateIcons"] as? [String: Any]
        for name in ["Aurora", "Toggle", "Dial", "Spectrum"] {
            XCTAssertNotNil(alternates?[name], "\(name) should be an alternate icon")
        }
    }

    func testPreviewImagesExist() {
        for option in AppIconOption.all {
            XCTAssertNotNil(UIImage(named: option.preview), "\(option.preview) missing")
        }
    }
}

/// Temporary diagnostics for the alternate-icon failure seen on CI simulators.
@MainActor
final class AppIconDiagnosticsTests: XCTestCase {
    func testDumpIconState() async throws {
        var lines: [String] = []
        lines.append("CFBundleIcons=\(String(describing: Bundle.main.infoDictionary?["CFBundleIcons"]))")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Bundle.main.bundlePath)) ?? []
        lines.append("files=\(files.filter { $0.lowercased().contains("icon") || $0.contains("Aurora") || $0.hasSuffix(".car") })")
        lines.append("supportsAlternateIcons=\(UIApplication.shared.supportsAlternateIcons)")
        lines.append("bundleID=\(Bundle.main.bundleIdentifier ?? "nil")")
        do {
            try await UIApplication.shared.setAlternateIconName("Aurora")
            lines.append("setAlternateIconName OK, now=\(String(describing: UIApplication.shared.alternateIconName))")
        } catch {
            let e = error as NSError
            lines.append("setAlternateIconName ERROR domain=\(e.domain) code=\(e.code) info=\(e.userInfo)")
        }
        XCTFail("ICONDIAG " + lines.joined(separator: " | "))
    }
}
