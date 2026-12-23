import AppKit
import Carbon.HIToolbox
import SwiftUI

struct RecordedShortcut: Equatable {
    let keyCode: Int
    let carbonModifiers: Int
    let displayString: String
}

extension RecordedShortcut: RawRepresentable {
    // `RecordedShortcut` intentionally does NOT conform to `Codable` itself: Foundation
    // auto-implements `Encodable`/`Decodable` for any `RawRepresentable` type whose
    // `RawValue` is itself `Codable`, by encoding/decoding through `rawValue`. If
    // `RecordedShortcut` were also `Codable`, that generated `encode(to:)` would call
    // `rawValue`, which calls `JSONEncoder().encode(self)`, which calls `encode(to:)`
    // again — infinite recursion and a stack-overflow crash. This private `Wire` type
    // carries the actual `Codable` conformance instead, so there's no cycle.
    private struct Wire: Codable {
        let keyCode: Int
        let carbonModifiers: Int
        let displayString: String
    }

    init?(rawValue: String) {
        guard
            let data = rawValue.data(using: .utf8),
            let wire = try? JSONDecoder().decode(Wire.self, from: data)
        else {
            return nil
        }
        self.init(keyCode: wire.keyCode, carbonModifiers: wire.carbonModifiers, displayString: wire.displayString)
    }

    var rawValue: String {
        let wire = Wire(keyCode: keyCode, carbonModifiers: carbonModifiers, displayString: displayString)
        guard
            let data = try? JSONEncoder().encode(wire),
            let string = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return string
    }
}

extension RecordedShortcut {
    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & controlKey != 0 { flags.insert(.control) }
        if carbonModifiers & optionKey != 0 { flags.insert(.option) }
        if carbonModifiers & shiftKey != 0 { flags.insert(.shift) }
        if carbonModifiers & cmdKey != 0 { flags.insert(.command) }
        return flags
    }

    static let `default` = RecordedShortcut(
        keyCode: kVK_ANSI_M,
        carbonModifiers: cmdKey | shiftKey,
        displayString: "⌘⇧M"
    )
}

private func globalHotKeyEventHandler(eventHandlerCall: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?) -> OSStatus {
    GlobalHotKey.shared.handle(event)
}

final class GlobalHotKey {
    static let shared = GlobalHotKey()

    private static let signature: OSType = 0x4D435348 // "MCSH"

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var onKeyUp: (() -> Void)?

    private init() {}

    func register(_ shortcut: RecordedShortcut, onKeyUp: @escaping () -> Void) {
        self.onKeyUp = onKeyUp
        unregisterCurrent()
        installEventHandlerIfNeeded()

        var newHotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode),
            UInt32(shortcut.carbonModifiers),
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &newHotKeyRef
        )

        guard status == noErr else {
            print("Error registering global hotkey: \(status)")
            return
        }

        hotKeyRef = newHotKeyRef
    }

    private func unregisterCurrent() {
        guard let hotKeyRef else { return }
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil, let dispatcher = GetEventDispatcherTarget() else { return }

        var handler: EventHandlerRef?
        let status = InstallEventHandler(dispatcher, globalHotKeyEventHandler, 0, nil, nil, &handler)
        guard status == noErr, let handler else { return }

        eventHandler = handler

        let eventTypes = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        AddEventTypesToHandler(handler, eventTypes.count, eventTypes)
    }

    fileprivate func handle(_ event: EventRef?) -> OSStatus {
        guard let event else { return OSStatus(eventNotHandledErr) }

        var eventHotKeyID = EventHotKeyID()
        let error = GetEventParameter(
            event,
            UInt32(kEventParamDirectObject),
            UInt32(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &eventHotKeyID
        )

        guard error == noErr, eventHotKeyID.signature == Self.signature else {
            return OSStatus(eventNotHandledErr)
        }

        onKeyUp?()
        return noErr
    }
}

private extension NSEvent.ModifierFlags {
    var carbonModifiers: Int {
        var result = 0
        if contains(.control) { result |= controlKey }
        if contains(.option) { result |= optionKey }
        if contains(.shift) { result |= shiftKey }
        if contains(.command) { result |= cmdKey }
        return result
    }
}

struct ShortcutRecorderView: View {
    @Binding var shortcut: RecordedShortcut
    let onKeyUp: () -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button(isRecording ? "Press shortcut… (Esc to cancel)" : shortcut.displayString) {
            startRecording()
        }
        .disabled(isRecording)
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            defer { stopRecording() }

            if Int(event.keyCode) == kVK_Escape {
                return nil
            }

            let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
            guard !modifiers.isEmpty else { return nil }

            let newShortcut = RecordedShortcut(
                keyCode: Int(event.keyCode),
                carbonModifiers: modifiers.carbonModifiers,
                displayString: Self.displayString(modifiers: modifiers, event: event)
            )
            shortcut = newShortcut
            GlobalHotKey.shared.register(newShortcut, onKeyUp: onKeyUp)

            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    private static func displayString(modifiers: NSEvent.ModifierFlags, event: NSEvent) -> String {
        var symbols = ""
        if modifiers.contains(.control) { symbols += "⌃" }
        if modifiers.contains(.option) { symbols += "⌥" }
        if modifiers.contains(.shift) { symbols += "⇧" }
        if modifiers.contains(.command) { symbols += "⌘" }
        let key = event.charactersIgnoringModifiers?.uppercased() ?? "?"
        return symbols + key
    }
}
