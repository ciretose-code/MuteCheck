import SwiftUI
import AppKit

@main
struct MuteCheckApp: App {
    @StateObject private var appState = AppState.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            VStack(alignment: .leading, spacing: 20) {
                Form {
                    LabeledContent("Toggle Mute:") {
                        ShortcutRecorderView(shortcut: $appState.toggleMuteShortcut) {
                            AppState.shared.toggleMute(viaShortcut: true)
                        }
                    }
                    Picker("Hold Key:", selection: $appState.holdToggleKey) {
                        ForEach(HoldToggleKey.allCases) { key in
                            Text(key.displayName).tag(key)
                        }
                    }
                    LabeledContent("") {
                        Text("Hold the selected key to temporarily flip your mute state; release to restore it.\n(Requires Accessibility Permissions)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                    GlowSlider(label: "Fade Depth:", value: $appState.glowDepth, range: 4...60)
                    GlowSlider(label: "Fade Softness:", value: $appState.glowSoftness, range: 0...30)
                    GlowSlider(label: "Corner Radius:", value: $appState.glowCornerRadius, range: 0...96)
                    LabeledContent("") {
                        Button("Reset Fade") { appState.resetGlow() }
                    }
                }
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 24)
            .frame(width: 400)
            .background(StyledWindowTitle())
            .onAppear {
                // LSUIElement (accessory) apps don't activate themselves when opening a
                // window, so it can open behind whatever's currently focused even though
                // it's on-screen. (The window's position itself is left alone: AppKit
                // restores it to wherever the user last had it, on whichever display
                // System Settings > Displays has configured as primary — overriding that
                // would be wrong for anyone whose primary display isn't their built-in one.)
                NSApp.activate()
            }
        }
    }
}

/// Draws the app name with colored slashes in the window's standard title bar.
/// A window title is plain text, and a toolbar would make the title bar much taller.
struct StyledWindowTitle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TitleInstaller() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class TitleInstaller: NSView {
        private static let titleID = NSUserInterfaceItemIdentifier("StyledWindowTitle")

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window,
                  let titlebar = window.standardWindowButton(.closeButton)?.superview,
                  !titlebar.subviews.contains(where: { $0.identifier == Self.titleID })
            else { return }

            // Hidden, not cleared: VoiceOver and Mission Control still use it.
            window.titleVisibility = .hidden

            // The slashes match the overlay's live (green) and muted (red) colors.
            let title = NSHostingView(rootView:
                Text("Mute\(Text("/").foregroundStyle(.green))\(Text("/").foregroundStyle(.red))Check Settings")
                    .font(.headline)
                    .accessibilityHidden(true)
            )
            title.identifier = Self.titleID
            title.translatesAutoresizingMaskIntoConstraints = false
            titlebar.addSubview(title)
            NSLayoutConstraint.activate([
                title.centerXAnchor.constraint(equalTo: titlebar.centerXAnchor),
                title.centerYAnchor.constraint(equalTo: titlebar.centerYAnchor),
            ])
        }
    }
}

/// A whole-number slider with its current value beside it.
struct GlowSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        LabeledContent(label) {
            HStack {
                // Rounded here rather than with `step:`, which draws a tick per value.
                Slider(value: Binding(get: { value }, set: { value = $0.rounded() }), in: range)
                    .accessibilityLabel(label)
                Text("\(Int(value))")
                    .monospacedDigit()
                    .frame(width: 28, alignment: .trailing)
            }
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var globalMonitor: Any?
    private var settingsObserver: Any?

    private let accessibilityPrompter = AccessibilityPrompter(
        isHoldEnabled: { AppState.shared.holdToggleEnabled },
        isTrusted: { AXIsProcessTrusted() },
        prompt: {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        OverlayManager.shared.setupOverlays()

        GlobalHotKey.shared.register(AppState.shared.toggleMuteShortcut) {
            AppState.shared.toggleMute(viaShortcut: true)
        }

        // Global hold-to-toggle needs Accessibility access.
        accessibilityPrompter.promptIfNeeded()

        setupHoldToggleMonitor()

        // Disabling or changing the hold key mid-hold must still restore the mic.
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            AppState.shared.holdToToggle.settingsChanged()
            self?.accessibilityPrompter.promptIfNeeded()
        }
    }

    func handleFlagsChanged(_ event: NSEvent) {
        AppState.shared.holdToToggle.flagsChanged(keyCode: event.keyCode, flags: event.modifierFlags)
    }

    func setupHoldToggleMonitor() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
        }

        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
    }
}
