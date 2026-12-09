# XCUITest integration

Use Roamer inside a native visionOS UI test to change the viewpoint, interact
with the scene, inspect state, and attach real screenshots or recordings.
Keep using XCTest for ordinary UI interaction and business assertions.

The SwiftPM product is `RoamerAutomation`. Run the tests with the matching
macOS `roamer test` command, which manages the host automatically. Neither
belongs in the production App.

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

## 1. Add the Swift package

The first release containing this Swift API is v0.4.0. Use the same
version of the source package and CLI. For development, use a fixed accessible
Git revision or a local checkout and build its matching executable.

In Xcode, open **File → Add Package Dependencies**, enter
`https://github.com/chiimagnus/Roamer` and select version `0.4.0` or a matching
later release.
For local development, use **Add Local** and select the Roamer checkout instead.
Add the `RoamerAutomation` product **only to the UI test target**.

Use the host binary from the same revision: install the matching published
release or run `swift build -c release` in the selected Roamer checkout.
The resulting executable is `.build/release/roamer`. Check `roamer --version`
and `roamer test --help`; a local build must also match the package revision.

See [requirements and installation](../../README.md#requirements) and
[license considerations](../../NOTICE.md#test-automation-consumers).

## 2. Write a first test

Create this test in your existing visionOS UI test target. Replace the bundle
ID with your App's actual identifier, and calibrate the pose to its scene.

```swift
import XCTest
import RoamerAutomation

final class RoamerUITests: XCTestCase {
    @MainActor
    func testViewpoint() throws {
        let app = XCUIApplication()
        app.launch()

        try RoamerSession.withSession(appBundleID: "com.example.App") { session in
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

            try session.handoff()
        }

        XCTAssertTrue(app.exists)
        // Continue native XCTest actions and assert your App's expected state.
    }
}
```

Position is absolute observer position in meters; yaw, pitch and roll are
degrees. A screenshot contains the whole Simulator display. Check the
attachment to confirm that the intended view actually rendered.

## 3. Run the test

Use an explicitly selected booted Apple Vision Pro Simulator in the default
CoreSimulator device set. From the App repository:

```bash
roamer --device "$UDID" test com.example.App -- \
    -project ExampleApp.xcodeproj -scheme ExampleApp
```

The scheme must include the UI test target. Use `-workspace` for a workspace,
or `-only-testing:Target/Class/method` to select individual tests. See
`roamer test --help` for supported Xcode options.

Roamer owns the destination, test build and execution, private socket,
environment, serial sessions and cleanup. No launcher script or Xcode
environment variable setup is needed. The command fails if Xcode fails,
host recovery fails, or no Roamer session completes.

Open the printed result directory's `test.xcresult` in Xcode; host-side
captures and recordings are in `artifacts/`. The default result directory
is a new UUID under `.build/roamer-tests/`; `--output` selects a new directory.

For a custom test runner or a scheme launched directly from Xcode, a host
must still be supplied: the visionOS test process cannot launch a macOS
executable itself. Advanced integration can start `roamer test-session` in
a private socket directory and pass `TEST_RUNNER_ROAMER_SESSION_SOCKET`
through xcodebuild (or configure `ROAMER_SESSION_SOCKET` in the test runner).
Use the manual host's help for its single-session contract.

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

In the Roamer-specific test scheme, select screenshots instead of automatic
XCUITest video recording. On the tested Mac and Simulator, concurrent native
recording was associated with encoder failure.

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
| Connection or binding fails | Run via `roamer test`; confirm target bundle, selected device and test scheme. For custom runners, verify the socket and Runner environment. |
| Existing override or input lock | Identify the controller; do not take over another operation. Restore the camera only if you own the override. |
| AX unavailable | Check actual automation accessibility readiness; inspect the capture's status/error. See [Accessibility](accessibility.md#wait-and-press). |
| Scene or recording fails | Preserve partial outputs, check debugger or encoder status and the host log. Do not replay uncertain input. |

The managed host follows Xcode's lifetime and accepts successive serial
connections. The standalone `test-session` host accepts one peer within
240 seconds. Both give the bind request 30 seconds and each next request
120 seconds. Long operations have their own
bounded deadlines; use the recording wait methods rather than leaving the
host idle. Ordinary client exchanges have a 60-second deadline.
The version-checked internal protocol frames controls and binary evidence
separately; evidence payloads are limited to 64 MiB each.

Normal scope exit, a throwing test body, disconnection, and cooperative
SIGINT/SIGTERM recover owned resources. An uncollected recording is a scope
failure; cancellation keeps failure receipts. A failed exchange closes
the connection, and a changed App PID or boot fails the session rather than
rebinding. SIGKILL and process crashes cannot run cooperative cleanup.
If a camera override remains, verify device and ownership before explicit
`roamer handoff`. See [trust boundaries](../../SECURITY.md#trust-and-permission-boundaries).

## Verification

See the [consumer acceptance record](../../Tests/AutomationProbe/README.md)
for tested revisions, actual screenshots, audio/video alignment, native UI
and geometry assertions, and unverified conditions.
[Testing](../testing.md) owns acceptance requirements.
Device management and other capabilities without a test consumer remain in
the CLI.
