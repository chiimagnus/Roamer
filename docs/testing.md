# Testing and acceptance

**This page defines Roamer's single definition of done.** Swift tests,
real visionOS Simulator sessions, an independent Fixture, macOS host state,
and GitHub Actions provide different kinds of evidence. They do not replace
one another. Update this page when test entry points or acceptance criteria
change. See the [Fixture guide](../Tests/SimulatorFixture/README.md) for
specific Fixture operations.

## Definition of done

| Change or check | Required evidence |
| --- | --- |
| Testable feature or defect | Identify the original trigger and root cause. Preserve a regression that fails under the old behavior (Red), make it pass (Green), then refactor and remove obsolete paths. |
| Swift unit tests | `swift test` discovers and runs the relevant `RoamerCoreTests`; check complete exit status, failures, and skips. |
| Build and CLI | `swift build -c release` succeeds. Run local `.build/release/roamer --help`, `--version`, and command-specific help; discovery and usage agree with `CLICommand` and actual parsing. |
| Real Simulator | For device, spatial input, keyboard, AX, private ABI, scene, audio, recording, or recovery changes, verify the full path on a booted AVP Simulator. |
| Host safety and recovery | macOS foreground focus and pointer remain unchanged. Failure, interruption, timeout, concurrency, and recovery affect only owned resources; no leaks or leftover debuggers. |
| Documentation and diff | Keep feature guides and English/localized user entry points aligned. Check live links, anchors, indexes, schema facts, and `git diff --check`. |

For **documentation-only changes**, review each page's responsibilities,
current facts, paths, commands, navigation, references, first
`## Invariants` section, and English/localized consistency.
Do not automatically start a Simulator, build, or install the product.
Changes to test scripts, configuration, or rules consumed at runtime require
additional checks through the actual consumer. Static parsing alone does
not demonstrate runtime behavior.

## Root cause and maximum feasible coverage

**Cover all applicable environments, conditions, failure states, boundaries,
extremes, and feasible combinations as thoroughly as possible. A handful
of normal cases, passing unit tests, or green CI is not sufficient.**

Identify applicable cases before implementation and execute as many as feasible:

- **Environment:** Minimum and current supported macOS, Xcode/visionOS runtime,
  Apple Silicon, newly started and already running Simulator, default and
  non-default input modes, different target Apps. Physical Vision Pro is
  **outside current production support**.
- **Input:** Missing or extra arguments, invalid numbers, NaN/Infinity,
  negative/zero/extreme/out-of-range values, invalid bundle/node IDs,
  Unicode/empty text, valid/invalid coordinates, recent/stale screenshots.
- **State and recovery:** Zero, one, or multiple booted Simulators; App not
  launched, launched without AX readiness, or changed PID; stale pose/node;
  denied permissions or incompatible private API; partial output; errors,
  timeout, interruption, and repetition.
- **Concurrency and external resources:** HID press/release, concurrent
  debugging sessions, preexisting user debugger, audio tap and source changes,
  instance replacement during screenshot/scene, host focus/pointer/audio route,
  and resource release after long-running operations.
- **Combinations:** Cover each applicable condition and extreme, then expand
  pairwise and multi-factor interactions, including known failure combinations,
  as far as feasible. A large matrix is not a reason to skip executable checks.

For **each** applicable scenario that cannot be safely tested, record the
condition, blocking reason, alternative evidence, user impact, follow-up
verification, and whether it blocks completion. Do not claim full acceptance
without required real behavior tests. Simulated unit tests establish logic,
not private platform ABI compatibility.

## Test layers and isolation

| Layer | Current entry point | Evidence and limits |
| --- | --- | --- |
| Unit | `Tests/RoamerCoreTests` / `swift test` | Arguments, projection, codecs, lifecycle. Does not prove the Simulator receives input. |
| Test automation | `RoamerAutomationTests`, opt-in `RoamerHostIntegrationTests`, [external XCUITest](../Tests/AutomationProbe/README.md) | Typed transport and error paths; real host/Fixture recovery; external test runner, images and App assertions. |
| CLI discovery | `CLIHelpTests` / `swift test` | Runs the built CLI for root, group, leaf help, aliases and malformed requests with an invalid DEVELOPER_DIR. Checks usage errors, device selector applicability, test integration guidance, accepted Xcode options and versioned guide links without device operations. |
| Native media integration | `SimulatorRecordingTests` / `swift test` | Real H.264/HEVC hardware encoding on macOS with controlled IOSurface and PCM; single MOV, scaling, sampling, synchronization, images, cleanup, and cancellation. Does not prove the private Simulator framebuffer or CoreAudio tap works. |
| Fixture / oracle | `Tests/SimulatorFixture` | Gestures, keyboard, AX, entities, tone, and session actually received by the App; not Roamer's production observation output. |
| Real Simulator | Native `simctl`, production `roamer`, screenshots, outputs, and independent oracle | End-to-end behavior in the tested environment; not proof for physical Vision Pro or other SDK versions. |
| macOS host checks | Foreground App, pointer, route, helper/debugger/tap state before and after | No focus theft or changes to unowned resources; Fixture logs alone are insufficient. |
| CI | [ci.yml](../.github/workflows/ci.yml) | Swift tests, arm64 build, and version checks on the runner; no real visual, interactive, or A/V end-to-end acceptance. |

`RoamerCoreTests` is the single SwiftPM test target and depends on the CLI
executable for process-level help tests. The Fixture is a separate visionOS
App; `swift test` does not build or run it automatically.
Isolate temporary files, evidence, and target state. Do not destructively reset
a user's existing App, Simulator workspace, or debugger. Do not replay
non-idempotent spatial input when the outcome is unknown.

## Real Simulator acceptance

After obtaining permission to operate and interrupt the target Simulator:

1. Record the selected AVP Simulator UDID, device set, boot identity, target PID, macOS foreground
   App and pointer, and relevant audio routes. Pin the selectors across the run;
   other devices must remain unaffected. Use a new ignored directory
   `.build/acceptance/<run-id>/` for each run; preserve useful failure evidence.
2. Launch and terminate only the Fixture owned by this run. Reboot affects
   the **whole Simulator** and requires explicit permission to interrupt it.
   After reboot, check the boot identifier and rejection of old poses/nodes.
   Use the **latest original screenshot PNG** for coordinates, not an AX
   frame, scene XYZ, or scaled preview.
3. For each affected capability below, check production Roamer outputs and
   independently verify the final outcome through an App oracle, system state,
   or decoded media. For cross-App or private runtime changes, include an
   unmodified App.
4. Check cleanup on success, extremes, failure, repetition, concurrency,
   and interruption. Restore overlays, input, and audio state changed by this
   run; detach its debugger, stop its Fixture, and recheck macOS pointer/focus.
   Preserve owned failure evidence.

| Capability | Observable acceptance criteria |
| --- | --- |
| devices / status / launch / wait / terminate | Zero, one, and multiple eligible devices; explicit selection, missing IDs and custom sets; no cross-device fallback. Real process state; AX readable for the same PID in wait. |
| screenshot / observe / press | Decodable original image and current-PID AX; Press produces the expected business state; stale and cross-device nodes are rejected; default PNG paths do not collide across devices; screenshots preserve the current camera and indicator. |
| key / type | Fixture receives full down/up sequence, modifiers, and text/submit; uninitialized, unsupported and conflicting keyboard mode records are rejected without changing them; explicit native mode switching enables verified text input. |
| test / test-session ([integration guide](features/automation.md)) | External UI test resolves the matching package revision, links only the test product and runs on the intended Simulator; real camera, PNG attachments, native gestures/AX, scene/detach, decoded recordings and independent App assertions. Verify normal/throwing scope, invalid requests, disconnect, cancellation, signals, timeouts, concurrent CLI rejection, target replacement and owned resource cleanup. Verify managed sequential scopes, missing sessions, child launch/test failures and cancellation; check result evidence and host cleanup. |
| pose / gaze / gestures / handoff | Actual visual change and correct Fixture gesture oracle for affected paths; drag direction and magnify/rotate values under nonidentity camera poses; native-published pose after handoff; dry-run leaves state unchanged; manual gaze/click alignment after translated and rotated overrides; invalidate old overrides after native movement or reboot; reject uncertain delivery and concurrent Roamer writers; release keys/pinches on failure and SIGINT/SIGTERM, including interruption at message boundaries, both hands, repeated signals, maximum hold and cleanup failure. |
| indicator / crown | Valid spatial input enables the native gaze target; read-only commands preserve visibility. CLI-to-manual and manual-to-CLI gaze/click alignment, including camera changes; progressive immersion changes and returns to its starting value. |
| observe --debug | Native XYZ axes and bounds appear in screenshot; preexisting overlays remain enabled; normal and failure paths restore owned changes. |
| scene | Entities, parent transforms, bounds, index, and four readable geometry views agree with the independent spatial oracle; no leftover debugger or temporary assets. |
| audio status / capture | Current HostRoute, Simulator 997 Hz tone, and rejection of host and concurrent other-Simulator interference; route unchanged and no tap left after SIGINT. |
| record | Single-pass real-time A/V decodes with synchronized duration and host time; verify actual frame count, gaps, resource peaks, early completion, cancellation, source exit, and resource release. No intermediate video; WAV retention agrees with manifest. A failed manifest remains publishable when an isolated small volume fills. |
| reboot and host | Same UDID with a new boot; old state invalidated. macOS foreground App, pointer, and unowned audio devices unaffected. |

The screenshot and AX tree in `observe`, and the native capture and screenshot
in `scene`, are not atomic same-frame data. Do not substitute single-frame
agreement for the declared non-atomic semantics. The `wait` timeout must
cover device lookup, process lookup, and AX reading under **one absolute deadline**.

## Performance, capacity, and resources

When a change affects latency, timeout, input size, recording, or resource
lifecycle, compare before and after under equivalent Mac, Xcode, Simulator,
and target App conditions. Distinguish cold starts from repeated operations.
Record input size, timing distribution, peak CPU/memory, and remaining
processes, taps, debuggers, or temporary files after completion. Include error,
interruption, and target disappearance paths, not only one successful recording.

For repeated samples, report count, median, and worst or tail latency.
Do not infer a permanent speed budget from one local measurement.
Without comparable before/after evidence, do not claim a speedup or reduced
resource use. Correct behavior and host safety take precedence.

## Evidence and closeout

Record OS, Xcode, visionOS runtime, commit, commands, **complete exit status**,
actual test/failure/skip counts, applicable conditions and combinations,
outputs or Fixture results, host state before and after, and **each**
untested limitation. CLI `ok`, IPC ACK, generated files, or one end-to-end
success cannot replace verification of final effects and failure recovery.

For defects, verify the smallest common root cause and all reachable entry
points. Keep unreproduced or platform-blocked gaps in the current Feature or
issue with evidence. Do not fabricate a passing result. Historical failures
and stopped approaches remain in `.github/features/**`.
Use the [PR template](../.github/PULL_REQUEST_TEMPLATE.md) to collect evidence
and follow [Contributing](../CONTRIBUTING.md).
