# XCUITest integration

Use Roamer inside a native visionOS UI test to change the viewpoint, interact
with the scene, inspect state, and attach real screenshots or recordings.
Keep using XCTest for ordinary UI interaction and business assertions.

The SwiftPM product is `RoamerAutomation`; the macOS host is the matching
`roamer test-session` command. Neither belongs in the production App.

## Invariants

- Use one host and one serial `RoamerSession.withSession` scope per test.
  The host and Swift package must come from the same source revision.
- Bind an explicitly selected booted Simulator and its running App instance.
  The scope owns the device's Roamer input lock; existing or uncertain camera
  overrides are rejected. Do not operate the manual camera or CLI input in parallel.
- Normal scope exit restores its camera override. Explicit `handoff()`
  restores the native viewpoint earlier, but retains the lock until scope exit.
  The scope preserves the native gaze indicator's visibility.
- Verify actual rendered images and independent App state, not just API
  completion. Screenshots, Accessibility frames and scene coordinates differ.

## 1. Add the Swift package

Roamer v0.3.0 and earlier provide the CLI but not this Swift API.
Use a release tag that actually exports `RoamerAutomation`, or a fixed Git
revision that you can access. An unpublished local commit is not available
through GitHub or Homebrew.

In Xcode, open **File → Add Package Dependencies**, enter
`https://github.com/chiimagnus/Roamer` and select the matching tag or revision.
For local development, use **Add Local** and select the Roamer checkout instead.
Add the `RoamerAutomation` product **only to the UI test target**.

Use the host binary from the same revision: install the matching published
release or run `swift build -c release` in the selected Roamer checkout.
The resulting executable is `.build/release/roamer`. Check that its root
help lists `test-session`; `--version` alone cannot establish source identity.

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

Use a dedicated, already booted Apple Vision Pro Simulator. Build the tests
before starting the host so compilation does not consume its accept deadline.
Do not run a parallel suite against one host: it accepts only one connection.

Save the following launcher as `test-roamer.sh` in your App repository and
run `bash test-roamer.sh`. Set the executable path, project, scheme, device
UDID, App bundle ID and test selector first. It builds the test, starts the
host on a new private local socket, and runs exactly one test method.

```bash
set -euo pipefail
ROAMER_BIN="/absolute/path/to/roamer"
PROJECT="ExampleApp.xcodeproj"
SCHEME="ExampleApp"
UDID="YOUR-SIMULATOR-UDID"
APP="com.example.App"
TEST="ExampleAppUITests/RoamerUITests/testViewpoint"

mkdir -p .build/TestResults
out="$(mktemp -d "$PWD/.build/TestResults/roamer.XXXXXXXX")"
common=(-project "$PROJECT" -scheme "$SCHEME"
    -destination "platform=visionOS Simulator,id=$UDID"
    -derivedDataPath "$out/derived" -parallel-testing-enabled NO)
xcodebuild "${common[@]}" build-for-testing

socket_dir="$(mktemp -d /tmp/roamer-test.XXXXXXXX)"
host_pid=""
cleanup() {
    if [ -n "$host_pid" ] && kill -0 "$host_pid" 2>/dev/null; then
        kill -TERM "$host_pid" 2>/dev/null || true
        wait "$host_pid" || true
    fi
    rmdir "$socket_dir" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

"$ROAMER_BIN" --device "$UDID" test-session "$APP" \
    "$socket_dir/control.sock" "$out/artifacts" > "$out/host.log" 2>&1 &
host_pid=$!
for ((i=0; i<200; i++)); do
    [ -S "$socket_dir/control.sock" ] && break
    kill -0 "$host_pid" 2>/dev/null || { cat "$out/host.log"; exit 1; }
    sleep .1
done
test -S "$socket_dir/control.sock"

set +e
TEST_RUNNER_ROAMER_SESSION_SOCKET="$socket_dir/control.sock" \
    xcodebuild "${common[@]}" "-only-testing:$TEST" \
    -resultBundlePath "$out/test.xcresult" test-without-building
test_status=$?
if [ "$test_status" != 0 ]; then
    kill -TERM "$host_pid" 2>/dev/null || true
fi
wait "$host_pid"
host_status=$?
host_pid=""
printf 'Evidence: %s\nTest: %s, host: %s\n' "$out" "$test_status" "$host_status"
[ "$test_status" = 0 ] && [ "$host_status" = 0 ]
```

For a workspace, use `-workspace` instead of `-project`. The scheme must
include the UI test target, with signing and other build settings configured
for your own project. This example uses the default CoreSimulator device set.
The actual runner receives `ROAMER_SESSION_SOCKET` through the
`TEST_RUNNER_` environment variable; do not pass a guessed device identity.

Open `test.xcresult` in Xcode to inspect the screenshot and assertions.
The optional host artifact directory is required by observation, scene capture
and recording; it is created by Roamer and must not already exist.
The host log and both exit statuses matter. For another test method, launch
a new host with a new socket and output directory.
See the [HappyPianist consumer acceptance record](../../Tests/AutomationProbe/README.md)
for a complete tested launcher and real multi-view examples.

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
| Missing `test-session` or import fails | Both host and test product must contain the API and come from the same revision. |
| Connection or binding fails | Host must be listening; socket path, Runner environment, device set, UDID, boot and App PID must match. Use a fresh host after failure. |
| Existing override or input lock | Identify the controller; do not take over another operation. Restore the camera only if you own the override. |
| AX unavailable | Check actual automation accessibility readiness; inspect the capture's status/error. See [Accessibility](accessibility.md#wait-and-press). |
| Scene or recording fails | Preserve partial outputs, check debugger or encoder status and the host log. Do not replay uncertain input. |

A host accepts one peer within 240 seconds, then gives its bind request
30 seconds and each next request 120 seconds. Long operations have their own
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
