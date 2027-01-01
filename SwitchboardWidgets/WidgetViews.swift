import SwiftUI
import WidgetKit
#if WIDGET_TESTS
@testable import Switchboard
#endif

/// The dark ground behind every widget.
struct WidgetGround: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.24, green: 0.14, blue: 0.16), Color(red: 0.09, green: 0.08, blue: 0.17), Color(red: 0.05, green: 0.12, blue: 0.2)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// One item of the home. The whole tile switches it.
struct WidgetTile: View {
    let item: HomeItem
    var isCompact = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: item.symbol).font(.system(size: 15, weight: .semibold)).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                if !isCompact { Text(item.online ? item.detail : "Offline").font(.system(size: 11)).opacity(0.8).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background((item.isOn == true || item.kind == .scene ? item.tint : nil) ?? .white.opacity(0.13), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .opacity(item.online ? 1 : 0.55)
    }
}

/// Lays the tiles out in as many columns as the widget has room for. `wrap` adds what a tap does.
struct WidgetGrid<Tile: View>: View {
    let items: [HomeItem]
    let columns: Int
    let rows: Int
    @ViewBuilder let tile: (HomeItem) -> Tile

    var body: some View {
        if items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "house.fill").font(.title3)
                Text("Open Switchboard to connect your devices").font(.caption).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let shown = Array(items.prefix(columns * rows))
            VStack(spacing: 8) {
                ForEach(0..<((shown.count + columns - 1) / columns), id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(shown[(row * columns)..<min((row + 1) * columns, shown.count)]) { tile($0) }
                    }
                }
            }
        }
    }
}

struct MeterWidgetView: View {
    let name: String
    let status: SensorStatus?
    var unit = TemperatureUnit()

    private var temperature: String { status?.temperature.map { unit.text($0) } ?? "–" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(name, systemImage: "thermometer.medium").font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 0)
            Text(temperature).font(.system(size: 40, weight: .bold)).minimumScaleFactor(0.6).lineLimit(1)
            if let humidity = status?.humidity { Text("\(Int(humidity))% humidity").font(.system(size: 13)) }
            if let date = status?.date, status?.temperature != nil {
                Text(date, style: .time).font(.system(size: 11)).opacity(0.7)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

extension HomeItem {
    static let samples = [
        HomeItem(id: "1", name: "Living room", detail: "62%", symbol: "sofa.fill", kind: .room, isOn: true, tint: Color(hue: 0.09, saturation: 0.7, brightness: 0.78)),
        HomeItem(id: "2", name: "Bedroom", detail: "Off", symbol: "bed.double.fill", kind: .room, isOn: false),
        HomeItem(id: "3", name: "Portable AC", detail: "Cool · 22°", symbol: "snowflake", kind: .climate, isOn: true, tint: Color(hue: 0.58, saturation: 0.75, brightness: 0.72)),
        HomeItem(id: "4", name: "Kitchen", detail: "Off", symbol: "fork.knife", kind: .room, isOn: false),
        HomeItem(id: "5", name: "Movie night", detail: "Scene", symbol: "film.fill", kind: .scene),
        HomeItem(id: "6", name: "Coffee machine", detail: "Off", symbol: "powerplug.fill", kind: .plug, isOn: false),
    ]
}
