import AppIntents
import SwiftUI
import WidgetKit

// Buttons for Control Center, the Lock Screen's bottom corners and the Action button.

@available(iOS 18, *)
struct PowerControlConfig: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Light or Device"
    @Parameter(title: "Room or Device") var target: HomeEntity?
}

@available(iOS 18, *)
struct PowerControl: ControlWidget {
    struct Value {
        var target: HomeEntity
        var isOn: Bool
    }

    struct Provider: AppIntentControlValueProvider {
        func previewValue(configuration: PowerControlConfig) -> Value {
            Value(target: configuration.target ?? HomeEntity(HomeItem.samples[0]), isOn: true)
        }

        @MainActor
        func currentValue(configuration: PowerControlConfig) async throws -> Value {
            let store = HomeSession.store()
            guard let item = configuration.target.map({ store.item($0.id) }) ?? store.highlights.first(where: { $0.isOn != nil }) else {
                return Value(target: configuration.target ?? HomeEntity(HomeItem.samples[0]), isOn: false)
            }
            return Value(target: HomeEntity(item), isOn: item.isOn ?? false)
        }
    }

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "app.switchboards.power", provider: Provider()) { value in
            ControlWidgetToggle(value.target.name, isOn: value.isOn, action: SwitchIntent(value.target)) { isOn in
                Label(isOn ? "On" : "Off", systemImage: value.target.symbol)
            }
            .tint(.orange)
        }
        .displayName("Light or Device")
        .description("Switches a room, light or device.")
        .promptsForUserConfiguration()
    }
}

@available(iOS 18, *)
struct SceneControlConfig: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Scene"
    @Parameter(title: "Scene") var scene: SceneEntity?
}

@available(iOS 18, *)
struct SceneControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "app.switchboards.scene", intent: SceneControlConfig.self) { configuration in
            let scene = configuration.scene ?? SceneEntity(id: "", name: "Scene", room: "", symbol: "sparkles")
            ControlWidgetButton(action: RunSceneIntent(scene)) { Label(scene.name, systemImage: scene.symbol) }
        }
        .displayName("Scene")
        .description("Starts a scene.")
        .promptsForUserConfiguration()
    }
}

@available(iOS 18, *)
struct AllLightsControl: ControlWidget {
    struct Provider: ControlValueProvider {
        let previewValue = true
        func currentValue() async throws -> Bool { await HomeSession.store().anyOn }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.switchboards.all", provider: Provider()) { isOn in
            ControlWidgetToggle("All Lights", isOn: isOn, action: AllLightsIntent()) { isOn in
                Label(isOn ? "On" : "Off", systemImage: isOn ? "lightbulb.2.fill" : "lightbulb.2")
            }
            .tint(.orange)
        }
        .displayName("All Lights")
        .description("Switches every light in your home.")
    }
}
