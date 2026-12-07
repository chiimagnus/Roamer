# Engineering standards

This page owns Roamer's Swift/CLI conventions and engineering decisions.
[Architecture](architecture.md) owns layering; [Testing](testing.md) owns
the **single definition of done**. These rules guide future changes, not
an assertion that every historical line of source has been audited.

## Platform and language

[Package.swift](../Package.swift) is authoritative for minimum macOS,
Swift tools version, targets, and dependencies. The current baseline is
Apple Silicon, macOS 26.6+, Swift tools 6.4, Xcode 27+, and visionOS 27+
Simulator. Prefer native Swift, Foundation, and platform APIs, checking
availability against the actual SDK. Do not raise the minimum OS or add
compatibility wrappers merely for modern syntax.

Roamer is a CLI. **Bailey's MVVM, SwiftUI, and window lifecycle conventions
do not apply.** Follow the existing ownership of state, HID, and private ABI.

## Arguments, errors, and machine output

- Validate arguments and bounds before private API calls. Explicitly reject
  non-finite floats, invalid hands, unknown options, and wrong argument counts.
  Do not hide invalid input by clamping or silently substituting defaults.
- `CLI.help` defines command syntax. Update parser tests and English/localized
  user entry points when changing arguments, defaults, or visible errors.
  Do not maintain drifting full option tables in multiple documents.
- `observation.json`, `scene.json`, `audio.json`, and `recording.json` have
  automation consumers. Before changing types, units, states, filenames,
  publication timing, or non-atomic capture markers, identify consumers and
  update tests and the corresponding feature guide. Do not implicitly localize
  machine output.
- Classify failures so callers can act. Do not represent unsupported,
  unavailable, or unknown outcomes as empty results or success.
  Obtain new evidence before retrying non-idempotent spatial input.

## Concurrency and native boundaries

- Keep short argument and state operations synchronous. Assign explicit
  ownership for expensive I/O, deadlines, termination, and cancellation.
  An `async` declaration does not by itself move work off the current thread.
- Resolve Swift 6 concurrency diagnostics using actual isolation. Do not hide
  races using `nonisolated(unsafe)`, swallowed errors, or arbitrary sleeps.
- Verify Objective-C runtime and private C/SIMD layouts and signatures using
  repeatable evidence from the current runtime. Do not introduce guessed
  selectors, KVC, or parallel backends.
- After key-down, pinch, overlay, attach, or process-tap setup, verify matching
  release on success, failure, cancellation, signal interruption, and repeated
  invocation. Do not remove preexisting user state.

## Code, comments, and dependencies

Reuse existing paths, the standard library, and platform capabilities first.
Introduce abstractions only for actual multiple implementations or isolation
requirements. Fix the failed invariant at its owner, trace other affected
entry points to real results, and remove replaced prototypes in the same
change. Do not retain parallel compatibility paths.

Use names that describe responsibilities, explicit state, early returns,
and narrowly scoped side effects. Comments explain **why**, non-obvious
boundaries, and recovery rather than narrating each line. Preserve copyright,
licenses, and required ABI information. Do not embed real private information
or credentials in data, logs, or errors.

New dependencies require an existing problem and an explanation of deployment
impact. SwiftPM currently has no remote package dependencies.
The Fixture is an independent test App, not a production target or data source.

## Commits and maintenance

Use CodeGraph to locate relevant symbols and callers before changing code;
read documentation directly. Use Red → Green → Refactor for testable changes.
Cover all identified, safely executable conditions, extremes, and combinations
as far as feasible. Report untested conditions individually. See
[Testing](testing.md) for test layers and entry points.

For each independent change, integrate actual behavior, remove obsolete paths,
update affected documentation, and verify it. Review the entire diff and
include only this task's changes in its commit. See [AGENTS.md](../AGENTS.md)
and [Contributing](../CONTRIBUTING.md).
