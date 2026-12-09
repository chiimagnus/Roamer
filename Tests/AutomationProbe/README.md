# Issue #26: external XCUITest acceptance

Verify the actual SwiftPM `RoamerAutomation` product from an external visionOS
UI test target, using the matching finite macOS host and existing RoamerCore.
See [programmable automation](../../docs/features/automation.md) for the contract.

## Reproduce

Use a **dedicated, already booted visionOS 27.2 test Simulator** and a
sibling HappyPianist checkout containing the managed-runner integration
(`10b0b078`) or a later compatible revision. Use the matching Roamer v0.4.0
tag with this launcher. Do not mix the managed launcher with pre-v0.4.0
source. Earlier experiments below used the single-session host.
Do not use a device with another active controller or outstanding pose override.

```sh
cd ../HappyPianist
UDID="YOUR-SIMULATOR-UDID"
export ROAMER_TEST_REVISION=v0.4.0
bash scripts/test-roamer.sh "$UDID" viewpoints
bash scripts/test-roamer.sh "$UDID" recording
bash scripts/test-roamer.sh "$UDID" spatial
```

The consumer owns the test code, viewpoints, package dependency and launcher.
Its launcher can resolve the same immutable local Git revision used for the
host, or use the sibling working checkout when `ROAMER_TEST_REVISION` is unset.
See the consumer's `docs/testing.md` for prerequisites, artifacts and assertions.
The recording verifier also requires ffmpeg/ffprobe. Historical snapshot
patches remain reproducible from Roamer commit `8cc42ef`; they are not a
second maintained copy of the consumer tests. Inspect the actual images,
media verification and independent App assertions.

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

### Common score interval and structured evidence

The next run used four 12-second recordings of the same reference score and
verified that each covers score time **16–24 s**. The original MOV and WAV
48 kHz stereo PCM were bit-identical for all four takes. The independent
verifier checked source SHA-256, full decoding, original packet timestamps,
receipt identity, nonzero audio, and reference-waveform alignment. The
originals were not trimmed or reencoded. Results:

| View | Score start (s) | Offset in original MOV for score 16–24 s | Frames | Waveform correlation |
| --- | ---: | --- | ---: | ---: |
| Full stage | 13.33525 | 2.66475–10.66475 | 360 | 0.9950 |
| Hands | 13.974 | 2.026–10.026 | 354 | 0.9910 |
| Overhead | 13.96325 | 2.03675–10.03675 | 359 | 0.9395 |
| Pedals | 13.7495 | 2.2505–10.2505 | 359 | 0.9925 |

The 4 kHz search grid gives 0.25 ms offset resolution, not a guarantee of
physical A/V timing accuracy. The recording first-frame offset relative to
its audio origin was −14.01 to −3.29 ms. There were 354–360 frames per take,
not an asserted constant frame rate. Inspected an actual four-view montage at
score time 20 s. The XCUITest passed in 180.668 s; host, guest and attachment
export exited 0. The first media verifier failed because container packet
boundaries caused one 1-LSB difference after downsampling. Comparison at
native sample rate passed exactly. A null-output muxer's coarser output
time base also produced timestamp warnings despite strictly increasing
original timestamps; decoding with the demux time base passed without those
warnings. The corrected verifier exited 0 on the unchanged evidence.
Local evidence: `../HappyPianist/.build/TestResults/roamer.VFrwaht1/`, including
`alignment.json`, `aligned-20s.png`, and `verification-final.exit`.

### Fixed-revision external consumer and actual spatial input

`ROAMER_TEST_REVISION=f644e211f9df19cc9f59ed1decc11e2d13fbb47f` resolved the
Roamer source-control dependency from the sibling local Git repository in
an isolated copy of the actual consumer test project. `Package.resolved`
contained the exact revision, the host built from its Git archive, and
the actual visionOS Runner compiled and imported the pinned module. This
is a reproducible immutable local dependency, not a remote release.

`testRecitalSpatial()` passed in 89.159 s, with guest, host and attachment
export all exiting 0. The actual screen-calibrated drag changed the paused
playback position from 0 to 29.56404 s in native AX; the independent XCTest
clock agreed. The native scene contained 833 entities, including the stage
and piano, and 318 model bounds. The debugger detached; the scale and
position survived camera restoration. Native AX Press started playback;
XCTest then verified progress, paused and returned to the library.
Local evidence: `../HappyPianist/.build/TestResults/roamer.wLhN35Vj/` (pinned
build/resolve logs, xcresult, original PNG/JSON, and exit statuses).
The real consumer changes are in HappyPianist `ac857880`.

The earlier scene expression failed in a larger real scene after 10 s.
Unique LLDB local identifiers avoid expression-symbol collisions, and the
capture budget is now 30 s inside the existing 60 s watchdog. Actual native
AX was unavailable when the Simulator's automation accessibility service
was disabled after XCTest exited; the live XCUITest AX observations and
Press succeeded without modifying system settings. No fake AX tree or
scene fallback was introduced.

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

### Final regression and release preparation

On the final implementation revision `f644e21`, `swift test` exited 0:
198 tests, 196 passed, two opt-in real tests skipped. Both opt-in tests were
then run separately with fresh output roots on the dedicated visionOS 27.2
Simulator and passed (149.704 s camera/ownership/recovery; 40.515 s recording).
The invalid-coordinate request failed without changing the Fixture oracle;
actual before/changed/restored screenshots were reviewed. The recording
cases completed at 3 s, requested early completion at 2.272 s, and recovered
with another 3 s capture. Four interruption cases produced failed receipts,
with the tested camera lock and audio route restored. Both commands exited 0.
The booted-device inventory and foreground App at the two host snapshots
matched. Pointer coordinates differed between snapshots; no unchanged-pointer
claim is made from these observations. Evidence:
`.build/acceptance/issue26-final-fixture-20261209-164955/`.

The local Release build, CLI root/help/version and test-session help passed.
Architecture is arm64 and the load command specifies macOS 26.6 minimum.
The local archive contains only the executable and original LICENSE. Evidence:
`.build/acceptance/issue26-release-local/`. The executable still reports 0.3.0;
this is a local development build, not a published release of the new API.
Remote tag, main CI, release and Homebrew publication require separate approval.

### Managed test runner (v0.4.0)

`roamer test` replaces consumer-owned host startup, socket setup, and shutdown.
On the dedicated visionOS 27.2 Simulator, one managed run completed the
spatial and viewpoint tests (88.600 s and 63.982 s; two scopes and exit 0).
The migrated HappyPianist launcher also completed its four-view recording
test (176.476 s; exit 0); all four 12-second recordings matched native PCM
and the common reference window. Local evidence:
`HappyPianist/.build/TestResults/roamer-managed.xToE36wK/` and
`HappyPianist/.build/TestResults/roamer.gA9HFvoc/` (sibling checkout).

### Published v0.4.0 consumer

A separate Xcode UI test project resolved the public GitHub package at exact
version `0.4.0` (revision `e4bdc20c4587a068a797fb42e2e928c78b1beec1`).
The real viewpoint test passed in 66.309 s with one completed Roamer session
and exit 0 on visionOS 27.2. This verifies the remote version, not only local
Git or path dependencies. The published arm64 CLI archive was downloaded
and Homebrew installation was verified separately. Local evidence:
`../HappyPianist/.build/TestResults/roamer-v040-public.K6zXlwPG/`
(the original `resolve.log`, package lock, `run.log` and `run/test.xcresult`).

## Limits

The test viewpoints are calibrated to the HappyPianist stage, not
universal presets. Its static preview and real audio recording do not prove
completed performer motion. The remote v0.4.0 package has also been verified.
Actual rendered-frame readiness is not guaranteed by the pose acknowledgement. Boot replacement is covered
by state-store and identity tests, not by a real reboot during a session;
that requires separate permission to interrupt a dedicated device. The
custom device-set path is checked by the existing inventory/identity tests,
but has not been exercised by a real external XCUITest; provision a separate
27.2 set for that check. Pre-existing and uncertain override rejection is
covered at the state-store boundary; deliberate takeover of another user's
camera was not tested. A real manual camera move during a scope, abrupt host
SIGKILL, different supported runtimes, and the full boundary/combination
matrix remain unverified. These limits do not invalidate the observed camera, recording, spatial drag,
AX and scene workflows on 27.2, but do limit broader acceptance. Other typed
input operations share the existing HID implementation and are exercised by
wire/dispatch regression tests; this issue's new consumer path was not
independently verified for every keyboard layout, hand, gesture and extreme
combination. A separate real Fixture matrix is needed to establish these
broader conditions. The actual consumer uses one bundled reference score;
complex performer candidates and whole-concert quality remain consumer work.
