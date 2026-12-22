import Foundation

/// Sample home used by `-demo` launches, previews and UI tests.
enum DemoData {
    static let scenes: [HueScene] = [
        HueScene(id: "s1", name: "Relax"),
        HueScene(id: "s2", name: "Read"),
        HueScene(id: "s3", name: "Nightlight"),
        HueScene(id: "s4", name: "Energize"),
    ]

    private static let amber = XY(x: 0.5, y: 0.41)
    private static let violet = XY(x: 0.24, y: 0.13)

    static let rooms: [HueRoom] = [
        HueRoom(id: "r1", name: "Bedroom", archetype: "bedroom", groupedLightID: nil, lights: [
            HueLight(id: "l1", name: "Bedside left", isOn: false, brightness: 60, xy: nil, mirek: 400, isWhiteMode: true),
            HueLight(id: "l2", name: "Bedside right", isOn: false, brightness: 60, xy: nil, mirek: 400, isWhiteMode: true),
        ], scenes: scenes),
        HueRoom(id: "r2", name: "Living room", archetype: "living_room", groupedLightID: nil, lights: [
            HueLight(id: "l3", name: "Floor lamp", isOn: true, brightness: 72, xy: amber, mirek: nil),
            HueLight(id: "l4", name: "Ceiling", isOn: true, brightness: 85, xy: nil, mirek: 370, isWhiteMode: true),
            HueLight(id: "l5", name: "TV backlight", isOn: true, brightness: 40, xy: violet, mirek: nil),
            HueLight(id: "l6", name: "Reading lamp", isOn: false, brightness: 55, xy: nil, mirek: 340, isWhiteMode: true),
        ], scenes: scenes),
        HueRoom(id: "r3", name: "Office", archetype: "office", groupedLightID: nil, lights: [
            HueLight(id: "l7", name: "Desk lamp", isOn: true, brightness: 40, xy: violet, mirek: nil),
            HueLight(id: "l8", name: "Shelf strip", isOn: false, brightness: 50, xy: violet, mirek: nil),
        ], scenes: scenes),
        HueRoom(id: "r4", name: "Kitchen", archetype: "kitchen", groupedLightID: nil, lights: [
            HueLight(id: "l9", name: "Counter", isOn: true, brightness: 100, xy: nil, mirek: 300, isWhiteMode: true),
            HueLight(id: "l10", name: "Island", isOn: true, brightness: 100, xy: nil, mirek: 300, isWhiteMode: true),
        ], scenes: scenes),
        HueRoom(id: "tuya-room", name: "Smart Life lights", archetype: "other", groupedLightID: nil, lights: [
            HueLight(id: "tuya:t1", name: "Desk strip", isOn: true, brightness: 60, xy: XY(x: 0.17, y: 0.2), mirek: 300,
                     source: .tuya, tuya: TuyaInfo(deviceID: "t1", brightnessCode: "bright_value_v2", brightnessRange: 10...1000,
                                                   temperatureCode: "temp_value_v2", temperatureRange: 0...1000, hasColor: true)),
            HueLight(id: "tuya:t2", name: "Garden light", isOn: false, brightness: 80, xy: nil, mirek: 400, isWhiteMode: true,
                     source: .tuya, tuya: TuyaInfo(deviceID: "t2", brightnessCode: "bright_value_v2", brightnessRange: 10...1000,
                                                   temperatureCode: "temp_value_v2", temperatureRange: 0...1000, hasColor: false)),
        ], scenes: []),
        HueRoom(id: "r5", name: "Hallway", archetype: "hallway", groupedLightID: nil, lights: [
            HueLight(id: "l11", name: "Hall light", isOn: false, brightness: 70, xy: nil, mirek: 366, isWhiteMode: true),
        ], scenes: scenes),
    ]

    static let climate: [ClimateDevice] = [
        ClimateDevice(deviceID: "ac1", name: "Portable AC", online: true, isOn: true, mode: "cold",
                      modes: ["auto", "cold", "hot", "wet", "wind"], target: 22, current: 26,
                      minTemp: 16, maxTemp: 30, step: 1, scale: 0, fan: "mid", fans: ["low", "mid", "high", "auto"],
                      codes: .init(power: "switch", mode: "mode", target: "temp_set", current: "temp_current", fan: "fan_speed_enum")),
    ]
}

extension DemoData {
    static let thermometers = [
        Thermometer(id: "DEMO00000001", name: "Bedroom meter", type: "MeterPlus"),
        Thermometer(id: "DEMO00000002", name: "Balcony", type: "WoIOSensor"),
    ]

    static let statuses: [String: SensorStatus] = [
        "DEMO00000001": SensorStatus(temperature: 21.4, humidity: 48, battery: 92, version: "V2.9"),
        "DEMO00000002": SensorStatus(temperature: 4.2, humidity: 81, battery: 77, version: "V1.4"),
    ]

    /// Ten days of smooth, made-up readings every 10 minutes.
    static func histories(now: Date) -> [String: History] {
        let end = Int(now.timeIntervalSince1970)
        func series(base: Double, swing: Double, humidity: Double) -> History {
            History(samples: (0..<1440).map { i in
                let time = end - (1439 - i) * 600
                let day = sin(Double(time % 86_400) / 86_400 * 2 * .pi - 2)
                let drift = sin(Double(i) / 190)
                return Sample(time: time, temperature: ((base + swing * day + drift) * 10).rounded() / 10,
                              humidity: (humidity - 6 * day + 3 * drift).rounded())
            })
        }
        return ["DEMO00000001": series(base: 21, swing: 1.2, humidity: 47),
                "DEMO00000002": series(base: 3, swing: 4, humidity: 78)]
    }
}
