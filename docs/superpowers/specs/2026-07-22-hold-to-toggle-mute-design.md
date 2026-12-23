# Hold-to-Toggle Mute — Design

## Summary

Replace the existing "Push-To-Talk Mode (Right Option)" feature with a single adaptive **hold-to-toggle** mode: holding a configurable modifier key temporarily flips the current mute state, and releasing it restores whatever the state was before the key was pressed. This means the same key acts as push-to-talk when the mic is currently muted, and as push-to-mute when the mic is currently unmuted — one behavior, no separate modes to configure.

The hold key becomes user-configurable via a picker of the 8 left/right modifier keys (Option, Command, Shift, Control), defaulting to Right Option to preserve today's behavior.

## Motivation

Today's push-to-talk always assumes the resting state is "muted" — pressing the key always unmutes, releasing always re-mutes. There's no equivalent for the opposite case (briefly muting while normally unmuted, e.g. to cough). Rather than adding a second, separate "push-to-mute" toggle, the state is captured and flipped at press-time, so the same key covers both cases automatically based on current mute state.

## Behavior

- **Key down** (matching the configured hold key): read `AppState.shared.isMuted`, store it, then set mute to the opposite value.
- **Key up**: restore mute to the stored value from key-down. Clear the stored value.
- If the hold-to-toggle feature is disabled, the monitor takes no action (existing gating behavior, preserved).

### Accepted limitation (carried over from current behavior)

If the mute state changes through some other path while the key is held (menu toggle, hardware mute button, another app), release still restores the value captured at press-time, not whatever the state was immediately before release. The current implementation already has this same blind-restore behavior; this design does not change or fix it.

## Data Model Changes (`Sources/AppState.swift`)

- New enum:

  ```swift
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
          case .leftOption: "Left Option"
          case .rightOption: "Right Option"
          case .leftCommand: "Left Command"
          case .rightCommand: "Right Command"
          case .leftShift: "Left Shift"
          case .rightShift: "Right Shift"
          case .leftControl: "Left Control"
          case .rightControl: "Right Control"
          }
      }
  }
  ```

  Raw values are the standard macOS virtual keycodes for these modifier keys — fixed and keyboard-layout-independent.

- Rename `@AppStorage("pushToTalkEnabled") var pushToTalkEnabled: Bool` → `@AppStorage("holdToggleEnabled") var holdToggleEnabled: Bool = false`. This is a storage-key rename; any previously persisted value under the old key is abandoned and the setting resets to its default (`false`). Acceptable since this feature hasn't shipped to other users yet.
- New: `@AppStorage("holdToggleKey") var holdToggleKey: HoldToggleKey = .rightOption`. `@AppStorage` supports `RawRepresentable` types with an `Int` raw value directly, so no manual encode/decode is needed.

## Key Detection Changes (`Sources/MuteCheckApp.swift`, `AppDelegate`)

Today, `setupPushToTalkMonitor()` registers a global `NSEvent` monitor and a local `NSEvent` monitor, each with its own independent closure duplicating the same hardcoded `keyCode == 61` check and mute logic.

This design consolidates both closures to call one shared method, backed by one instance-level piece of state:

```swift
var holdStartMuteState: Bool?

func handleFlagsChanged(_ event: NSEvent) {
    guard AppState.shared.holdToggleEnabled else { return }
    let key = AppState.shared.holdToggleKey
    guard event.keyCode == key.rawValue else { return }

    let isKeyDown = event.modifierFlags.contains(key.modifierFlag)
    if isKeyDown {
        let current = AppState.shared.isMuted
        holdStartMuteState = current
        AppState.shared.setMute(!current)
    } else if let priorState = holdStartMuteState {
        AppState.shared.setMute(priorState)
        holdStartMuteState = nil
    }
}
```

Both the global and local monitors call `handleFlagsChanged(event)` (the local monitor still returns `event` afterward, unchanged from today). Sharing one `holdStartMuteState` property (rather than a variable captured per-closure) is required — otherwise the global and local monitor closures would each track press/release independently and could desync (e.g. press captured by one monitor, release observed by the other).

## UI Changes

**`MuteCheckApp.swift` — MenuBarExtra dropdown:**
Replace:
```swift
Toggle("Push-To-Talk Mode (Right Option)", isOn: $appState.pushToTalkEnabled)
```
with:
```swift
Toggle("Hold-to-Toggle Mute (\(appState.holdToggleKey.displayName))", isOn: $appState.holdToggleEnabled)
```

**`MuteCheckApp.swift` — Preferences (`Settings` scene):**
Add a picker next to the existing `KeyboardShortcuts.Recorder`:
```swift
Picker("Hold Key:", selection: $appState.holdToggleKey) {
    ForEach(HoldToggleKey.allCases) { key in
        Text(key.displayName).tag(key)
    }
}
```
Update the caption text from describing "temporarily unmute" to describing the flip/restore behavior, e.g.:
> "Hold the selected key to temporarily flip your mute state; release to restore it.\n(Requires Accessibility Permissions)"

## Out of Scope

- Making the hold key an arbitrary (non-modifier) key via `KeyboardShortcuts.Recorder` — explicitly rejected in favor of the fixed modifier-key picker (better fits the "hold while doing something else" ergonomics).
- Correcting the stale-restore-on-external-change limitation described above.
- Any change to `AudioController` or `OverlayView` — both already operate purely on `AppState.isMuted` and need no changes.

## Manual Verification Plan

No automated tests exist in this repo (confirmed: no test target). Verify manually after building:
1. Default state: hold-to-toggle disabled, key defaults to Right Option — confirm menu shows "Hold-to-Toggle Mute (Right Option)" unchecked.
2. Enable the toggle, mic unmuted: hold Right Option → overlay/menu icon shows muted; release → returns to unmuted.
3. Manually mute via the menu, then hold Right Option → overlay/menu icon shows unmuted; release → returns to muted.
4. In Preferences, change the hold key (e.g. to Left Command); confirm the menu label updates and the old key (Right Option) no longer triggers the behavior while the new one does.
5. Disable the toggle; confirm holding any modifier key has no effect on mute state.
