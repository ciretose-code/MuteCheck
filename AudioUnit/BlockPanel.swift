import Combine
import CoreAudioKit
import SwiftUI

/// The panel that opens when the block is clicked in Audio Hijack. Also creates the block.
final class BlockViewController: AUViewController, AUAudioUnitFactory {
    private let model = BlockModel()

    override func loadView() {
        view = NSHostingView(rootView: BlockPanel(model: model))
        preferredContentSize = view.fittingSize
    }

    // Called off the main thread.
    func createAudioUnit(with description: AudioComponentDescription) throws -> AUAudioUnit {
        let block = try MuteBlock(componentDescription: description, options: [])
        DispatchQueue.main.async { self.model.block = block }
        return block
    }
}

/// Mirrors the block. Polled, because the host and the app can both change it at any time.
final class BlockModel: ObservableObject {
    var block: MuteBlock? { didSet { refresh() } }

    @Published private(set) var appState = MuteBlockAppState.notRunning
    @Published private(set) var silentWithoutApp = false
    @Published private(set) var lowersWhenMuted = false
    @Published private(set) var loweredLevel: Double = -20

    func refresh() {
        guard let block else { return }
        update(\.appState, block.appState)
        update(\.silentWithoutApp, value(.silentWithoutApp) >= 0.5)
        update(\.lowersWhenMuted, value(.lowersWhenMuted) >= 0.5)
        update(\.loweredLevel, Double(value(.loweredLevel)))
    }

    func set(_ setting: MuteBlockSetting, _ value: Double) {
        parameter(setting)?.value = AUValue(value)
        refresh()
    }

    func toggleMute() {
        block?.requestMuted(appState != .muted)
    }

    private func parameter(_ setting: MuteBlockSetting) -> AUParameter? {
        block?.parameterTree?.parameter(withAddress: setting.rawValue)
    }

    private func value(_ setting: MuteBlockSetting) -> AUValue { parameter(setting)?.value ?? 0 }

    private func update<Value: Equatable>(_ path: ReferenceWritableKeyPath<BlockModel, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }
}

struct BlockPanel: View {
    @ObservedObject var model: BlockModel
    private let timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Flatline().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    // The slashes match the app's live (green) and muted (red) colors.
                    Text("Mute\(Text("/").foregroundStyle(.green))\(Text("/").foregroundStyle(.red))Check")
                        .font(.title3.bold())
                        .accessibilityLabel("Mute Check")
                    Text(model.lowersWhenMuted
                        ? "Turns this audio down while Mute//Check is muted."
                        : "Silences this audio while Mute//Check is muted.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Label(status.text, systemImage: status.symbol)
                    .font(.system(.body, design: .rounded).bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(status.color, in: .capsule)
                Spacer()
                Button(model.appState == .muted ? "Unmute" : "Mute", action: model.toggleMute)
                    .disabled(model.appState == .notRunning)
            }
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)

            Divider()

            Picker("When muted:", selection: binding(\.lowersWhenMuted, .lowersWhenMuted)) {
                Text("Silence").tag(false)
                Text("Turn down").tag(true)
            }
            // Always laid out, because Audio Hijack sizes its panel only once.
            VStack(alignment: .leading, spacing: 4) {
                Slider(
                    value: Binding(get: { model.loweredLevel }, set: { model.set(.loweredLevel, $0.rounded()) }),
                    in: -40 ... -6
                ) {
                    Text("Level:")
                }
                Text("\(Int(model.loweredLevel)) dB")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .opacity(model.lowersWhenMuted ? 1 : 0.35)
            .disabled(!model.lowersWhenMuted)

            Picker("If Mute//Check isn't running:", selection: binding(\.silentWithoutApp, .silentWithoutApp)) {
                Text("Pass through").tag(false)
                Text("Stay silent").tag(true)
            }
        }
        .padding(16)
        .frame(width: 360)
        .onReceive(timer) { _ in model.refresh() }
    }

    private var status: (text: String, symbol: String, color: Color) {
        switch model.appState {
        case .live: return ("MIC HOT", "mic.fill", .green)
        case .muted where model.lowersWhenMuted: return ("TURNED DOWN", "exclamationmark.triangle.fill", .orange)
        case .muted: return ("MUTED", "mic.slash.fill", .red)
        default: return ("NOT RUNNING", "moon.zzz.fill", .gray)
        }
    }

    private var explanation: String {
        switch model.appState {
        case .live: return "Audio is passing through."
        case .muted where model.lowersWhenMuted: return "Turned down, but you can still be heard."
        case .muted: return "Nothing gets past this block."
        default: return model.silentWithoutApp
            ? "Mute//Check isn't running, so this audio is silent."
            : "Mute//Check isn't running, so audio is passing through."
        }
    }

    private func binding(_ path: KeyPath<BlockModel, Bool>, _ setting: MuteBlockSetting) -> Binding<Bool> {
        Binding(get: { model[keyPath: path] }, set: { model.set(setting, $0 ? 1 : 0) })
    }
}

/// The app icon, drawn here because the extension has no copy of it.
private struct Flatline: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 1024, y: size.height / 1024)
            let tile = Path(roundedRect: CGRect(x: 0, y: 0, width: 1024, height: 1024), cornerRadius: 230, style: .continuous)
            context.fill(tile, with: .linearGradient(
                Gradient(colors: [Color(red: 0.13, green: 0.19, blue: 0.23), Color(red: 0.04, green: 0.06, blue: 0.08)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: 1024)
            ))
            for (x, height) in [(212.0, 150.0), (312, 330), (412, 520), (512, 300)] {
                let bar = CGRect(x: x - 34, y: 512 - height / 2, width: 68, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 34), with: .color(.green))
            }
            for x in [612.0, 712, 812] {
                context.fill(Path(ellipseIn: CGRect(x: x - 36, y: 476, width: 72, height: 72)), with: .color(.red))
            }
        }
        .accessibilityHidden(true)
    }
}
