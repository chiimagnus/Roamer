# Programmable test automation

`RoamerAutomation` is a SwiftPM library for a visionOS Simulator test target.
It communicates with the matching macOS `roamer test-session` process.
The camera and screenshot operations use the existing RoamerCore backend.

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

## Failure and recovery

The host waits up to 240 seconds for one peer, 30 seconds for its binding
request, and 120 seconds for each next request. The client bounds each
exchange to 60 seconds. Control frames are bounded JSON and screenshot
payloads are separately framed binary PNG data (up to 64 MiB).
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
The current public surface is camera pose, screenshot, and handoff;
recording, AX, scene inspection, and gestures are not yet exposed by the
library. Use the existing CLI for capabilities outside the test scope.
