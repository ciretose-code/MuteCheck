# Mic//Check

Mute and unmute your Mac's microphone from anywhere, and always see which state you're in.

## What it does

- **Global shortcut** — toggle mute from any app (⌘⇧M by default, changeable in Preferences).
- **On-screen status** — a border around every display and a badge: red **MUTED**, green **MIC HOT**, or orange **CAN'T MUTE** when the input device can't be controlled.
- **Hold-to-toggle** — hold a modifier key to flip your mute state and release to restore it, for push-to-talk or push-to-mute.
- **Follows your devices** — changes made elsewhere show up, and if you're muted, a newly selected input device is muted too.

Mic//Check has no Dock or menu bar icon. Use the **Menu** button in the bottom-left corner of each display to open Preferences, hide the overlay, or quit.

Microphones without a mute control are muted by setting their input volume to zero.

## Requirements

- macOS 14 Sonoma or later

## Install

Download the DMG from the [latest release](https://github.com/ciretose-code/MicCheck/releases/latest) and drag MicCheck to Applications (the app file is `MicCheck.app`; it calls itself Mic//Check).

To verify a download, get `SHA256SUMS` and `SHA256SUMS.minisig` from the same release, then:

```bash
curl -O https://ciretose.com/ciretose.pub
minisign -Vm SHA256SUMS -p ciretose.pub
shasum -a 256 -c SHA256SUMS
```

## Permissions

Mic//Check never records or listens to audio; it only reads and changes the input device's mute and volume settings. If macOS asks for **Microphone** access, allow it under System Settings → Privacy & Security → Microphone.

Hold-to-toggle needs **Accessibility** access (System Settings → Privacy & Security → Accessibility) to see the modifier key while other apps are in front. Mic//Check asks for it only when you turn that feature on.

## Building from source

Requires Xcode 26 or later.

```bash
git clone https://github.com/ciretose-code/MicCheck.git
cd MicCheck
cp Config/Local.xcconfig.template Config/Local.xcconfig
# Set DEVELOPMENT_TEAM in Config/Local.xcconfig to your Apple Team ID
open MicCheck.xcodeproj
```

Build and run the `MicCheck` scheme.

`Config/Local.xcconfig` is gitignored so Team IDs stay out of the repo.

## Releasing

Maintainers release with the [`osxr` toolkit](https://github.com/ciretose-code/osxr-skills), configured in `osxr.json`. It needs a Developer ID certificate, a notary profile, and a minisign key. From a clean, synced `main`, do a dry run with `/osxr:release`, then `/osxr:release --apply` to notarize and publish.

## License

MIT. See [LICENSE](LICENSE).
