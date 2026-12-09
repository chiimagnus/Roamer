# Programmable test automation

`RoamerAutomation` is a SwiftPM library for a visionOS Simulator test target.
It communicates with the matching macOS `roamer test-session` process.
Camera, screenshot, spatial and keyboard input, Accessibility, scene capture,
and audiovisual recording share the existing RoamerCore backend.

## Invariants

- Link the product only to the test target, never to the App under test.
  Use the host executable and library from the same source revision.
  Pin the package to a published release tag or an immutable accessible Git
  commit; do not mix an older installed CLI with a development library.
- A finite host serves one connection, bound to the explicit Simulator UDID,
  canonical data directory, boot identity, App bundle identifier and running PID.
  No device or App fallback, HTTP server, or production App endpoint.
- A scope exclusively owns the existing per-device Roamer input lock until
  it finishes. An existing or uncertain pose override is rejected rather
  than taken over. Do not concurrently operate the Simulator's manual camera.
- Camera operations preserve native gaze indicator visibility.
  Handoff restores the current native camera and releases only the scope's
  override. Normal scope exit performs handoff if necessary.
- An acknowledged pose is not proof of the rendered camera position.
  Inspect actual images and assert independent App state.

## Integrate with XCUITest

Add the Roamer package to the Xcode project and link its
`RoamerAutomation` product to the UI test target only.
Use a dedicated booted Simulator. Start one host using the explicit device
and bundle ID; provide a new short socket path in an owner-only directory.
Pass `TEST_RUNNER_ROAMER_SESSION_SOCKET` to xcodebuild so the test runner
receives `ROAMER_SESSION_SOCKET`. The runner obtains its actual device identity
from the Simulator environment.

For the complete launch, readiness, timeout and exit-status orchestration,
see the actual HappyPianist integration described in the
[consumer acceptance record](../../Tests/AutomationProbe/README.md).
The consumer owns its launcher and test code. Discover the exact host
arguments from `roamer test-session --help`.

Inside a test, after launching the App:

```swift
import RoamerAutomation
import XCTest

// Use a pose calibrated to the actual App scene.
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
// Continue normal XCTest interaction and business assertions.
```

Positions are in meters and rotations in degrees. The screenshot is the
entire Simulator display, not a crop of the target App.
The serial, synchronous session is valid only inside its scope; do not use
it concurrently or retain it after the scope ends. Explicit handoff restores
the camera but does not release the lock until scope exit.

## Structured evidence and input

Pass a new host-side artifact root as the optional third positional argument to
`roamer test-session <bundle-id> <socket-path> [artifact-directory]`.
It is required for observation, scene capture and recording.

```swift
try session.waitForAccessibility(timeoutSeconds: 15)
let capture = try session.observe()
let observation = try capture.decodeManifest(RoamerObservation.self)
// Check accessibility.status and select an actual current node before press.
let scene = try session.captureScene()
let geometry = try scene.decodeManifest(RoamerScene.self)
// Attach capture.manifestData and capture.screenshotPNG to the test report.
```

Use `perform(_:)` with `RoamerInput` for spatial input and keyboard chords/text.
`RoamerPixel` is measured in original screenshot pixels; never use an AX frame
or a scene coordinate as a pixel. Durations are milliseconds, angles degrees.
`press(nodeID:)` requires a current native AX node of the bound App PID.
Verify each action through independent App state or XCTest assertions.
Observe and scene return the existing canonical manifest bytes and PNG,
not a second schema or a simulated scene; additional native geometry files
remain under the receipt's host-side directory. A scene capture may pause
the App temporarily, owns its debugger until verified detach, and cannot
overlap a recording. AX failure status and non-atomic capture semantics
remain explicit. See [Accessibility](accessibility.md) and
[Scene capture](scene-capture.md).

## Recording from a test

Use the same artifact root for the original recording evidence.
Use the same host and library revision. Do not enable XCUITest's automatic
screen recording in the Roamer-specific scheme: on the tested Mac and Simulator,
concurrent recording was associated with native encoder failure. Select
screenshots instead; keep explicit XCTest attachments.

```swift
try session.startRecording(durationSeconds: 8, options: .init(
    maximumWidth: 1920, maximumHeight: 1080,
    framesPerSecond: 30, averageBitRate: 6_000_000, codec: .h264
))
// Actual audio and framebuffer capture are ready. Interleave test actions here.
let recording = try session.waitForRecording(timeoutSeconds: 45)
let attachment = XCTAttachment(data: recording.manifestData,
                               uniformTypeIdentifier: "public.json")
attachment.name = recording.movieRelativePath
attachment.lifetime = .keepAlways
add(attachment)
```

`finishRecording(timeoutSeconds:)` requests early completion. Collect the one
active recording before starting another or leaving the scope. The host assigns
a unique directory under the specified root and returns its relative movie path,
actual duration, and the canonical `recording.json` bytes; media stays on the host.
A successful start is a readiness boundary, not a frame-exact App playback clock.
Correlate the captured PCM with a known source for comparisons across takes.
Use a bounded wait long enough for the intended take and finalization.
Uncollected recording, disconnection, timeout, and cooperative signals cancel the
owned recorder, preserve failure receipts, and restore the camera scope.

## Failure and recovery

The host waits up to 240 seconds for one peer, 30 seconds for its binding
request, and 120 seconds for each next request. The client bounds ordinary
exchanges to 60 seconds; recording exchanges allow additional bounded time for
readiness, collection, and cleanup. Control frames are bounded JSON and screenshot
and structured evidence payloads are separately framed binary data (up to
64 MiB each). Input, AX readiness and scene capture have their own bounded
operation budgets. Peer disappearance cancels active input and owned scene
capture; cleanup completes before the host reports failure where possible.
The protocol is internal and version-checked.

Normal completion, a throwing test body, disconnected peer, and cooperative
SIGINT/SIGTERM trigger owned camera recovery. The client checks Swift task
cancellation; a failed exchange closes the connection instead of retrying
uncertain input. Host failure and cleanup failure are reported separately
when possible. A replacement App PID fails the scope; a replaced boot must
never receive recovery input from the old scope.

Check both xcodebuild and host exit statuses. A transport failure can leave
the client without recovery acknowledgement even when the host restores
the camera. SIGKILL and process crashes cannot run cooperative cleanup;
if an override remains, verify the device and ownership before explicit
`roamer handoff`.

## Verification

See [Testing](../testing.md) and the
[consumer acceptance record](../../Tests/AutomationProbe/README.md).
The public surface includes camera pose, screenshot, handoff, recording,
Accessibility observation/readiness/press, scene capture and typed gestures
and keyboard input. Device management and capabilities without a current
test consumer remain in the CLI.

## Version and license

For a source-control dependency, select a release tag that actually contains
`RoamerAutomation` or an immutable accessible Git revision, and build the
host from that exact source. The consumer launcher supports verification
against a fixed local Git revision before publication. Do not link an
installed host from a different source revision.

Roamer remains AGPL-3.0 licensed ([LICENSE](../../LICENSE)). Linking the
library into a test target does not change its license. External consumers
must consider the applicable AGPL obligations when modifying, conveying,
or offering covered software over a network; test-only use does not itself
create a licensing exception. No additional linking exception is granted.
