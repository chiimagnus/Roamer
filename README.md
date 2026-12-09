# Roamer

Automate Apple Vision Pro Simulator from the command line or directly from XCUITest,
without driving the macOS desktop.

[简体中文](README.zh-CN.md)

- **Develop and debug interactively:** control the camera, send spatial and keyboard
  input, inspect Accessibility and RealityKit scenes, and record Simulator audio and video.
- **Automate repeatable tests:** use the test-only Swift API in
  [XCUITest](docs/features/automation.md), alongside native UI interactions and assertions.
- **Work with an AI agent:** install the [Roamer Skill](skills/roamer/SKILL.md)
  in the agent's skills directory. It discovers capabilities from the selected
  executable and package rather than maintaining another command manual.

## Requirements

- Apple Silicon Mac, macOS 26.6+
- Xcode 27+ with a visionOS 27+ Apple Vision Pro Simulator runtime
- A booted Apple Vision Pro Simulator for device operations

Roamer uses private Xcode and Simulator interfaces. It does not control a
physical Vision Pro, including over Mac Virtual Display or AirPlay.
It does not move the Mac pointer, send host keystrokes, open Device Hub,
or steal foreground focus. Unsupported interfaces fail explicitly.

## Install

```bash
brew install chiimagnus/tap/roamer
roamer --version
roamer --help
```

Homebrew installs the precompiled Apple Silicon CLI and its license.
Command help is built into the executable and works offline, without a
booted Simulator. Read `roamer <command> --help` for the installed version's
syntax; use the matching Git tag for the full guides. Xcode and its Simulator
runtime are required for device operations. See [distribution](docs/release.md).

To build a source checkout instead:

```bash
swift build -c release
.build/release/roamer --help
```

## Quick start

Boot an Apple Vision Pro Simulator and install your App using Xcode or
`simctl install`. List devices, copy the intended device's UDID and use
that device throughout the session.

```bash
roamer devices
UDID="YOUR-SIMULATOR-UDID"
APP="com.example.App"
out="$(mktemp -d /tmp/roamer-evidence.XXXXXXXX)"

roamer --device "$UDID" status
roamer --device "$UDID" launch "$APP"
roamer --device "$UDID" screenshot "$out/screenshot.png"
```

Open the original PNG and select the actual pixel coordinates of the target.
For example, if the target is at (900, 700):

```bash
roamer --device "$UDID" click 900 700
```

Take a fresh screenshot or inspect the App to verify what changed.
Capture native Accessibility, scene geometry or a ten-second A/V recording
with the commands below. AX requires the Simulator's accessibility service
to be active; scene capture briefly pauses the target App.

```bash
roamer --device "$UDID" observe "$APP" "$out/observation"
roamer --device "$UDID" scene "$APP" "$out/scene"
roamer --device "$UDID" record 10 "$out/recording"
```

When using a custom CoreSimulator device set, add
`--device-set <path>` before the command. See [device selection](docs/features/simulator-control.md).

Spatial input uses original screenshot pixels, not AX frames, scene coordinates
or scaled image previews. Re-capture after the scene or viewpoint changes.
When overriding the camera with `pose`, restore it on the same device with
`handoff` before returning control to the user, including after recoverable failures.

## XCUITest

Use your existing Xcode project; no new package or App project is needed.
Add this repository as a Swift Package dependency at the same version as
the installed CLI, link `RoamerAutomation` to a visionOS UI Testing target,
and write your tests using `import RoamerAutomation`.
From the App repository, use the device UDID and App bundle ID from the
quick start, then replace the project and scheme names:

```bash
roamer test --help
roamer --device "$UDID" test "$APP" -- -project ExampleApp.xcodeproj -scheme ExampleApp
```

Roamer runs the scheme, manages the host, and saves test reports and artifacts.
The production App needs no Roamer dependency. Follow the
[step-by-step XCUITest guide](docs/features/automation.md) for project setup,
a complete first test, supported Swift APIs and recovery.

## Demos

### HappyPianist · 3D input + A/V capture

Head pose and spatial clicks drive a 3D piano. The clip itself is captured with `roamer record`.

https://github.com/user-attachments/assets/3fc5e790-6710-4c18-be45-f709901007c5

### Museum · 6DoF navigation + drag/throw

Walk and turn through visionOS's built-in Museum, then grab and throw a RealityKit demo ball
with `roamer drag`.

https://github.com/user-attachments/assets/90f9315e-2f72-4616-9bbd-629760b671a0

## Guides

- [Device selection, App lifecycle and screenshots](docs/features/simulator-control.md)
- [Spatial input and camera handoff](docs/features/spatial-input.md)
- [Keyboard input and supported characters](docs/features/keyboard-input.md)
- [Accessibility inspection and Press](docs/features/accessibility.md)
- [Debug overlays](docs/features/debug-overlay.md) and [scene capture](docs/features/scene-capture.md)
- [Audio and recording](docs/features/audio-feedback.md)
- [XCUITest integration](docs/features/automation.md)

For exact CLI syntax, discover the command in `roamer --help` and read
its advertised help. Help and version do not require a booted Simulator.

## Development

Start with [AGENTS.md](AGENTS.md) and the [documentation index](docs/README.md).
[Development](docs/development.md) covers local builds; [Testing](docs/testing.md)
defines acceptance.

## License

AGPL-3.0. See [LICENSE](LICENSE) and [Notice](NOTICE.md).
