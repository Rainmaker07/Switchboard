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
        snap("01-home")

        let bedroomSwitch = app.switches["Bedroom"]
        XCTAssertTrue(bedroomSwitch.waitForExistence(timeout: 5))
        XCTAssertEqual(bedroomSwitch.value as? String, "0")
        bedroomSwitch.tap()
        XCTAssertEqual(bedroomSwitch.value as? String, "1")
        snap("02-home-bedroom-on")
        bedroomSwitch.tap()

        app.staticTexts["Living room"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["MY SCENES"].waitForExistence(timeout: 5))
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
        let meter = app.buttons["meter-Bedroom meter"]
        for _ in 0..<3 where !meter.isHittable { app.swipeUp() }
        meter.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Dew point"].firstMatch.exists)
        snap("05b-thermometer")
        app.swipeUp()
        snap("05c-thermometer-history")
        app.buttons["Done"].tap()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Leave demo"].waitForExistence(timeout: 5))
        snap("06-settings")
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
