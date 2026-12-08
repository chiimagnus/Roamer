# Roamer Simulator Fixture

The independent visionOS test App verifies actual Simulator input,
Accessibility, spatial entities, debug overlays, and recovery.
[Testing and acceptance](../../docs/testing.md) owns acceptance requirements,
session protection, and defect verification. This page describes the Fixture
and its independent oracles. Builds stay in ignored `.build/` directories,
outside the production CLI target.

## Build and prepare

Boot the intended Apple Vision Pro Simulator, set `UDID` to its exact ID,
then run from the repository root (default device set):

```bash
bash Tests/SimulatorFixture/build.sh
xcrun simctl install "$UDID" .build/simulator-fixture/RoamerTestApp.app
.build/release/roamer --device "$UDID" launch com.chiimagnus.RoamerTestApp
.build/release/roamer --device "$UDID" wait com.chiimagnus.RoamerTestApp
```

For a custom set, add `--set "$DEVICE_SET"` immediately after `simctl`
and `--device-set "$DEVICE_SET"` before the Roamer command in every example.

When a reproducible spatial baseline is needed, explicitly set:

```bash
.build/release/roamer --device "$UDID" pose 0 0 0 0 0 0
```

All coordinate-based input must use original PNG pixels from the latest
`roamer screenshot`, not scaled viewer coordinates or positions from
an earlier window layout or pose.

## Test surfaces

- **Interaction:** Click, long-press, double-click, drag, magnify, rotate,
  and text editing. Actual callbacks update the state file.
- **Key events:** SwiftUI keys, modifiers, and down/up events.
- **Raw key codes:** USB HID usages and modifierFlags received by a UIKit
  first responder.
- **Spatial scene:** Progressive immersive space, Crown immersion,
  parent-child transforms, targeted gestures, zero-thickness planes,
  entities without Accessibility descriptions, and new sessions after reopening.
- **Audio:** Play a fixed continuous 997 Hz tone on demand.
  `Documents/audio.json` records only the Fixture's actual playing state,
  frequency, and play count. Independently verify production audio using
  `Tools/verify-audio.py`.

Each page creates a new `session`. Wait for a new session or the expected
business state rather than using launch success or old JSON as readiness.

Before keyboard tests, inspect a current screenshot and confirm the test
window is in front. Readable AX or UIKit `firstResponder=true` does not
establish that a window receives Simulator keyboard input. Closing an
immersive space may return focus to another App. If needed, activate the
Fixture with `roamer --device "$UDID" launch com.chiimagnus.RoamerTestApp`, send a new
keystroke, and wait for its down/up oracle. Do not automatically replay
failed input.

## Independent state oracles

```bash
data_dir="$(xcrun simctl get_app_container "$UDID" com.chiimagnus.RoamerTestApp data)"
cat "$data_dir/Documents/interaction.json"
cat "$data_dir/Documents/keys.json"
cat "$data_dir/Documents/raw-keys.json"
cat "$data_dir/Documents/spatial.json"
cat "$data_dir/Documents/audio.json"
```

These files establish only the actual state received or held by the test App.
They are not production Roamer observation channels. Compare production
`observe` and `scene` against them independently; do not generate production
results from the oracle.

## Audio ground truth

On the **Audio** page, invoke `Start tone` and `Stop tone` through native
Accessibility Press. Confirm start/stop using `playing` and `playCount`
within the same session in `Documents/audio.json`, not button labels or
command success.

Independently verify the captured PCM16 WAV:

```bash
python3 Tests/SimulatorFixture/Tools/verify-audio.py <audio.wav> 997 --duration-sec <seconds>
```

When testing isolation with a simultaneous host interference tone, add
`--reject-hz <frequency>`. The verifier uses only the Python standard
library to check WAV format, frames/duration, RMS/peak, 997 Hz, and the
optional rejection frequency.

## Accessibility and debug overlays

```bash
.build/release/roamer --device "$UDID" observe com.chiimagnus.RoamerTestApp <new-directory>
.build/release/roamer --device "$UDID" observe com.chiimagnus.RoamerTestApp <new-directory> --debug
```

Ordinary observation requires Accessibility status `available`, consistent
with App state. Native read errors during cold start remain `failed` and
are not successful acceptance.

With the spatial page open, the actual `screenshot.png` from `--debug`
must show the Simulator's RGB XYZ axes and green bounds.
An ordinary observation immediately afterward should show the original
overlay state. Preserve options enabled before the call and restore
owned changes even on screenshot failure. Synchronization uses native
render/display completion signals, not fixed sleeps or pixel changes.

## Spatial entities and images

```bash
.build/release/roamer --device "$UDID" scene com.chiimagnus.RoamerTestApp <new-directory>
```

After opening the Spatial scene, production `scene.json` must agree with
the five oracle entities in the same session of `spatial.json`:
IDs, local transforms, composed parent transforms, and model-local
bounds. After click/drag, only the blue target should change as expected.
Capture again after closing, reopening, or restarting the App.

Independent verification:

```bash
python3 Tests/SimulatorFixture/Tools/verify-scene.py <scene-directory> <spatial-oracle.json>
python3 Tests/SimulatorFixture/Tools/verify-spatial.py <evidence-directory>
```

Manually check the four geometry views for orientation, zero-thickness
plane projection, entity origin axes, and readability. These images are
geometry debugging views, not transformed screenshots or reconstructed
camera views.

## Sequential feedback verification

Open the Fixture's Spatial scene and its immersive space, then run:

```bash
bash Tests/SimulatorFixture/Tools/verify-feedback.sh .build/simulator-feedback/new-feedback "$UDID"
```

For a custom set, pass its directory as the third argument.
The script:

1. Saves production `observe`, `observe --debug`, `scene`, and independent oracles.
2. Requests Simulator pixel coordinates for click, drag, Close space, and
   Open space, based on the latest screenshot.
3. Sends each action once and waits for the actual App count, ended, or open state.
4. Checks the same PID/session, close/reopen behavior, entity geometry,
   index, and image inventory.

Failure to reach the expected App state within ten seconds fails the run
and preserves evidence. The script does not guess coordinates or replay
actions automatically. Use a new evidence directory. Input EOF stops the run.

## Crown

Verify Crown only in a progressive immersive space with adjustable immersion.
The native XROS Simulator UI's increase/decrease calls
`changeImmersionLevel(±0.05, isAbsolute: false)`.
`roamer crown ±1` must produce the same result as the native call from
the same starting state. `getImmersionLevelWithReply:error:` returns a
platform-specific nonlinear mapping; do not assert that its value changes
by exactly ±0.05. Restore the starting value through the native absolute
call and query it again to confirm. Do not use command `ok` as evidence
of immersion change in `.mixed` or `.full` spaces.

## Independent recording verification

On the explicitly selected booted AVP Simulator, this test can verify delayed
audio from original sources, source exit, isolation from newly started
sources and host interference, unchanged routes, and the precise MOV/PCM
time window without switching the current App.

Requires Xcode, Python 3, and ffmpeg/ffprobe. Use a new evidence directory:

```bash
python3 Tests/SimulatorFixture/Tools/verify-recording.py .build/release/roamer \
    .build/acceptance/record-native --device <booted-avp-udid> --duration 90 --native
```

Use `--device-set "$DEVICE_SET"` for a custom set.
Omit `--native` for the 720p24 acceptance configuration. Duration must be
at least 18 seconds. The script builds and stops its own audio sources
and preserves the recording, manifests, and verification results.
Native quality acceptance also checks frame rate, drops, color, and
system recording of the same scene. File existence or matching
dimensions do not establish equivalent quality.

## Manual verification boundaries

A passing script cannot replace checks of:

- Real XYZ axes and bounds in `--debug` screenshots.
- Expected appearance of the overview and three orthographic views.
- Unchanged macOS focus and pointer.
- Actual visual changes from pose-only operations without altered entity geometry.
- Cross-App behavior in a second, unmodified App.
- Real vertical and horizontal scrolling in Settings or HappyPianist.

Do not send simultaneous HID test sequences or connect a second debugger
to the same device.
Restore only Simulator lifecycle state, overlays, and input mode changed
by the current task after completion.
