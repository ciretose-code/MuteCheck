import Cocoa
import SwiftUI

class OverlayManager {
    static let shared = OverlayManager()

    var windows: [NSWindow] = []

    func setupOverlays() {
        updateWindows()
        NotificationCenter.default.addObserver(self, selector: #selector(updateWindows), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc func updateWindows() {
        windows.forEach { $0.close() }
        windows.removeAll()

        for screen in NSScreen.screens {
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )

            // ARC owns this window; without this, close() releases it a second time.
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .screenSaver
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

            let view = OverlayView()
            window.contentView = NSHostingView(rootView: view)

            window.makeKeyAndOrderFront(nil)
            windows.append(window)

            windows.append(makeMenuButtonWindow(on: screen))
        }
    }

    private func makeMenuButtonWindow(on screen: NSScreen) -> NSWindow {
        let hostingView = NSHostingView(rootView: MenuButtonView())
        let size = hostingView.fittingSize
        let padding: CGFloat = 40

        let window = NSWindow(
            contentRect: NSRect(
                x: screen.frame.minX + padding,
                y: screen.frame.minY + padding,
                width: size.width,
                height: size.height
            ),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .screenSaver
        window.ignoresMouseEvents = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.contentView = hostingView

        window.makeKeyAndOrderFront(nil)
        return window
    }
}
