# Roamer development guidelines

This is the repository's single entry point for AI development instructions. See the
[README](README.md) for the product and the [documentation index](docs/README.md)
for documentation ownership and maintenance triggers. Before changing code, trace
the CLI entry point, the state owner, and the actual Simulator side effects.
Do not rely on function names or old plans alone.

## Engineering approach

Roamer provides a Swift CLI and test-only API for **booted Apple Vision Pro
Simulators only**.
Mac Virtual Display, AirPlay, and wireless connections to a physical Vision Pro
are not control backends. [Package.swift](Package.swift) defines the toolchain,
minimum OS, and SwiftPM targets; Bailey's SwiftUI, MVVM, app installation,
signing, and window-management conventions do not apply.

Fix the invariant at its common owner. Reuse existing implementations, the
standard library, and platform capabilities first. Do not introduce protocols,
factories, compatibility layers, or a second backend for a single implementation.
When replacing a prototype, remove obsolete paths, rules, and fallbacks in the
same change.

## Non-negotiable boundaries

- **One target:** Bind to exactly one booted AVP Simulator through CoreSimulator.
  Do not confuse device UDID, boot generation, and App PID. Fail explicitly on
  missing or ambiguous devices or a changed instance; never guess or switch targets.
- **No host interaction:** Never move the Mac pointer, inject host keystrokes,
  activate Device Hub or Simulator windows, or steal focus. An AirPlay display
  is not a Simulator. Report unsupported capabilities instead of falling back
  to macOS UI automation.
- **Coordinates and input:** Original screenshot pixels, AX `nativeFrame`,
  and scene reference spaces are distinct coordinate systems. Do not convert
  them using heuristics. Do not switch input modes automatically. Release
  pressed keys, modifiers, and pinches when an input operation fails.
- **Native ABI:** Private classes, selectors, method encodings, SIMD/C layouts,
  and data versions must match the current runtime; otherwise fail fast.
  Never use stale data, Fixture output, sleeps, pixel changes, or guessed APIs
  as production fallbacks.
- **Resource ownership:** Restore only overlays, routes, and input state changed
  by the current operation; detach only its debugger and delete only temporary
  files with proven ownership. Expose cancellation, timeout, partial success,
  and cleanup failures.
- **Test automation:** The matching `RoamerAutomation` client and finite
  `test-session` host share Core and device ownership with the CLI. Link only
  the test target; keep the production App independent. See
  [XCUITest integration](docs/features/automation.md).
- **Versioned CLI help:** Discover commands from the actual executable. Keep
  command identity, usage, and help in one owner; every command path must
  provide offline, side-effect-free help. See the
  [CLI design standard](docs/standards.md#cli-help-and-versioned-contracts).
  Do not duplicate version-specific operating instructions in the Skill.
- **Output contracts:** `observation.json`, `scene.json`, `audio.json`, and
  `recording.json` have automation consumers. When changing schemas, units,
  filenames, states, or non-atomic capture semantics, update actual producers,
  consumers, tests, and the relevant feature guide together. CLI `ok` does not
  prove the target App responded.
- **Maximum feasible verification:** Cover all applicable test environments,
  conditions, failures, boundaries, extremes, and feasible combinations.
  Fix the shared root cause and verify all affected entry points and actual
  outcomes. For each untested condition, record the reason, impact, alternative
  evidence, and follow-up verification. Do not claim complete acceptance when a
  required gate has not passed. See [testing.md](docs/testing.md#root-cause-and-maximum-feasible-coverage).

## Read before changing

| Area | Authoritative guidance |
| --- | --- |
| CLI, layers, and cross-command state | [Architecture](docs/architecture.md); `CLICommand` in `Sources/RoamerCLI/CLICommand.swift` |
| Swift, arguments, errors, native bridges | [Standards](docs/standards.md) |
| Definition of done, unit tests, real Simulator, host safety | [Testing](docs/testing.md); [Fixture guide](Tests/SimulatorFixture/README.md) |
| Environment, builds, debugging | [Development](docs/development.md) |
| CI, versions, packages, Homebrew | [Release](docs/release.md) |
| Runtime, C/SIMD, private Xcode interfaces | [Private APIs](docs/private-apis.md) |
| XCUITest client and host | [XCUITest integration](docs/features/automation.md) |
| Spatial input, keyboard, AX, debug, scene, audio | The corresponding `## Invariants` and verification section in the [feature guides](docs/README.md#feature-guides) |
| Issues, PRs, security, attribution | [Contributing](CONTRIBUTING.md), [Security](SECURITY.md), [Notice](NOTICE.md) |

## Execution and verification

Use `rtk codegraph sync` followed by `rtk codegraph explore "<symbol or question>"`
or `rtk codegraph node <symbol or file>` to locate code and callers. Read source
and tests when the index does not cover the path. Read documentation directly.
When reusing a helper, follow it through its actual side effects and recovery,
not merely a successful call.

Use **Red → Green → Refactor** for testable features and fixes: establish the
real failure, fix its root cause, remove obsolete paths, and run the affected
regressions and maximum feasible real acceptance tests. Run SwiftPM tests and
a release build for functional code changes. The single
[definition of done](docs/testing.md#definition-of-done) also covers mechanical
entry points and documentation-only changes.

Update the relevant feature guide, user entry points, tests, and live index in
the same change. Clean up as each change is completed, not in a final catch-all
task. Follow the existing ownership of requirements and plans in
`.github/features/<slug>/`. A historical plan does not authorize resuming
stopped or blocked work.

Operate only on authorized resources. Do not restart a Simulator, take over
a user's App or debugger, push, release, or clean shared caches without
authorization. Commit independent, verified changes atomically; use a concise
subject and explain the change, rationale, actual verification, and remaining
limitations in the body. Prefer English for public contributions. Review the
entire diff and run `git diff --check` before committing.
