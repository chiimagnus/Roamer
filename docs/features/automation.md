# XCUITest integration

Use Roamer inside a native visionOS UI test to change the viewpoint, interact
with the scene, inspect state, and attach real screenshots or recordings.
Keep using XCTest for ordinary UI interaction and business assertions.

You need two matching products: the `RoamerAutomation` Swift package in the
visionOS UI test runner, and the macOS CLI on the host. The package does not
install the CLI. Run your existing test scheme with `roamer test`; it starts
and stops the host automatically. No new Swift package, production App
dependency, or separate launcher script is needed.

## Invariants

- Use serial `RoamerSession.withSession` scopes. One managed host serves
  the Xcode test run; each scope binds and releases its own App instance.
  Concurrent managed test runs on the same Simulator are rejected.
  The host and Swift package must come from the same release or source revision.
- Bind an explicitly selected booted Simulator and its running App instance.
  The scope owns the device's Roamer input lock; existing or uncertain camera
  overrides are rejected. Do not operate the manual camera or CLI input in parallel.
- Normal scope exit restores its camera override. Explicit `handoff()`
  restores the native viewpoint earlier, but retains the lock until scope exit.
  The scope preserves the native gaze indicator's visibility.
- Verify actual rendered images and independent App state, not just API
  completion. Screenshots, Accessibility frames and scene coordinates differ.

## 1. Prepare the existing Xcode project

Install the macOS CLI (see [requirements](../../README.md#requirements)):

```bash
brew install chiimagnus/tap/roamer
roamer --version
roamer test --help
```

The Swift API first shipped in v0.4.0. Use an exact package version matching
the CLI. In your existing visionOS project:

1. If needed, create a visionOS **UI Testing Bundle** target via
   **File → New → Target**, and select your App as the application under test.
2. Choose **File → Add Package Dependencies**, enter
   `https://github.com/chiimagnus/Roamer`, and select **Exact Version** with
   the installed CLI's version number (for example, `0.4.0`).
3. Add the `RoamerAutomation` library product **only to the UI Testing target**.
   If the package is already resolved, add that product in the test target's
   dependencies. Do not link it to the App target.
4. Check **Edit Scheme → Test**: the UI Testing target must be included.
   For A/V recording tests, use system screenshots rather than Xcode's
   automatic screen recording.

For a source checkout, add the package using **Add Local** (or resolve a
fixed Git revision) and build the host from that exact source with
`swift build -c release`. Run its `.build/release/roamer` executable instead
of an unrelated Homebrew installation; a version string alone is not enough
to match development revisions.

Review the [AGPL-3.0 license considerations](../../NOTICE.md#test-automation-consumers)
before adoption.

## 2. Write a first test

Create this test in your existing visionOS UI test target. Replace the bundle
ID with your App's actual identifier, and calibrate the pose to its scene.

```swift
import XCTest
import RoamerAutomation

final class RoamerUITests: XCTestCase {
    @MainActor
    func testViewpoint() throws {
        let bundleID = "com.example.App"
        let app = XCUIApplication(bundleIdentifier: bundleID)
        app.launch()

        try RoamerSession.withSession(appBundleID: bundleID) { session in
            try session.setHeadPose(.init(
                x: 0, y: 0.2, z: 0.5,
                yawDegrees: -15, pitchDegrees: -10
            ))

            let attachment = XCTAttachment(
                data: try session.captureScreenshot(),
                uniformTypeIdentifier: "public.png"
            )
            attachment.name = "Scene viewpoint"
            attachment.lifetime = .keepAlways
            add(attachment)
        } // Normal scope exit restores the camera.

        XCTAssertTrue(app.exists)
        // Continue native XCTest actions and assert your App's expected state.
    }
}
```

Use the App's bundle identifier, not the test Runner's. Position is absolute
observer position in meters; yaw, pitch and roll are degrees. A screenshot
contains the entire Simulator display. A successful pose call does not
guarantee that a new frame has rendered; inspect the attachment and use
independent App assertions. Keep the session inside one serial test scope.

## 3. Run the test

Boot a dedicated Apple Vision Pro Simulator in the default CoreSimulator
device set. In your App repository, list devices, copy its actual UDID,
and replace the project, scheme, bundle ID and test target names:

```bash
roamer devices
UDID="YOUR-SIMULATOR-UDID"
roamer --device "$UDID" test com.example.App -- \
    -project ExampleApp.xcodeproj -scheme ExampleApp \
    -only-testing:ExampleAppUITests/RoamerUITests/testViewpoint
```

Use `-workspace` instead of `-project` for a workspace.
Omit `-only-testing:` to run the scheme's tests; Roamer serves successive
serial scopes. See `roamer test --help` for all accepted Xcode options.
Roamer supplies the destination, test action, result bundle and serial
execution, and manages the private socket, environment and cleanup.
Do not provide these arguments yourself.

The CLI is the normal test entry point; pressing Command-U in Xcode
does not start a Roamer host. No manual host launch or environment
configuration is needed when using `roamer test`.

## 4. Read the results

Open `test.xcresult` in Xcode from the result directory printed by Roamer.
The screenshot attachment is under the test method. The same directory
contains `artifacts/<UUID>/` for structured captures and recordings.
The default output root is a new UUID under `.build/roamer-tests/`.
To choose a different root, pass `--output <new-directory>` before `--`;
its parent must exist. Preserve terminal diagnostics along with the report.

Success requires Xcode success, host recovery and at least one completed
Roamer scope. The test must still assert actual App behavior.

For advanced custom launchers, `roamer test-session --help` documents the
single-session host, custom device sets and required Runner environment.
Ordinary projects do not need this entry point.

## Spatial input and scene inspection

Within the same scope:

```swift
try session.waitForAccessibility(timeoutSeconds: 15)
let capture = try session.observe()
let observation = try capture.decodeManifest(RoamerObservation.self)
XCTAssertEqual(observation.accessibility.status, .available)
```

Use a current native AX node with `press(nodeID:)` when appropriate.
Use `perform(_:)` with `RoamerInput` for gaze, click, double click,
long press, drag, magnify, rotate, keyboard chords and text. For example,
after verifying these points in the latest original PNG:

```swift
try session.perform(.drag(
    from: .init(x: 900, y: 700),
    to: .init(x: 1200, y: 700),
    durationMilliseconds: 700
))
```

Read native geometry with:

```swift
let capture = try session.captureScene()
let scene = try capture.decodeManifest(RoamerScene.self)
XCTAssertTrue(scene.debuggerDetached)
```

Observation and scene captures return the canonical manifest and original
PNG, with additional files under the returned `directoryName` in the
artifact root. Attach `manifestData` and `screenshotPNG` as needed.
Scene capture temporarily attaches an owned debugger; do not use it while
another debugger or recording is active.

See [spatial input](spatial-input.md), [keyboard input](keyboard-input.md),
[Accessibility](accessibility.md) and [scene capture](scene-capture.md)
for units, input limitations, non-atomic capture semantics and recovery.
The [Swift source](../../Sources/RoamerAutomation/) defines the public types
and method signatures.

## Record audio and video

Configure the test scheme as described in [project setup](#1-prepare-the-existing-xcode-project).
On the tested Mac and Simulator, concurrent XCUITest video recording was
associated with encoder failure.

```swift
try session.startRecording(durationSeconds: 8, options: .init(
    maximumWidth: 1920, maximumHeight: 1080,
    framesPerSecond: 30, averageBitRate: 6_000_000, codec: .h264
))
// Actual capture is ready. Continue native test actions here.
let recording = try session.waitForRecording(timeoutSeconds: 45)
let attachment = XCTAttachment(
    data: recording.manifestData,
    uniformTypeIdentifier: "public.json"
)
attachment.name = recording.movieRelativePath
attachment.lifetime = .keepAlways
add(attachment)
```

To finish normally before the requested duration, use
`finishRecording(timeoutSeconds:)`. Collect each recording before starting
another or exiting the scope. The original MOV and canonical manifests stay
under the host's artifact root; `movieRelativePath` links the test report
to the movie. Readiness is not an exact App playback timestamp; align takes
against actual audio when comparing the same musical or timed interval.
See [audio and recording](audio-feedback.md) for media settings and outputs.

## Failure and recovery

| Symptom | What to check |
| --- | --- |
| Missing `test` or import fails | Install matching CLI and Swift Package releases that contain the API. |
| Connection or binding fails | Run via `roamer test`; confirm the target App bundle, device and test scheme. For custom runners, verify the socket and Runner environment. |
| Swift module missing for x86_64 | Build for the active Apple Silicon Simulator architecture; use the Xcode build setting `ONLY_ACTIVE_ARCH=YES` after `--` if needed. |
| Existing override or input lock | Identify the controller; do not take over another operation. Restore the camera only if you own the override. |
| AX unavailable | Check actual automation accessibility readiness; inspect the capture's status/error. See [Accessibility](accessibility.md#wait-and-press). |
| Scene or recording fails | Preserve partial outputs and terminal diagnostics, check debugger or encoder status. Do not replay uncertain input. |

The managed host follows Xcode's lifetime and accepts successive serial
connections. The standalone `test-session` host accepts one peer within
240 seconds. Both give the bind request 30 seconds and each next request
120 seconds. Long operations have their own
bounded deadlines; use the recording wait methods rather than leaving the
host idle. Ordinary client exchanges have a 60-second deadline.
The version-checked internal protocol frames controls and binary evidence
separately; evidence payloads are limited to 64 MiB each.

Normal scope exit or a thrown Swift error attempts cleanup immediately.
On disconnection or cooperative SIGINT/SIGTERM the host owns recovery.
A failed exchange closes the connection, and a changed App PID or boot
fails rather than rebinding. An uncollected recording is a scope failure.
If XCTest aborts a method without ordinary Swift scope exit, cleanup may
be delayed until host timeout or Runner exit. Inspect the actual command
result before starting another run. SIGKILL and process crashes cannot
run cooperative cleanup.
If a camera override remains, verify device and ownership before explicit
`roamer handoff`. See [trust boundaries](../../SECURITY.md#trust-and-permission-boundaries).

## Verification

See the [consumer acceptance record](../../Tests/AutomationProbe/README.md)
for tested revisions, actual screenshots, audio/video alignment, native UI
and geometry assertions, and unverified conditions.
[Testing](../testing.md) owns acceptance requirements.
Device management and other capabilities without a test consumer remain in
the CLI.
