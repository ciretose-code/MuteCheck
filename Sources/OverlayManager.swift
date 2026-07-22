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
            
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .screenSaver
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            
            let view = OverlayView()
            window.contentView = NSHostingView(rootView: view)
            
            window.makeKeyAndOrderFront(nil)
            windows.append(window)
        }
    }
}
