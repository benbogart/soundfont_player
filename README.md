# SoundFont Player

A free, open-source SoundFont 2 (`.sf2`) player for iPad, packaged as an AUv3 instrument so GarageBand, AUM, Cubasis and other Audio Unit hosts can load it as a plugin. It also ships as a standalone app that runs the same audio unit in-process, with a touch keyboard for auditioning presets.

## Status

**Works inside GarageBand on a real iPad** (verified 2026-11-04 on a 2017 12.9-inch iPad Pro, iPadOS 17.7, free developer account):

- GarageBand lists "SoundFont Player" under External > Audio Unit Extensions and loads it.
- The plugin UI renders in GarageBand's instrument area; an .sf2 imported inside the plugin plays from GarageBand's keyboard.
- Closing and reopening the song restores the font and preset.

Still true: fonts imported in the app are **not** visible to the plugin, because App Groups need a paid developer account. Import inside the plugin for now (Browse > On My iPad > SoundFont Player shows the app's fonts). The voice counter in the header is unlabelled. No app icon yet.

Simulator notes: `--self-test-extension` launches the app in a mode that lists, instantiates (out-of-process) and renders through the extension, printing `SELFTEST:` lines. If the Mac's default output device keeps switching (AirPods flapping), the simulator audio engine rebuilds every few seconds; that is the Mac, not the app. The extension only registered with the iPad after GarageBand had been opened once.

## Why this exists

The comparable iPad apps are paid or closed source: [SoundFonts](https://github.com/bradhowes/SoundFonts) by Brad Howes ($7.99) and FontStack ($14.99). There is no free SoundFont AUv3 on the App Store. This project is built on Brad Howes' MIT-licensed C++ synthesizer, [SF2Lib](https://github.com/bradhowes/SF2Lib).

## Architecture

Three parts, two of which share a local Swift package:

```
 +--------------------------+     +----------------------------+
 | SoundFontPlayer (app)    |     | SoundFontPlayerAU (.appex) |
 | AVAudioEngine hosts the  |     | AUv3, type aumu            |
 | audio unit in-process;   |     | AudioUnitViewController    |
 | doubles as test harness  |     | : AUAudioUnitFactory       |
 +------------+-------------+     +-------------+--------------+
              \                                 /
               v                               v
        +--------------------------------------------+
        | SoundFontKit (local Swift package)         |
        | SoundFontAudioUnit, SoundFontLibrary,      |
        | SoundFontFile/PresetInfo, FontSelection,   |
        | PlayerModel, PlayerView, KeyboardView      |
        +----------------------+---------------------+
                               | Swift C++ interop
                               v
        +--------------------------------------------+
        | SF2Lib 8.14.5 (C++, MIT) - the synth engine|
        +--------------------------------------------+
```

1. **SoundFontPlayerAU** is an AUv3 extension of type `aumu` (music device). Its principal class, `AudioUnitViewController`, implements `AUAudioUnitFactory` and hosts the SwiftUI `PlayerView`.
2. **SoundFontPlayer** is the container app. It calls `AUAudioUnit.registerSubclass` and `AVAudioUnit.instantiate` to build the identical `SoundFontAudioUnit` inside an `AVAudioEngine`, so the audio path can be tested without a plugin host. The in-process registration uses its own component subtype (`SFPi`, derived from the extension's `SFPl`): registering under the extension's description makes iOS hand back an out-of-process proxy to the extension instead.
3. **SoundFontKit** holds everything shared: the `AUAudioUnit` subclass, file storage, SF2 metadata parsing, host-state encoding, the model and the SwiftUI views.

SF2Lib is pinned to exactly 8.14.5 and used through Swift C++ interop (`SWIFT_OBJC_INTEROP_MODE=objcxx` on all targets, `.interoperabilityMode(.Cxx)` in the package). It implements all SF2 generators and modulators. Voice count is `SF2_VOICE_COUNT` (64) in `Config/Shared.xcconfig`.

## How audio flows

**Busses.** SF2Lib has no built-in reverb or chorus. It renders three busses: dry, chorus send and reverb send. The audio unit exposes a single stereo output bus to the host, which keeps host compatibility high (GarageBand in particular). Internally it configures the engine for 3 busses, renders the two send busses into private scratch buffers each cycle, and renders dry into the host's buffer. The send buffers are currently discarded; reverb and chorus processing of them is a planned next step, so there are no effects yet.

**Threading.** `internalRenderBlock` is allocation-free and only calls the engine's Objective-C render block. Every change to what the engine plays goes through `scheduleMIDIEventBlock` as MIDI, so the engine consumes it on the render thread at the right sample time:

- note on/off and all-notes-off / all-sound-off are plain MIDI;
- switching preset, and even loading a file while rendering, uses a SysEx that SF2Lib defines for "load file, use preset N";
- when render resources are not allocated there is no render thread, so loading is done synchronously.

**Host state.** `fullState` stores namespaced keys (`com.benbogart.sfp.*`): file name inside the library, preset index, preset name, bank and program, so a GarageBand song reopens with the same sound. The `fullState` setter deliberately does not call `super`, because `AUAudioUnit`'s own setter throws an Objective-C exception on dictionaries it did not produce. Consequence: font and preset are restored, engine parameter values are not yet. If the saved font is not in the current library, the UI shows a warning asking you to import it.

**File storage.** `SoundFontLibrary` uses the App Group container if the entitlement is present and the container is writable, otherwise the process's own Documents directory. App Groups need a paid Apple Developer team, so for now the app and the extension each have their own library. To use a font inside GarageBand you must import it in the plugin's own UI (Import button, document picker). The app's Documents folder is exposed to the Files app (`UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`) so `.sf2` files can be dropped in there. Both entitlements files contain the App Groups key commented out, ready to enable.

**Memory.** iOS AUv3 extensions run under a hard per-host memory cap shared across all instances (historically around 360-512 MB). SF2Lib loads samples into RAM, so large General MIDI fonts are a real risk (FluidR3 is about 140 MB). Memory-mapped or on-demand sample loading is on the roadmap.

## Building

Prerequisites: Xcode 27 (developed with 27.2), iOS 17.0 deployment target, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
make project     # generate SoundFontPlayer.xcodeproj from project.yml
make build-sim   # build app + extension for the iOS Simulator (no signing)
make test        # run SoundFontKit tests on "iPad Pro 13-inch (M5)"
make clean       # remove generated project, DerivedData, build
```

The `.xcodeproj` is generated and gitignored; edit `project.yml` and `Config/Shared.xcconfig`, not the project.

The render tests need a SoundFont and skip without one:

```sh
TEST_RUNNER_SF2_TEST_FILE=/path/to/font.sf2 make test
```

With a font they verify that presets parse, that a note-on renders non-silent audio, and that `fullState` round-trips between two instances. The `FontSelection` tests run without a font. `.sf2` files are gitignored and none are bundled. Free test fonts: GeneralUser GS (permissive license), FreeFont, FluidR3_GM.

## Running in GarageBand

Not yet verified (see Status). The intended flow:

1. Install the app on an iPad (see "What you need to do"). The extension is embedded in it.
2. Open GarageBand, then Tracks > External > Audio Unit Extensions, and pick **BenB: SoundFont Player**.
3. Open the plugin UI and tap **Import** to pick an `.sf2` from Files. Until App Groups are enabled, fonts in the app's Documents folder are not visible to the plugin.
4. Choose a font and a preset, then play the on-screen keys or a track.

## Implementation notes

Two things that cost real debugging time and are easy to regress:

- **The audio unit must override `init(componentDescription:options:)`.** AudioToolbox instantiates the class through that Objective-C initializer. A Swift subclass that declares its own designated initializer does not inherit it, and the inherited entry point becomes Swift's "unimplemented initializer" trap (`EXC_BREAKPOINT` inside `SoundFontAudioUnit.init`). `SoundFontAudioUnit` keeps a convenience override that forwards to the full initializer.
- **In-process hosting needs its own component subtype.** When the app registers `SoundFontAudioUnit` under the extension's own component description and instantiates it, iOS prefers the installed extension and returns an out-of-process proxy, so the cast to `SoundFontAudioUnit` fails. The app registers under `inProcessComponentDescription` (subtype `SFPi`) instead.

## Project layout

```
project.yml                  XcodeGen spec: targets, signing-free defaults, scheme
Makefile                     project / build-sim / test / clean
Config/Shared.xcconfig       Team ID, bundle IDs, AU type/subtype/manufacturer, voice count, versions
App/
  SoundFontPlayerApp.swift   SwiftUI entry point
  AudioHost.swift            Registers and instantiates the AU in an AVAudioEngine
  Info.plist                 Files-app sharing, .sf2 UTI, background audio
  Assets.xcassets/           App icon (AppIcon.appiconset)
  SoundFontPlayer.entitlements   App Groups key (commented out)
AU/
  AudioUnitViewController.swift  AUAudioUnitFactory + hosts PlayerView
  Info.plist                 NSExtension / AudioComponents description
  SoundFontPlayerAU.entitlements App Groups key (commented out)
Packages/SoundFontKit/
  Package.swift              Depends on SF2Lib 8.14.5, C++ interop
  Sources/SoundFontKit/
    SoundFontAudioUnit.swift AUAudioUnit subclass: render block, MIDI, fullState
    SoundFontLibrary.swift   Font storage, scan, import, delete
    SoundFontFile.swift      SF2 metadata and PresetInfo
    FontSelection.swift      Font + preset choice, fullState encoding
    ComponentDescription.swift  AudioUnitConfiguration read from Info.plist
    PlayerModel.swift        Observable model behind the UI
    UTType+SoundFont.swift   .sf2 content type
    Views/PlayerView.swift   Font list, preset list, import, voice count
    Views/KeyboardView.swift Two-octave touch keyboard with octave shift
  Tests/SoundFontKitTests/
    FontSelectionTests.swift State round-trip, four-char codes, library fallback
    RenderTests.swift        Preset parsing, rendering, fullState (needs an SF2)
```

## What you need to do

Steps only the project owner can do:

- [ ] **Sign into Xcode with an Apple ID** (Xcode > Settings > Accounts) to run on a real iPad. A free account allows 7-day installs but cannot use App Groups.
- [ ] **Enroll in the Apple Developer Program** ($99/year) to enable App Groups (a font library shared between the app and the GarageBand plugin), TestFlight and App Store release.
- [ ] **After enrolling,** set `DEVELOPMENT_TEAM` in `Config/Shared.xcconfig` and uncomment the `com.apple.security.application-groups` key in both entitlements files (`App/SoundFontPlayer.entitlements`, `AU/SoundFontPlayerAU.entitlements`).
- [ ] **On the iPad,** after the first install from Xcode, trust the developer certificate in Settings > General > VPN & Device Management (free accounts).

## Roadmap

- ~~Run on device and inside GarageBand~~ (done 2026-11-04)
- ~~Reverb and chorus on the send busses~~ (done: Freeverb + chorus in `SoundFontDSP`; the Mix sliders also send CC91/CC93 so presets with zero send still get effects)
- ~~Restore engine parameters in `fullState`~~ (done)
- App Groups shared library (needs the paid developer program)
- Real app icon (placeholder in `App/Assets.xcassets`)
- Memory-mapped sample loading for big fonts
- MIDI controller input in the standalone app
- Bank/program change via MIDI from the host
- App Store release

## Credits

[Brad Howes](https://github.com/bradhowes) wrote [SF2Lib](https://github.com/bradhowes/SF2Lib), the synthesis engine, and the reference AUv3 implementation in [SoundFontsPlus](https://github.com/bradhowes/SoundFontsPlus) that this project follows.

## License

MIT. See [LICENSE](LICENSE). Copyright (c) 2026 Ben Bogart.

## Replacing the app icon

Drop a single 1024x1024 PNG with no alpha channel at
`App/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (same filename), then rebuild.
Xcode derives all other sizes. The AUv3 extension uses the containing app's icon, so
GarageBand picks it up automatically.

## Releasing to TestFlight

### Prerequisites

- A paid Apple Developer team (`DEVELOPMENT_TEAM` in `Config/Shared.xcconfig`) with your Apple ID signed into Xcode.
- An app record in App Store Connect with bundle ID `com.benbogart.soundfontplayer`. The extension (`.au`) needs no separate record.

### Steps

```sh
make archive   # Release archive -> build/SoundFontPlayer.xcarchive
make export    # App Store export -> build/export/*.ipa (nothing is uploaded)
make upload    # export + upload to App Store Connect (Release/ExportOptions-upload.plist)
```

`make upload` relies on the Apple ID signed into Xcode. If you only have an App Store Connect API key, run `make export` and then:

```sh
xcrun altool --upload-app -f build/export/*.ipa -t ios --apiKey $ASC_API_KEY_ID --apiIssuer $ASC_API_ISSUER
```

Increment `CURRENT_PROJECT_VERSION` in `Config/Shared.xcconfig` before every upload; App Store Connect rejects a build number it has already seen for the same `MARKETING_VERSION`. The app and extension both read both values from that file, so they always match.

The exported `.ipa` lands in `build/export/`.

### TestFlight

- Internal testers (up to 100 App Store Connect users) get builds immediately after processing.
- External testers require Beta App Review, plus test notes, a contact email, and a privacy policy URL.

### Export compliance

`ITSAppUsesNonExemptEncryption` is set to `false` in `App/Info.plist` (no custom cryptography), so uploads do not prompt for export compliance.

### Privacy manifests

`App/PrivacyInfo.xcprivacy` and `AU/PrivacyInfo.xcprivacy` declare no tracking, no collected data, and no required-reason APIs. If you add UserDefaults, file timestamp, boot time or disk space APIs, declare them there.
