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

    @Published var isMuted: Bool = false
    @AppStorage("holdToggleEnabled") var holdToggleEnabled: Bool = false
    @AppStorage("holdToggleKey") var holdToggleKey: HoldToggleKey = .rightOption
    @AppStorage("overlayEnabled") var overlayEnabled: Bool = true
    @AppStorage("toggleMuteShortcut") var toggleMuteShortcut: RecordedShortcut = .default

    private init() {
        self.isMuted = AudioController.shared.isMuted

        AudioController.shared.muteChangeListener = { [weak self] muted in
            DispatchQueue.main.async {
                self?.isMuted = muted
            }
        }
    }

    func toggleMute() {
        isMuted.toggle()
        AudioController.shared.isMuted = isMuted
    }

    func setMute(_ muted: Bool) {
        if isMuted != muted {
            isMuted = muted
            AudioController.shared.isMuted = isMuted
        }
    }
}
