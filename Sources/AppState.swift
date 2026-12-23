import SwiftUI
import AppKit

enum HoldToggleKey: Int, CaseIterable, Identifiable {
    case leftOption = 58, rightOption = 61
    case leftCommand = 55, rightCommand = 54
    case leftShift = 56, rightShift = 60
    case leftControl = 59, rightControl = 62

    var id: Int { rawValue }

    var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .leftOption, .rightOption: return .option
        case .leftCommand, .rightCommand: return .command
        case .leftShift, .rightShift: return .shift
        case .leftControl, .rightControl: return .control
        }
    }

    var displayName: String {
        switch self {
        case .leftOption: return "Left Option"
        case .rightOption: return "Right Option"
        case .leftCommand: return "Left Command"
        case .rightCommand: return "Right Command"
        case .leftShift: return "Left Shift"
        case .rightShift: return "Right Shift"
        case .leftControl: return "Left Control"
        case .rightControl: return "Right Control"
        }
    }
}

class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var micState: MicState
    @AppStorage("holdToggleEnabled") var holdToggleEnabled: Bool = false
    @AppStorage("holdToggleKey") var holdToggleKey: HoldToggleKey = .rightOption
    @AppStorage("overlayEnabled") var overlayEnabled: Bool = true
    @AppStorage("glowDepth") var glowDepth: Double = EdgeGlow.defaultDepth
    @AppStorage("glowSoftness") var glowSoftness: Double = EdgeGlow.defaultSoftness
    @AppStorage("glowCornerRadius") var glowCornerRadius: Double = EdgeGlow.defaultCornerRadius
    @AppStorage("toggleMuteShortcut") var toggleMuteShortcut: RecordedShortcut = .default

    /// True only when the hardware confirms the default mic is muted.
    var isMuted: Bool { micState.isMuted }

    private var inUseTimer: Timer?

    private(set) lazy var holdToToggle = HoldToToggle(
        isMuted: { [unowned self] in isMuted },
        isAvailable: { [unowned self] in micState != .unavailable },
        setMute: { [unowned self] in setMute($0) },
        enabledKey: { [unowned self] in holdToggleEnabled ? holdToggleKey : nil },
        shortcutModifiers: { [unowned self] in toggleMuteShortcut.modifierFlags }
    )

    private init() {
        micState = AudioController.shared.state

        AudioController.shared.onChange = { [weak self] state in
            self?.micState = state
        }

        AudioController.shared.onBlockRequest = { [weak self] muted in
            if self?.isMuted != muted { self?.toggleMute() }
        }

        // Nothing announces an app starting to record, or an Audio Hijack block that vanished.
        let timer = Timer(timeInterval: 2, repeats: true) { _ in
            AudioController.shared.refresh()
            AccessibilityStatus.shared.refresh()
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        inUseTimer = timer
    }

    func resetGlow() {
        glowDepth = EdgeGlow.defaultDepth
        glowSoftness = EdgeGlow.defaultSoftness
        glowCornerRadius = EdgeGlow.defaultCornerRadius
    }

    func toggleMute(viaShortcut: Bool = false) {
        holdToToggle.toggle(viaShortcut: viaShortcut)
    }

    func setMute(_ muted: Bool) {
        if isMuted != muted {
            AudioController.shared.setMuted(muted)
        }
    }
}

extension HoldToggleKey {
    /// The device-dependent modifier bit (IOKit's IOLLEvent.h). `modifierFlag` can't
    /// tell left from right, so it stays set while the other key of a pair is held.
    private var deviceMask: UInt {
        switch self {
        case .leftControl: return 0x0001
        case .leftShift: return 0x0002
        case .rightShift: return 0x0004
        case .leftCommand: return 0x0008
        case .rightCommand: return 0x0010
        case .leftOption: return 0x0020
        case .rightOption: return 0x0040
        case .rightControl: return 0x2000
        }
    }

    func isDown(in flags: NSEvent.ModifierFlags) -> Bool {
        flags.rawValue & deviceMask != 0
    }
}

/// Flips mute while the hold key is down and restores it on release.
final class HoldToToggle {
    private let isMuted: () -> Bool
    private let isAvailable: () -> Bool
    private let setMute: (Bool) -> Void
    /// The configured key, or nil when hold-to-toggle is off.
    private let enabledKey: () -> HoldToggleKey?
    private let shortcutModifiers: () -> NSEvent.ModifierFlags

    private var hold: (key: HoldToggleKey, priorMuted: Bool)?

    init(
        isMuted: @escaping () -> Bool,
        isAvailable: @escaping () -> Bool,
        setMute: @escaping (Bool) -> Void,
        enabledKey: @escaping () -> HoldToggleKey?,
        shortcutModifiers: @escaping () -> NSEvent.ModifierFlags
    ) {
        self.isMuted = isMuted
        self.isAvailable = isAvailable
        self.setMute = setMute
        self.enabledKey = enabledKey
        self.shortcutModifiers = shortcutModifiers
    }

    func flagsChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        if let hold {
            // Any modifier event will do, which also catches a release we never saw.
            if !hold.key.isDown(in: flags) { endHold() }
            return
        }

        guard let key = enabledKey(), Int(keyCode) == key.rawValue, key.isDown(in: flags), isAvailable() else { return }
        let prior = isMuted()
        hold = (key, prior)
        setMute(!prior)
    }

    /// Ends a hold whose key has since been disabled or changed.
    func settingsChanged() {
        if let hold, enabledKey() != hold.key { endHold() }
    }

    /// An explicit toggle replaces any hold in progress, so releasing doesn't undo it.
    func toggle(viaShortcut: Bool) {
        var target = !isMuted()
        // If typing the shortcut itself started the hold, the flip wasn't intended:
        // toggle from the state before it.
        if viaShortcut, let hold, shortcutModifiers().contains(hold.key.modifierFlag) {
            target = !hold.priorMuted
        }
        hold = nil
        setMute(target)
    }

    private func endHold() {
        guard let prior = hold?.priorMuted else { return }
        hold = nil
        setMute(prior)
    }
}

/// Whether macOS lets this app see modifier keys pressed in other apps, which hold-to-toggle needs.
/// macOS doesn't announce changes, so `AppState` calls `refresh()` on its timer.
final class AccessibilityStatus: ObservableObject {
    static let shared = AccessibilityStatus(
        isTrusted: { AXIsProcessTrusted() },
        request: {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            AXIsProcessTrustedWithOptions(options as CFDictionary)
        },
        openSettings: {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    )

    @Published private(set) var isEnabled: Bool
    var onGranted: (() -> Void)?

    private let isTrusted: () -> Bool
    private let request: () -> Void
    private let openSettings: () -> Void

    init(isTrusted: @escaping () -> Bool, request: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.isTrusted = isTrusted
        self.request = request
        self.openSettings = openSettings
        isEnabled = isTrusted()
    }

    func refresh() {
        let trusted = isTrusted()
        guard trusted != isEnabled else { return }
        isEnabled = trusted
        if trusted { onGranted?() }
    }

    /// Asking first adds the app to the list in System Settings, so there is a switch to turn on.
    func enable() {
        refresh()
        guard !isEnabled else { return }
        request()
        openSettings()
    }

    func prompt() { request() }
}

/// Asks for Accessibility access only once hold-to-toggle is actually in use.
final class AccessibilityPrompter {
    private let isHoldEnabled: () -> Bool
    private let isTrusted: () -> Bool
    private let prompt: () -> Void
    private var hasPrompted = false

    init(isHoldEnabled: @escaping () -> Bool, isTrusted: @escaping () -> Bool, prompt: @escaping () -> Void) {
        self.isHoldEnabled = isHoldEnabled
        self.isTrusted = isTrusted
        self.prompt = prompt
    }

    func promptIfNeeded() {
        guard !hasPrompted, isHoldEnabled(), !isTrusted() else { return }
        hasPrompted = true
        prompt()
    }
}
