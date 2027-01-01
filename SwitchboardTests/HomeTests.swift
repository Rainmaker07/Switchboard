import XCTest
@testable import Switchboard

@MainActor
final class HomeTests: XCTestCase {
    // Sending ---------------------------------------------------------------

    func testOutboxSendsOnlyTheLatestWish() async {
        var sent: [String] = []
        let box = Outbox<String>(deliver: { key, value in
            sent.append("\(key)=\(value)")
            try await Task.sleep(nanoseconds: 20_000_000)
        }, finished: { _ in })
        box.send("a", "1")
        await Task.yield()
        for value in ["2", "3", "4"] { box.send("a", value) }
        box.send("b", "1")
        await box.flush()
        XCTAssertEqual(sent.suffix(2), ["a=4", "b=1"])
        XCTAssertLessThanOrEqual(sent.count, 3)
    }

    func testOutboxDropsTheRestAfterAnError() async {
        var sent: [String] = [], errors = 0
        let box = Outbox<String>(deliver: { key, _ in sent.append(key); throw URLError(.timedOut) }, finished: { if $0 != nil { errors += 1 } })
        ["a", "b", "c"].forEach { box.send($0, "") }
        await box.flush()
        XCTAssertEqual(sent, ["a"])
        XCTAssertEqual(errors, 1)
        box.send("d", "")
        await box.flush()
        XCTAssertEqual(sent, ["a", "d"], "works again afterwards")
    }

    func testOneRefusalDoesNotStopTheOthers() async {
        struct Refused: Error {}
        var sent: [String] = [], results: [Bool] = []
        let box = Outbox<String>(deliver: { key, _ in sent.append(key); if key == "a" { throw Refused() } },
                                 finished: { results.append($0 == nil) })
        ["a", "b", "c"].forEach { box.send($0, "") }
        await box.flush()
        XCTAssertEqual(sent, ["a", "b", "c"])
        XCTAssertEqual(results, [false], "a later success doesn't hide the error")
    }

    func testTemperatureUnits() {
        let f = TemperatureUnit(fahrenheit: true)
        XCTAssertEqual(f.text(21.4), "70.5°")
        XCTAssertEqual(f.text(22, digits: nil), "72°")
        XCTAssertEqual(f.celsius(f.value(18.5)), 18.5, accuracy: 0.0001)
        XCTAssertEqual(TemperatureUnit().text(22, digits: nil), "22°")
        XCTAssertEqual(TemperatureUnit().text(4.25), "4.2°")
    }

    func testRoomsAndScenesCanBeReordered() {
        let store = HomeStore(demo: true)
        let ids = store.realRooms.map(\.id)
        store.setRoomOrder(ids.reversed())
        XCTAssertEqual(store.realRooms.map(\.id), ids.reversed())
        let favorites = store.layout.favorites
        store.setFavoriteOrder(Array(favorites.reversed().dropLast()))
        XCTAssertEqual(Set(store.layout.favorites), Set(favorites), "one that wasn't listed stays")
    }

    func testEditingASceneKeepsItsSettings() {
        let store = HomeStore(demo: true)
        store.setLight("l1", on: true)
        store.setLightBrightness("l1", 40)
        store.saveScene(id: "s", name: "Calm", symbol: "sparkles", lights: ["l1"], climate: [])
        store.setLightBrightness("l1", 90)
        store.saveScene(id: "s", name: "Calmer", symbol: "book.fill", lights: ["l1"], climate: [], keepingSettings: true)
        XCTAssertEqual(store.layout.scenes.first { $0.id == "s" }?.lights["l1"]?.brightness, 40)
        XCTAssertEqual(store.layout.scenes.first { $0.id == "s" }?.name, "Calmer")
        store.saveScene(id: "s", name: "Calmer", symbol: "book.fill", lights: ["l1"], climate: [])
        XCTAssertEqual(store.layout.scenes.first { $0.id == "s" }?.lights["l1"]?.brightness, 90)
    }

    func testSwitchingOffByHandCancelsTheTimer() async {
        let store = HomeStore(demo: true)
        store.setLight("l1", on: true)
        await store.setTimer(for: "l1", minutes: 30)
        XCTAssertEqual(store.timers.count, 1)
        store.setLight("l1", on: false)
        store.reviewTimers()
        for _ in 0..<50 where !store.timers.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(store.timers.isEmpty)
    }

    func testHueRequestsForOneLightAreJoined() {
        let color: [String: Any] = ["on": ["on": true], "color": ["xy": ["x": 0.1, "y": 0.2]]]
        let white: [String: Any] = ["on": ["on": true], "color_temperature": ["mirek": 300]]
        let merged = LightChange.merge(color, white)
        XCTAssertNil(merged["color"])
        XCTAssertNotNil(merged["color_temperature"])
        XCTAssertEqual(LightChange.merge(merged, color).keys.sorted(), ["color", "on"])
    }

    // Rooms -----------------------------------------------------------------

    func testRoomDimmingKeepsDifferences() {
        XCTAssertEqual(LightChange.scaled(80, from: 60, to: 30), 40, accuracy: 0.001)
        XCTAssertEqual(LightChange.scaled(40, from: 60, to: 30), 20, accuracy: 0.001)
        XCTAssertEqual(LightChange.scaled(80, from: 60, to: 80), 90, accuracy: 0.001)
        XCTAssertEqual(LightChange.scaled(40, from: 60, to: 100), 100, accuracy: 0.001)
    }

    func testDevicesOfDifferentBrandsShareARoom() {
        let store = HomeStore(demo: true)
        store.place("tuya:t1", in: "r3")
        XCTAssertEqual(store.findRoom("r3")?.lights.map(\.source), [.hue, .hue, .tuya])
        XCTAssertNil(store.light("tuya:t1", in: "tuya-room"))
        XCTAssertFalse(store.canMove(store.light("l1")!), "lights in a Hue room are moved in the Hue app")
        let attic = store.addRoom(name: "Attic", archetype: "bedroom")
        store.place("tuya:t1", in: attic)
        XCTAssertEqual(store.findRoom(attic)?.lights.count, 1)
        store.deleteRoom(attic)
        XCTAssertNotNil(store.light("tuya:t1", in: "tuya-room"), "its lights go back")
    }

    func testRoomSwitchLeavesPlugsAlone() {
        let store = HomeStore(demo: true)
        store.setLight("tuya:p1", on: true)
        store.setRoom("r4", on: false)
        XCTAssertEqual(store.light("tuya:p1")?.isOn, true)
        XCTAssertEqual(store.findRoom("r4")?.isOn, false)
        store.setAll(on: false)
        XCTAssertFalse(store.anyOn)
        XCTAssertEqual(store.light("tuya:p1")?.isOn, true)
    }

    func testZoneAndRoomShowTheSameLight() {
        let store = HomeStore(demo: true)
        store.setRoom("z1", on: false)
        XCTAssertEqual(store.light("l3", in: "r2")?.isOn, false)
        XCTAssertEqual(store.light("l9", in: "r4")?.isOn, false)
        XCTAssertEqual(store.light("l4", in: "r2")?.isOn, true)
    }

    func testRenamingAndItsUndo() {
        let store = HomeStore(demo: true)
        store.rename("l3", to: " Arc lamp ")
        XCTAssertEqual(store.light("l3")?.name, "Arc lamp")
        store.setLight("l3", on: false)
        store.rename("l3", to: "")
        XCTAssertEqual(store.light("l3")?.name, "Floor lamp")
    }

    func testOfflineLightIgnoresCommands() {
        let store = HomeStore()
        store.load(devices: [TuyaDevice(id: "a", name: "Lamp", category: "dj", online: false,
                                        status: [.init(code: "switch_led", value: .bool(false))])])
        store.setLight("tuya:a", on: true)
        XCTAssertEqual(store.light("tuya:a")?.isOn, false)
    }

    // Scenes ----------------------------------------------------------------

    func testHueSceneShowsItsLevelsAtOnce() {
        let store = HomeStore(demo: true)
        var scene = HueScene(id: "s9", name: "Dim")
        scene.states = ["l3": SceneLightState(isOn: true, brightness: 20, mirek: nil),
                        "l4": SceneLightState(isOn: false, brightness: 90)]
        store.recall(scene, in: "r2")
        XCTAssertEqual(store.light("l3")!.brightness, 20, accuracy: 0.01)
        XCTAssertEqual(store.light("l4")?.isOn, false)
        XCTAssertEqual(store.light("l4")!.brightness, 85, accuracy: 0.01)
    }

    func testOwnSceneBringsEverythingBack() {
        let store = HomeStore(demo: true)
        store.saveScene(name: "Evening", symbol: "sparkles", lights: ["l3", "l6", "tuya:t1"], climate: ["tuya:ac1"])
        let scene = store.layout.scenes.last!
        XCTAssertTrue(store.isActive(scene))
        store.setAll(on: false)
        store.setLight("l6", on: true)
        store.setClimatePower("tuya:ac1", on: false)
        XCTAssertFalse(store.isActive(scene))
        store.run(scene)
        XCTAssertTrue(store.isActive(scene))
        XCTAssertEqual(store.light("l3")!.brightness, 72, accuracy: 0.01)
        XCTAssertEqual(store.light("l6")?.isOn, false)
        XCTAssertEqual(store.findClimate("tuya:ac1")?.isOn, true)
    }

    func testLayoutSurvivesOlderAndDamagedFiles() throws {
        let layout = try JSONDecoder().decode(HomeLayout.self, from: Data(#"{"favorites":["a"],"scenes":7}"#.utf8))
        XCTAssertEqual(layout.favorites, ["a"])
        XCTAssertEqual(layout.scenes, [])
        let demo = try JSONDecoder().decode(HomeLayout.self, from: JSONEncoder().encode(DemoData.layout))
        XCTAssertEqual(demo, DemoData.layout)
    }

    func testRecentColorsAreRealAndUnique() {
        var layout = HomeLayout()
        for i in [1, 2, 3, 2, 4, 5, 6, 7] { layout.remember(XY(x: Double(i), y: 0)) }
        XCTAssertEqual(layout.recentColors.map(\.x), [7, 6, 5, 4, 2, 3])
    }

    func testCoolWhiteGetsANeutralCard() {
        let tint = ColorMath.hueSat(of: ColorMath.glassTint(for: ColorMath.mirekToColor(153)))
        XCTAssertLessThan(tint.sat, 0.2)
    }

    // Plugs, fans, timers ---------------------------------------------------

    func testPowerStripBecomesOnePlugPerSocket() {
        let strip = TuyaDevice(id: "s", name: "Strip", category: "pc", status: [
            .init(code: "switch_1", value: .bool(true)), .init(code: "switch_2", value: .bool(false)),
            .init(code: "countdown_1", value: .int(0)), .init(code: "child_lock", value: .bool(false))])
        XCTAssertEqual(strip.lights.map(\.id), ["tuya:s:switch_1", "tuya:s:switch_2"])
        XCTAssertEqual(strip.lights.map(\.isOn), [true, false])
        XCTAssertEqual(strip.lights.map(\.kind), [.plug, .plug])
        XCTAssertEqual(strip.lights[0].tuya?.countdownCode, "countdown_1")
        XCTAssertEqual(LightChange.power(true).tuyaCommands(strip.lights[1]), [TuyaCommand(code: "switch_2", value: .bool(true))])
    }

    func testCeilingFanIsAFanAndALight() throws {
        let device = TuyaDevice(id: "f", name: "Fan", category: "fsd", status: [
            .init(code: "light", value: .bool(true)), .init(code: "fan_switch", value: .bool(true)),
            .init(code: "fan_speed", value: .int(3)), .init(code: "fan_direction", value: .string("forward"))])
        XCTAssertEqual(device.lights.count, 1)
        let fan = try XCTUnwrap(device.toFan(spec: nil))
        XCTAssertEqual(fan.speeds, ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(fan.speed, "3")
        XCTAssertEqual(fan.command(speed: "5").last, TuyaCommand(code: "fan_speed", value: .int(5)))
        var spec = TuyaSpec()
        spec.fanSpeeds = 1...100
        XCTAssertEqual(device.toFan(spec: spec)?.speeds, ["20", "40", "60", "80", "100"])
    }

    func testAirConditionerCountdownUsesItsOwnChoices() throws {
        var ac = DemoData.climate[0]
        XCTAssertEqual(ClimateCommands.countdown(ac, seconds: 3600), [])
        ac.codes.countdown = "countdown_set"
        ac.codes.countdownOptions = ["cancel", "1h", "2h"]
        XCTAssertEqual(ClimateCommands.countdown(ac, seconds: 7200), [TuyaCommand(code: "countdown_set", value: .string("2h"))])
        XCTAssertEqual(ClimateCommands.countdown(ac, seconds: 1800), [], "it can't do half hours")
        XCTAssertEqual(ClimateCommands.countdown(ac, seconds: 0), [TuyaCommand(code: "countdown_set", value: .string("cancel"))])
    }

    func testBridgeTimerRequest() throws {
        let body = HueClient.scheduleBody("/groups/1", after: 5400, appKey: "key")
        XCTAssertEqual(body["localtime"] as? String, "PT01:30:00")
        XCTAssertEqual((body["command"] as? [String: Any])?["address"] as? String, "/api/key/groups/1/action")
        XCTAssertEqual((HueClient.scheduleBody("/lights/3", after: 60, appKey: "key")["command"] as? [String: Any])?["address"] as? String,
                       "/api/key/lights/3/state")
    }

    func testDueTimerSwitchesOffOnlyIfItIsOnTime() async {
        let store = HomeStore(demo: true)
        await store.setTimer(for: "l3", minutes: 30)
        XCTAssertEqual(store.timers.map(\.targetID), ["l3"])
        store.runDueTimers()
        XCTAssertEqual(store.light("l3")?.isOn, true)
        store.runDueTimers(now: Date().addingTimeInterval(1801))
        XCTAssertEqual(store.light("l3")?.isOn, false)
        XCTAssertTrue(store.timers.isEmpty)
        await store.setTimer(for: "r2", minutes: 30)
        store.runDueTimers(now: Date().addingTimeInterval(8000))
        XCTAssertEqual(store.findRoom("r2")?.isOn, true, "far too late: someone may want the light")
    }

    // Widgets and Siri ------------------------------------------------------

    func testEverythingCanBeFoundAndSwitchedByID() {
        let store = HomeStore(demo: true)
        for id in ["r2", "l3", "tuya:t1", "tuya:p1", "tuya:ac1", "fan:f1"] {
            store.setPower(id, on: false)
            XCTAssertEqual(store.item(id)?.isOn, false, id)
            store.setPower(id, on: true)
            XCTAssertEqual(store.item(id)?.isOn, true, id)
        }
        XCTAssertEqual(store.highlights.map(\.id), store.layout.favorites)
        XCTAssertNil(store.item("nothing"))
    }
}
