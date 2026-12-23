<img src="docs/icon.png" alt="" width="128" height="128">

# <picture><source media="(prefers-color-scheme: dark)" srcset="docs/wordmark-dark.svg"><img src="docs/wordmark-light.svg" alt="Mute//Check" height="40"></picture>

Mute and unmute your Mac's microphone from anywhere, and always see which state you're in.

## What it does

- **Global shortcut** — toggle mute from any app (⌘⇧M by default, changeable in Settings).
- **On-screen status** — a colored fade around the edges of every display and a badge: red **MUTED**, green **MIC HOT**, or orange **CAN'T MUTE** when a mic in use can't be controlled.
- **Adjustable fade** — set the depth, softness and corner radius of the colored edge in Settings.
- **Hold-to-toggle** — hold a modifier key to flip your mute state and release to restore it, for push-to-talk or push-to-mute. This is the only feature that needs [Accessibility permission](#permissions).
- **Audio Unit for Audio Hijack** — add the Mute//Check block to an [Audio Hijack](https://rogueamoeba.com/audiohijack/) session to mute any mic there, even one macOS can't. It should also load in [other apps that support Audio Units](#other-apps).
- **Every mic at once** — mutes all your physical mics, not just the default, including any you plug in while muted. They stay muted until you unmute, even if macOS or another app tries to turn one back on.

Mute//Check has no Dock or menu bar icon. Use the **Menu** button in the bottom-left corner of each display to open Settings, hide the overlay, or quit.

Microphones without a mute control are muted by setting their input volume to zero. Some audio interfaces offer neither; Mute//Check can't mute those, and warns you when an app is recording from one while you're muted.

## Audio Hijack and other Audio Unit apps

Mute//Check includes an Audio Unit, the standard Mac format for audio plug-ins. It silences the audio passing through it while you're muted, so it works with any mic, including audio interfaces that macOS can't mute. There's nothing extra to install: it's part of the app.

### Audio Hijack

1. Open Mute//Check once, then restart [Audio Hijack](https://rogueamoeba.com/audiohijack/).
2. Find **Mute//Check** under **Audio Unit Effects** in the block list, and drag it in right after your **Input Device** block.

While you're muted the block outputs silence and the recording keeps running. Click the block to see its status, mute or unmute, and change its settings, which are saved with the session:

- **When muted** — silence the audio, or only turn it down. If you turn it down you can still be heard, so the on-screen badge says **TURNED DOWN** instead of MUTED.
- **If Mute//Check isn't running** — pass the audio through, or stay silent. It passes through unless you change this, so quitting while muted makes your mic live in Audio Hijack.

Every Audio Hijack session that records from a mic needs its own block: once one block is running, Mute//Check assumes they all have one.

### Other apps

The Audio Unit is a version 3 (AUv3) effect, so it should also load in other Mac apps that support those, such as:

- [Logic Pro](https://www.apple.com/logic-pro/), [MainStage](https://apps.apple.com/us/app/mainstage/id634159523) and [GarageBand](https://www.apple.com/mac/garageband/)
- [Ableton Live](https://www.ableton.com/en/live/) 11.2 or later
- [REAPER](https://www.reaper.fm/)

Add it as the first effect on your mic's track. In a recording app, what gets saved may be the sound from before any effects, so make a test recording first. Mute//Check has only been tested with Audio Hijack, and the **CAN'T MUTE** warning only takes the block into account there. In other apps you may see the warning even while the block is silencing your mic.

### Zoom, Teams and other call apps

Call apps such as [Zoom](https://www.zoom.com/) and [Microsoft Teams](https://www.microsoft.com/microsoft-teams) generally don't load Audio Units. To use the block with them, send your mic through Audio Hijack to a virtual device made with [Loopback](https://rogueamoeba.com/loopback/), then choose that device as the mic in the call app. Rogue Amoeba [explains the setup](https://rogueamoeba.com/support/knowledgebase/?showArticle=MicEffects&product=Loopback).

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

Mute//Check never records or listens to audio; it only reads and changes the input device's mute and volume settings. In Audio Hijack, the block passes your audio along or silences it, and never stores or sends it. If macOS asks for **Microphone** access, allow it under System Settings → Privacy & Security → Microphone.

**Accessibility** access is optional. Only hold-to-toggle needs it, to notice you pressing and releasing the modifier key while another app is in front. Mute//Check asks for it only when that feature is on. Everything else works without it, including the global shortcut, the on-screen status and the Audio Hijack block. Mute//Check's Settings shows whether it's **Enabled** or **Disabled**; click **Disabled** to open the right page in System Settings.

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
