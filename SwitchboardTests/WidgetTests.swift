import SwiftUI
import XCTest
@testable import Switchboard

/// Draws the widgets, because a test can't put real ones on the Home Screen.
@MainActor
final class WidgetTests: XCTestCase {
    private func snap(_ name: String, _ size: CGSize, _ view: some View) throws {
        let framed = view.padding(14).frame(width: size.width, height: size.height).background { WidgetGround() }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 3
        let data = try XCTUnwrap(renderer.uiImage?.pngData())
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testDrawWidgets() throws {
        let items = HomeItem.samples
        try snap("20-widget-small", CGSize(width: 158, height: 158), WidgetGrid(items: items, columns: 1, rows: 3) { WidgetTile(item: $0) })
        try snap("21-widget-medium", CGSize(width: 338, height: 158), WidgetGrid(items: items, columns: 2, rows: 3) { WidgetTile(item: $0) })
        try snap("22-widget-thermometer", CGSize(width: 158, height: 158),
                 MeterWidgetView(name: "Bedroom", status: SensorStatus(temperature: 21.4, humidity: 48)))
        try snap("23-widget-empty", CGSize(width: 158, height: 158), WidgetGrid(items: [], columns: 1, rows: 3) { WidgetTile(item: $0) })
    }
}
