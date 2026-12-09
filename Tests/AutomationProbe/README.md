# Issue #26: external XCUITest acceptance

Verify the actual SwiftPM `RoamerAutomation` product from an external visionOS
UI test target, using the matching finite macOS host and existing RoamerCore.
See [programmable automation](../../docs/features/automation.md) for the contract.

## Reproduce

Use a **dedicated, already booted visionOS 27.2 test Simulator** and a local
HappyPianist checkout containing commit
`35815560ef2db97b65f751aa6b7a0e92d601fc65`. Do not use a device with another
active controller or outstanding pose override.

```sh
bash Tests/AutomationProbe/verify.sh /path/to/HappyPianist <test-device-UDID>
```

The script archives the pinned commit into a new ignored acceptance directory,
creates an empty private-score resource directory, and adds a local SwiftPM
package reference and the actual test method to the UI test target only.
The original consumer checkout is not modified. The test runner receives
`ROAMER_SESSION_SOCKET` via `TEST_RUNNER_ROAMER_SESSION_SOCKET`. Original PNG
bytes become XCTest attachments. Inspect all six exported images; a successful
request or changed pixels alone is not a visual acceptance criterion.

## Historical feasibility result (2026-12-09, `15b9736`)

- Xcode 27.2 (27B5038j), Swift 6.4.2, macOS 27.3, Apple Vision Pro Simulator
  visionOS 27.2 (24N5114a), arm64.
- Consumer build succeeded after creating the empty ignored `Resources/SeedScores`
  directory in the isolated snapshot. No private scores were copied.
- `RecitalUITests/testRoamerCameraProbe()`: 1 passed, 0 failed, 0 skipped;
  68.107 seconds for the test. Host and xcodebuild both exited 0.
- Manually inspected the native-before, full-stage, hands, and native-after
  PNG attachments. The full stage and hand close-up show the expected
  three-dimensional perspective change; the final image returns to the
  original view. The test independently verified 100% scale and unchanged
  0:00 playback position, then played, advanced, paused and returned to the
  library using native XCTest.
- Roamer regression suite: 185 tests passed, 0 failures; Release build and
  existing CLI help/version succeeded. Verified that applying the tracked
  patch reproduces the exact accepted test source and the copied wire file
  is byte-identical. The packaged reproduction script itself has not yet
  been rerun end to end.
- Actual result bundle and PNGs from the first run:
  `.build/issue26-probe/probe.xcresult` and `.build/issue26-probe/attachments/`.
  These local artifacts are not tracked. The test runner reported a QoS
  priority-inversion warning during navigation; the test still passed.

## Public product acceptance (2026-12-09)

- `bash Tests/AutomationProbe/verify.sh ../HappyPianist <test-UDID>` completed;
  `RecitalUITests/testRoamerCameraSession()` passed in 68.940 seconds, zero
  failures/skips, host and xcodebuild both exited 0.
- The actual local SwiftPM product built for visionOS 27.2, with no production
  App dependency. Six PNG attachments were exported and visually reviewed:
  native before/after, full stage, hands, elevated overhead and pedals.
  The final image returns to the original native framing. Scale and initial
  position assertions, play, advance, pause, and return to library passed.
- Local evidence: `.build/acceptance/automation-probe.MnCyz8x9/`.
  This directory includes the xcresult, original attachments and both exit
  statuses; it is ignored by Git.

## Real host lifecycle tests

On a dedicated booted Simulator, install the independently built Fixture and
opt in to the real host test. Specify a new evidence directory:

```sh
bash Tests/SimulatorFixture/build.sh
xcrun simctl install "$UDID" .build/simulator-fixture/RoamerTestApp.app
mkdir -p .build/acceptance
ROAMER_AUTOMATION_REAL_DEVICE="$UDID" \
ROAMER_AUTOMATION_REAL_OUTPUT="$PWD/.build/acceptance/host-test-$(date +%Y%m%d-%H%M%S)" \
  swift test --filter RoamerHostIntegrationTests
```

This test changes camera pose and restarts only the Fixture on the explicitly
selected device. It skips by default. Do not run it in a device used by someone
else. Preserve and inspect screenshots and logs.

Observed on visionOS 27.2 (2026-12-09): the full opt-in test passed in
148.734 seconds. It verified normal automatic restoration, concurrent CLI
handoff rejection, a throwing body, peer disconnect, SIGTERM, Swift task
cancellation, the actual 120-second host idle deadline, and replacement App
PID at scope exit. After each case the device lock was available and no
camera override remained. Host exit statuses and socket cleanup matched the
expected outcome. The three normal-path PNGs were visually reviewed; the
Fixture oracle was identical before and after camera changes. Local evidence:
`.build/acceptance/automation-host-20261209-152912/`.

The regular suite completed with 193 tests (192 passed, one opt-in real test
skipped, no failures); the real test was run separately as above. The Release
build and CLI root help, version, and test-session help passed.

## Limits

The test viewpoints are calibrated to the pinned HappyPianist stage, not
universal presets. The isolated consumer's static preview does not prove
completed performer motion or recording. This is not a migration of the live
HappyPianist repository or a released package. Actual rendered-frame readiness
is not guaranteed by the pose acknowledgement. Boot replacement is covered
by state-store and identity tests, not by a real reboot during a session;
that requires separate permission to interrupt a dedicated device. The
custom device-set path is checked by the existing inventory/identity tests,
but has not been exercised by a real external XCUITest; provision a separate
27.2 set for that check. Pre-existing and uncertain override rejection is
covered at the state-store boundary; deliberate takeover of another user's
camera was not tested. A real manual camera move during a scope, abrupt host
SIGKILL, different supported runtimes, and the full boundary/combination
matrix remain unverified. These limits do not invalidate the observed P0
camera workflow on 27.2, but do limit broader acceptance. Recording, spatial
input and scene/AX inspection are not yet exposed by the library.
