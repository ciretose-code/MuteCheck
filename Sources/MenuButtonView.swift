import SwiftUI
import AppKit

struct MenuButtonView: View {
    @ObservedObject var appState = AppState.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // The visible button. A plain styled view (not a Menu/Button control), so
        // it always renders solid -- SwiftUI's Menu trigger is backed by a real
        // AppKit control, which macOS dims when its window isn't key, making it
        // look pale/transparent next to OverlayView's plain-view MIC HOT badge
        // (which has no such control chrome). Not hit-testable itself; the
        // MenuTriggerView overlay handles taps.
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
            Text("Menu")
                .font(.system(size: 20, weight: .bold, design: .rounded))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(Color.gray.opacity(0.9))
        .foregroundColor(.white)
        .cornerRadius(30)
        .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 5)
        .allowsHitTesting(false)
        .fixedSize()
        .overlay(
            // A plain NSView (via NSViewRepresentable), not SwiftUI's Menu control.
            // Menu's own trigger keeps some fixed, small hit-testable region
            // regardless of what size its label is given or proposed -- an empty
            // Color.clear label plus .overlay() (which does propose the base
            // view's full size) still wasn't enough to make the whole pill
            // clickable. A plain NSView has no such built-in sizing opinion: its
            // frame is fully controlled by SwiftUI's layout, so the tappable area
            // reliably matches the pill exactly.
            MenuTriggerView(menuProvider: buildMenu)
        )
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        menu.autoenablesItems = false

        let muteItem = ClosureMenuItem(title: "Muted", state: appState.isMuted ? .on : .off) {
            appState.toggleMute()
        }
        muteItem.isEnabled = appState.micState != .unavailable
        menu.addItem(muteItem)
        menu.addItem(ClosureMenuItem(title: "Show Overlay", state: appState.overlayEnabled ? .on : .off) {
            appState.overlayEnabled.toggle()
        })
        menu.addItem(ClosureMenuItem(
            title: "Hold-to-Toggle Mute (\(appState.holdToggleKey.displayName))",
            state: appState.holdToggleEnabled ? .on : .off
        ) {
            appState.holdToggleEnabled.toggle()
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Preferences...") {
            openSettings()
        })
        menu.addItem(ClosureMenuItem(title: "Quit") {
            NSApplication.shared.terminate(nil)
        })

        return menu
    }
}

/// An `NSMenuItem` that runs a closure instead of requiring a separate target/selector.
private class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, state: NSControl.StateValue = .off, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
        self.state = state
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func invoke() {
        handler()
    }
}

/// Bridges a plain, fully SwiftUI-layout-controlled NSView that shows an NSMenu on click.
private struct MenuTriggerView: NSViewRepresentable {
    let menuProvider: () -> NSMenu

    func makeNSView(context: Context) -> ClickCatchingView {
        let view = ClickCatchingView()
        view.menuProvider = menuProvider
        return view
    }

    func updateNSView(_ nsView: ClickCatchingView, context: Context) {
        nsView.menuProvider = menuProvider
    }

    final class ClickCatchingView: NSView {
        var menuProvider: (() -> NSMenu)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let menu = menuProvider?() else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height), in: self)
        }
    }
}

#Preview {
    MenuButtonView()
}
