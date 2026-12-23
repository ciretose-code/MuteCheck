# Replace Menu Bar with an On-Screen Menu Button — Design

## Summary

Remove the `MenuBarExtra` menu bar icon entirely. Replace it with a small, always-visible "Menu" button in the bottom-left corner of the screen (mirroring the existing MIC HOT/MUTED badge's bottom-right position), styled as a neutral gray capsule. Clicking it shows the same native macOS popup menu the menu bar icon used to show (Muted toggle, Show Overlay toggle, Hold-to-Toggle Mute toggle, Preferences, Quit). One button per connected display, matching the existing per-screen overlay behavior.

## Motivation

The user wants a menu-bar-free app: all interaction happens through on-screen controls layered over the desktop, consistent with the existing colored border + mute-status badge.

## Key Design Decisions (from brainstorming)

- **Always visible**: the Menu button does not respect the `overlayEnabled` toggle — it's the app's only control surface now, so hiding the border/badge must not also remove access to the menu.
- **Per-screen**: one Menu button per connected display, matching the existing per-screen overlay windows.
- **Neutral style**: gray capsule, visually distinct from the red/green mute-status badge (which still conveys mute state; the Menu button does not).

## Implementation Approach

### Click-through mechanism (corrected from the initial proposal)

The existing full-screen overlay window sets `ignoresMouseEvents = true`, making the *entire* window click-through at the OS level. `ignoresMouseEvents` is a whole-window property — there is no way to selectively let clicks fall through to a different application's window underneath for only part of a window's area; once a window is hit-testable (`ignoresMouseEvents = false`), the window server routes any click within its frame to that window/app, full stop. A custom `NSView.hitTest(_:)` override only affects which *subview within your own app* claims the point — it cannot hand the click to another application's window below.

So the Menu button is **not** added to the existing full-screen `OverlayView` window. Instead, `OverlayManager` creates a **second, small window per screen** — borderless, `ignoresMouseEvents = false`, sized to fit just the button (via `NSHostingView.fittingSize`), positioned at that screen's bottom-left corner with the same 40pt padding the badge uses from the bottom-right. The existing full-screen border/badge window is completely unchanged.

### New file: `Sources/MenuButtonView.swift`

A small SwiftUI view containing a native `Menu` control:
- Label: gray capsule (`Color.gray.opacity(0.9)`, white text, `cornerRadius(30)`, drop shadow) with a hamburger icon (`line.3.horizontal`) + "Menu" text — same font/padding treatment as the existing badge in `OverlayView.swift`, just gray instead of red/green.
- Menu content: exactly what's in today's `MenuBarExtra` — `Toggle("Muted", ...)`, `Toggle("Show Overlay", ...)`, `Toggle("Hold-to-Toggle Mute (...)", ...)`, `Divider()`, `SettingsLink { Text("Preferences...") }`, `Button("Quit") { NSApplication.shared.terminate(nil) }`.
- `.menuStyle(.borderlessButton)` so the label renders exactly as styled (no default button chrome), `.fixedSize()` so `NSHostingView.fittingSize` reports the compact natural size rather than expanding to fill available space.

### `Sources/OverlayManager.swift` changes

In the same per-screen loop that creates the existing overlay window, also create a second window:
- `NSHostingView(rootView: MenuButtonView())`, read `.fittingSize` for sizing.
- `NSWindow` at `(screen.frame.minX + 40, screen.frame.minY + 40)`, sized to `fittingSize`, `styleMask: [.borderless]`, `isOpaque = false`, `backgroundColor = .clear`, `level = .screenSaver`, `ignoresMouseEvents = false`, same `collectionBehavior` as the existing overlay window.
- Appended to the same `windows` array (identical cleanup semantics: `updateWindows()` already closes and rebuilds everything in `windows` on screen-configuration changes).

`Sources/OverlayView.swift` is **unchanged** — it keeps its existing `overlayEnabled`-gated border/badge behavior; the Menu button is a fully separate view/window.

### `Sources/MuteCheckApp.swift` changes

- Remove the `MenuBarExtra` scene entirely, along with the `appState.isMuted ? "mic.slash.fill" : "mic.fill"` menu bar icon (fully redundant with the badge, which already shows the same icon + state).
- `body` becomes just the `Settings` scene (unchanged internally, including the existing `.onAppear { NSApp.activate() }` fix).
- `SettingsLink` (used inside the new `MenuButtonView`'s menu) continues to work correctly as long as a `Settings` scene exists somewhere in the app, regardless of `MenuBarExtra` being removed — verified by build + manual test, not just assumed.

## Out of Scope

- Any change to `OverlayView.swift`'s border/badge behavior.
- Any change to the global hotkey (`GlobalHotKey`) or hold-to-toggle (`AppDelegate.handleFlagsChanged`) mechanisms — those are unaffected by removing the menu bar.
- Custom popover/panel-based menu UI — using SwiftUI's native `Menu` control (real macOS dropdown) instead, matching what `MenuBarExtra` already provided.

## Manual Verification Plan

No automated test target exists — verification is build success plus a manual walkthrough:
1. No menu bar icon appears anywhere after launch.
2. A gray "Menu" capsule appears in the bottom-left of each connected display, at all times, regardless of the "Show Overlay" setting.
3. Clicking the Menu button shows a native popup menu with all the same items the old menu bar icon had.
4. Muted/Show Overlay/Hold-to-Toggle Mute toggles all function identically to before.
5. Clicking "Preferences..." opens the Settings window (using the existing activation fix — comes to the front).
6. Clicking "Quit" quits the app.
7. Clicking anywhere on the border/badge overlay (outside the Menu button's actual clickable area) still passes clicks through to whatever's underneath, unaffected by the new button window.
8. Toggling "Show Overlay" off hides the border/badge but the Menu button remains visible and functional.
