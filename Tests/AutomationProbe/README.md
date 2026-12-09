# Issue #26: XCUITest camera transport experiment

This is a finite, experimental acceptance probe, not a supported SDK or a
released automation protocol. It establishes whether a real visionOS UI test
runner can call the existing macOS Roamer core without launching a CLI for each
operation or modifying the App. A local Unix-domain stream socket worked on the
tested Simulator. There is no HTTP server, production App endpoint, or second
Simulator backend.

## Reproduce

Use a **dedicated, already booted visionOS 27.2 test Simulator** and a local
HappyPianist checkout containing commit
`35815560ef2db97b65f751aa6b7a0e92d601fc65`. Do not use a device with another
active controller or outstanding pose override.

```sh
bash Tests/AutomationProbe/verify.sh /path/to/HappyPianist <test-device-UDID>
```

The script archives the pinned commit into a new ignored acceptance directory,
creates an empty private-score resource directory, applies the exact test
method, and compiles the same wire implementation on both platforms. The
original consumer checkout is not modified. The test runner receives the
private socket path through `TEST_RUNNER_ROAMER_PROBE_SOCKET`, and the host
binds to an explicit device and the actual running App PID. The PNG bytes
become XCTest attachments. Inspect all four exported images; a successful
request or changed pixels alone is not a visual acceptance criterion.

## Observed result (2026-12-09)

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

## Limits

This proves the cross-environment feasibility gate only. Session ownership
against concurrent CLI writers, pre-existing camera overrides, invalid or
replaced boot/PID, peer termination, signal interruption, timeout, screenshot
render synchronization, partial results, production API packaging and
recording are not yet accepted. The host currently uses the existing
operation-level input locks, not a session-wide lease. It attempts handoff
on failure but cannot guarantee recovery after abrupt host termination.
The experiment uses JSON framing with an encoded PNG and bounded frame
size; this is not a final media transport contract. Do not ship or depend on
these probe types as a public API.

The two test viewpoints are calibrated to the observed HappyPianist stage;
they are not general-purpose camera presets. The scene is the consumer's
static preview and does not prove completed performer motion or recording.
