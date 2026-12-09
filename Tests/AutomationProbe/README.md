# Issue #26: external XCUITest acceptance

Verify the actual SwiftPM `RoamerAutomation` product from an external visionOS
UI test target, using the matching finite macOS host and existing RoamerCore.
See [programmable automation](../../docs/features/automation.md) for the contract.

## Reproduce

Use a **dedicated, already booted visionOS 27.2 test Simulator** and the
sibling HappyPianist checkout containing commit
`aa83cd39ec156bbc71bb2dd6d17a5d19ce08fbea` or a later compatible revision.
Do not use a device with another active controller or outstanding pose override.

```sh
cd ../HappyPianist
bash scripts/test-roamer.sh <test-device-UDID>
```

The actual consumer now owns the test code, viewpoints, test-only package
dependency and launcher. It builds the matching Roamer host and uses the
same local SwiftPM product in its separate test project. The historical
snapshot patch and launcher remain reproducible from Roamer commit `8cc42ef`;
they are no longer maintained as a second copy of the consumer tests.
Inspect all six original PNG attachments and the independent App assertions.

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

## Actual consumer integration (2026-12-09)

- HappyPianist commit `aa83cd39` uses the real App target and existing XCTest
  helpers in its separate `HappyPianistRoamerTests` project. Roamer source
  revision `8cc42ef` was clean for the host and client build.
- `RecitalUITests/testRecitalViewpoints()` passed in 69.591 seconds on
  visionOS 27.2; 1 passed, 0 failed or skipped. Host, xcodebuild and attachment
  export exited 0. The six actual screenshots were visually checked,
  including the restored native view. Scale, initial playback position,
  score title, play/pause, progress and return to the library were asserted.
- The ordinary HappyPianist UI test project also built successfully without
  resolving or linking Roamer. Its shared package lock is not duplicated.
- Local evidence: `../HappyPianist/.build/TestResults/roamer.AO8MIRbC/`.
  Both revisions are local, not published releases.

## Real consumer recording

Run the HappyPianist launcher with the optional `recording` mode.
On visionOS 27.2 (2026-12-09) the four-view test passed in 165.835 seconds:
host, xcodebuild and attachment export succeeded. Each recording completed
at exactly 8 seconds, 1920x1080 H.264, 239 frames (29.875 fps), with no
pixel-pool exhaustion or capture queue drops. All four movies decoded;
original packet timestamps were strictly increasing. First and last frames
were visually checked. JSON attachments associate each view and its native
playback clock with the matching canonical host receipt.

The first attempt, with XCUITest automatic screen recording enabled, failed
with framebuffer capture starvation and an encoder release timeout. The
controlled rerun selecting screenshots and disabling system attachments
succeeded. This supports, but does not prove, encoder resource contention.
The actual captured PCM matched the reference score (waveform correlation
0.964–0.998 after alignment); start positions ranged from 13.387 to 14.838 s.
The four takes therefore share about 6.55 s of score time, not identical
sample boundaries. MOV and raw WAV matched. Local evidence:
`../HappyPianist/.build/TestResults/roamer.9LawIncR/` (successful run,
including media-verification.json and first/last frame montage) and
`../HappyPianist/.build/TestResults/roamer.pEnppRdl/` (failed run).
This establishes recording and evidence association, not performer motion quality.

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

The earlier camera regression suite completed with 193 tests (192 passed,
one opt-in real test skipped, no failures); its real test was run separately
as above. Release build and CLI root help, version, and test-session help passed.

The independent recording lifecycle test passed in 43.150 seconds on the
same dedicated Simulator. The Fixture launches in an explicit
`--recording-tone` test mode and verifies its actual 997 Hz PCM source;
this avoids coupling recorder lifecycle verification to AX readiness.
The first AX-driven setup timed out before recording began, with a native
children error; AX readiness itself is not claimed verified by the rerun.
Fixed-duration (3 s), early completion (2.411 s), and post-failure recovery
(3 s) recordings completed and passed the independent audio verifier.
Throwing test body, collection timeout, SIGTERM, and peer disconnection
each produced a failed receipt, released the camera lock, and preserved
the audio route. Local evidence:
`.build/acceptance/automation-recording-20261209-160956/`.
The preceding setup failure is preserved in
`.build/acceptance/automation-recording-20261209-160833/`.

## Limits

The test viewpoints are calibrated to the HappyPianist stage, not
universal presets. Its static preview does not prove completed performer
motion or recording. The actual consumer integration is local; a published
fixed-version dependency is still pending. Actual rendered-frame readiness
is not guaranteed by the pose acknowledgement. Boot replacement is covered
by state-store and identity tests, not by a real reboot during a session;
that requires separate permission to interrupt a dedicated device. The
custom device-set path is checked by the existing inventory/identity tests,
but has not been exercised by a real external XCUITest; provision a separate
27.2 set for that check. Pre-existing and uncertain override rejection is
covered at the state-store boundary; deliberate takeover of another user's
camera was not tested. A real manual camera move during a scope, abrupt host
SIGKILL, different supported runtimes, and the full boundary/combination
matrix remain unverified. These limits do not invalidate the observed
camera and recording workflows on 27.2, but do limit broader acceptance.
Spatial input and scene/AX inspection are not yet exposed by the library.
