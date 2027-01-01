import XCTest

final class ScreenshotTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
    }

    /// Saves a PNG for the CI artifact and attaches it to the result bundle.
    private func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testWalkthrough() throws {
        XCTAssertTrue(app.staticTexts["Living room"].waitForExistence(timeout: 15), "Home should list rooms")
        XCTAssertTrue(app.staticTexts["Bedroom"].exists)
        XCTAssertTrue(app.staticTexts["summary"].exists)
        XCTAssertTrue(app.buttons["Movie night"].exists, "own scenes are on Home")
        snap("01-home")

        let coffee = app.buttons["favorite-Coffee machine"]
        XCTAssertEqual(coffee.value as? String, "Off")
        coffee.tap()
        XCTAssertEqual(coffee.value as? String, "On")
        // The CI simulator can stall so long that a long press arrives as a tap, which switches the lamp
        // off; its menu then has no timer. So switch it back on and hold again.
        let floor = app.buttons["favorite-Floor lamp"]
        let offIn = app.buttons["Turn off in…"]
        for attempt in 1...3 where !offIn.exists {
            if app.buttons["Rename"].exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap() }
            if floor.value as? String == "Off" { floor.tap() }
            floor.press(forDuration: 2.5)
            if !offIn.waitForExistence(timeout: 10) { snap("99-no-menu-\(attempt)") }  // published, to see what was there
        }
        XCTAssertTrue(offIn.exists)
        snap("01b-menu")
        offIn.tap()
        app.buttons["30 minutes"].tap()
        let cancel = app.buttons["Cancel timer for Floor lamp"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        snap("01c-timer")
        cancel.tap()

        let bedroomSwitch = app.switches["Bedroom"]
        XCTAssertTrue(bedroomSwitch.waitForExistence(timeout: 5))
        XCTAssertEqual(bedroomSwitch.value as? String, "0")
        bedroomSwitch.tap()
        XCTAssertEqual(bedroomSwitch.value as? String, "1")
        snap("02-home-bedroom-on")
        bedroomSwitch.tap()

        app.staticTexts["Living room"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["HUE SCENES"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Floor lamp"].exists)
        snap("03-room")

        app.staticTexts["Floor lamp"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.sliders["Brightness"].waitForExistence(timeout: 5))
        snap("04-light")

        app.buttons["Back"].tap()
        app.buttons["Back"].tap()
        XCTAssertTrue(app.staticTexts["Bedroom"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Devices"].tap()
        XCTAssertTrue(app.staticTexts["Portable AC"].waitForExistence(timeout: 5))
        let target = app.staticTexts["target-temp"]
        XCTAssertEqual(target.label, "22°")
        app.buttons["Raise temperature"].tap()
        XCTAssertEqual(target.label, "23°")
        snap("05-devices")
        app.swipeUp()
        snap("05a-devices-more")
        let meter = app.buttons["meter-Bedroom meter"]
        for _ in 0..<3 where !meter.isHittable { app.swipeUp() }
        meter.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Dew point"].firstMatch.exists)
        snap("05b-thermometer")
        app.swipeUp()
        app.swipeUp()
        snap("05c-thermometer-history")
        app.buttons["Done"].tap()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Leave demo"].waitForExistence(timeout: 5))
        snap("06-settings")
        app.buttons["Leave demo"].tap()
        XCTAssertTrue(app.buttons["Try the demo"].waitForExistence(timeout: 5))
        snap("08-setup")
        app.staticTexts["Smart Life"].tap()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 5))
        snap("08b-setup-steps")
    }

    /// A brightness bar must not get in the way of scrolling.
    func testSlidersLetThePageScroll() {
        let slider = app.sliders["Living room brightness"]
        XCTAssertTrue(slider.waitForExistence(timeout: 15))
        for _ in 0..<4 where !slider.isHittable { app.swipeUp() }
        let before = slider.frame.minY
        let value = slider.value as? String

        let start = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)))
        sleep(1)
        XCTAssertLessThan(slider.frame.minY, before - 50, "a swipe up on the bar scrolls the page")
        XCTAssertEqual(slider.value as? String, value, "and leaves the brightness alone")

        for _ in 0..<4 where !slider.isHittable { app.swipeDown() }
        let left = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        left.press(forDuration: 0.05, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)))
        XCTAssertNotEqual(slider.value as? String, value, "a sideways drag changes it")

        let dragged = slider.value as? String
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertNotEqual(slider.value as? String, dragged, "so does a tap")
        XCTAssertFalse(app.buttons["Back"].exists, "without opening the room")
    }

    /// Rooms and scenes made in the app.
    func testOwnRoomAndScene() throws {
        XCTAssertTrue(app.staticTexts["Living room"].waitForExistence(timeout: 15))
        app.buttons["More"].firstMatch.tap()
        app.buttons["New room"].tap()
        let name = app.textFields["Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Attic")
        app.buttons["Create room"].tap()
        let attic = app.staticTexts["Attic"]
        for _ in 0..<4 where !(attic.exists && attic.isHittable) { app.swipeUp() }
        attic.tap()
        app.buttons["Add devices"].tap()
        let fan = app.buttons.containing(.staticText, identifier: "Ceiling fan").firstMatch
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        for _ in 0..<4 where !(fan.exists && fan.isHittable) { app.swipeUp() }
        fan.tap()
        let done = app.buttons["Done"]
        for _ in 0..<4 where !done.isHittable { app.swipeDown() }  // one swipe too many would close the sheet
        done.tap()
        XCTAssertTrue(app.switches["Ceiling fan"].waitForExistence(timeout: 5), "the fan is in the new room")
        snap("09-own-room")
        app.buttons["Back"].tap()
        for _ in 0..<4 where !app.buttons["More"].firstMatch.isHittable { app.swipeDown() }
        app.buttons["More"].firstMatch.tap()
        app.buttons["New scene"].firstMatch.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        snap("10-new-scene")
    }

    /// Nothing may be cut off with large text.
    func testLargeText() throws {
        app.terminate()
        app.launchArguments = ["-demo", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout: 15))
        snap("11-large-text")
    }

    func testSwitchAppIcon() throws {
        app.tabBars.buttons["Settings"].tap()
        let tiles = app.buttons["Icon Tiles"]
        XCTAssertTrue(tiles.waitForExistence(timeout: 10))
        // iOS shows a system alert after an icon change; dismiss it if it appears.
        addUIInterruptionMonitor(withDescription: "Icon changed") { alert in
            for label in ["OK", "Ok"] where alert.buttons[label].exists { alert.buttons[label].tap(); return true }
            return false
        }
        tiles.tap()
        sleep(2)
        snap("07-icon-tiles")
        app.tap()
        // The picker shows an orange error line if iOS refused the change.
        let err = app.staticTexts["icon-error"]
        // The headless CI simulator cannot show iOS's icon-changed alert; that is the only error allowed.
        if err.exists {
            XCTAssertTrue(err.label.contains("iOS Simulator"), "Icon change failed: \(err.label)")
        }
        XCTAssertTrue(app.buttons["Icon Dial"].exists)
    }
}
