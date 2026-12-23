# <picture><source media="(prefers-color-scheme: dark)" srcset="docs/wordmark-dark.svg"><img src="docs/wordmark-light.svg" alt="Mute//Check" height="40"></picture>

Mute and unmute your Mac's microphone from anywhere, and always see which state you're in.

## What it does

- **Global shortcut** — toggle mute from any app (⌘⇧M by default, changeable in Settings).
- **On-screen status** — a colored fade around the edges of every display and a badge: red **MUTED**, green **MIC HOT**, or orange **CAN'T MUTE** when a mic in use can't be controlled.
- **Adjustable fade** — set the depth, softness and corner radius of the colored edge in Settings.
- **Hold-to-toggle** — hold a modifier key to flip your mute state and release to restore it, for push-to-talk or push-to-mute.
- **Every mic at once** — mutes all your physical mics, not just the default, including any you plug in while muted. Changes made elsewhere show up too.

Mute//Check has no Dock or menu bar icon. Use the **Menu** button in the bottom-left corner of each display to open Settings, hide the overlay, or quit.

Microphones without a mute control are muted by setting their input volume to zero. Some audio interfaces offer neither; Mute//Check can't mute those, and warns you when an app is recording from one while you're muted.

## Requirements

- macOS 26 Tahoe or later

## Install

Download the DMG from the [latest release](https://github.com/ciretose-code/MuteCheck/releases/latest) and drag MuteCheck to Applications (the app file is `MuteCheck.app`; it calls itself Mute//Check).

To verify a download, get `SHA256SUMS` and `SHA256SUMS.minisig` from the same release, then:

```bash
curl -O https://ciretose.com/ciretose.pub
minisign -Vm SHA256SUMS -p ciretose.pub
shasum -a 256 -c SHA256SUMS
```

## Permissions

Mute//Check never records or listens to audio; it only reads and changes the input device's mute and volume settings. If macOS asks for **Microphone** access, allow it under System Settings → Privacy & Security → Microphone.

Hold-to-toggle needs **Accessibility** access (System Settings → Privacy & Security → Accessibility) to see the modifier key while other apps are in front. Mute//Check asks for it only when you turn that feature on.

## Building from source

Requires Xcode 26 or later.

```bash
git clone https://github.com/ciretose-code/MuteCheck.git
cd MuteCheck
cp Config/Local.xcconfig.template Config/Local.xcconfig
# Set DEVELOPMENT_TEAM in Config/Local.xcconfig to your Apple Team ID
open MuteCheck.xcodeproj
```

Build and run the `MuteCheck` scheme.

`Config/Local.xcconfig` is gitignored so Team IDs stay out of the repo.

## Releasing

Maintainers release with the [`osxr` toolkit](https://github.com/ciretose-code/osxr-skills), configured in `osxr.json`. It needs a Developer ID certificate, a notary profile, and a minisign key. From a clean, synced `main`, do a dry run with `/osxr:release`, then `/osxr:release --apply` to notarize and publish.

## License

MIT. See [LICENSE](LICENSE).
