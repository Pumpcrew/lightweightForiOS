import LivLivCore
import LivLivKit
import SwiftUI

/// the settings menu: how the character moves and is drawn, and the open source licenses
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Motion") {
                    Toggle("Automatic motion (breathing, blinking, looking around)", isOn: $model.idle)
                    VStack(alignment: .leading) {
                        Text("Gestures while talking: \(model.talkMotion, specifier: "%.1f")")
                        Slider(value: $model.talkMotion, in: 0...2, step: 0.1)
                    }
                    Toggle("Bounce while talking (PNGTuber style)", isOn: $model.bounce)
                    Text("Gesture and bounce settings take effect the next time lip sync is turned on.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Display") {
                    Picker("Rendering resolution", selection: $model.pixelRatio) {
                        Text("1x (power saving)").tag(1.0)
                        Text(verbatim: "2x").tag(2.0)
                        Text(verbatim: "3x").tag(3.0)
                    }
                }
                Section {
                    Picker("Frame rate", selection: $model.frameRateMode) {
                        Text("Automatic").tag(FrameRateMode.auto)
                        Text("Battery saver (30 fps)").tag(FrameRateMode.battery)
                        Text("Standard (60 fps)").tag(FrameRateMode.standard)
                        Text("Smooth (up to 120 fps)").tag(FrameRateMode.smooth)
                    }
                    PerformanceRow(performance: model.stage.performance)
                } header: { Text("Performance") } footer: {
                    Text("Automatic draws 60 frames a second and less in Low Power Mode, when the device gets warm, or when frames take too long. When the device is hot, effects are turned off and the resolution is lowered until it cools down.")
                }
                if model.stage.kind == .livliv || model.stage.kind == .livlivPackage {
                    Section {
                        ForEach(AppModel.effects, id: \.key) { e in
                            Toggle(e.title, isOn: Binding(get: { model.effectOn(e.key) }, set: { model.setEffect(e.key, $0) }))
                        }
                        Button("Use the character's own settings") { model.effectOverrides = [:] }
                            .disabled(model.effectOverrides.isEmpty)
                    } header: { Text("Effects") } footer: {
                        Text("Extra shading and motion for LivLiv characters. Each one draws a little more, so they use more battery.")
                    }
                }
                if model.faceTrackingSupported {
                    Section("Face Tracking") {
                        Toggle("Mirror mode", isOn: $model.mirror).onChange(of: model.mirror) { model.applyMirror() }
                        Button("Set the current pose as facing front") { model.calibrateFace() }.disabled(!model.faceOn)
                    }
                }
                Section("About") {
                    LabeledContent("App version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                    LabeledContent("Based on", value: String(localized: "LivLiv Player 0.7.4 (ported from TypeScript to Swift)"))
                    LabeledContent("Renderer", value: "Metal · RealityKit (VRM)")
                }
                Section("Legal") {
                    NavigationLink {
                        LicensesView()
                    } label: {
                        Label("Open Source Licenses", systemImage: "doc.text")
                    }
                    .accessibilityIdentifier("settings.licenses")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }
}

/// the frame rate the stage draws at now and why it is lower than asked, if it is
private struct PerformanceRow: View {
    @ObservedObject var performance: PerformanceGovernor
    var body: some View {
        LabeledContent("Now") {
            Text(verbatim: "\(Int(performance.measuredFPS.rounded())) fps · \(String(format: "%.1f", performance.frameMilliseconds)) ms")
                .monospacedDigit()
        }
        if let r = performance.reason {
            Label(reasonText(r), systemImage: r == .lowPower ? "battery.25" : r == .slow ? "tortoise" : "thermometer.medium")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
    private func reasonText(_ r: PerformanceGovernor.Reason) -> LocalizedStringKey {
        switch r {
        case .lowPower: return "Lowered: Low Power Mode is on"
        case .warm: return "Lowered: the device is warm"
        case .hot: return "Lowered: the device is hot (effects off)"
        case .slow: return "Lowered: frames take too long on this device"
        }
    }
}
