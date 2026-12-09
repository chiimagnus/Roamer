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

Roamer is a CLI and test automation library, not an App. **Bailey's MVVM,
SwiftUI, and window lifecycle conventions do not apply.** Follow the existing
ownership of state, HID, and private ABI.

## Arguments, errors, and machine output

- Validate arguments and bounds before private API calls. Explicitly reject
  non-finite floats, invalid hands, unknown options, and wrong argument counts.
  Do not hide invalid input by clamping or silently substituting defaults.
- `observation.json`, `scene.json`, `audio.json`, and `recording.json` have
  automation consumers. Before changing types, units, states, filenames,
  publication timing, or non-atomic capture markers, identify consumers and
  update tests and the corresponding feature guide. Do not implicitly localize
  machine output.
- Classify failures so callers can act. Do not represent unsupported,
  unavailable, or unknown outcomes as empty results or success.
  Obtain new evidence before retrying non-idempotent spatial input.

## CLI help and versioned contracts

Follow the progressive help pattern demonstrated by Notion CLI (`ntn`):
make the executable the primary operating manual for both humans and agents.

- **Discover:** `roamer --help` lists commands and concise purposes.
  `roamer audio --help` lists nested commands. Keep these views short;
  detailed parameters belong at the relevant leaf.
- **Inspect:** Every command path supports `--help`, `-h`, and
  `roamer help <command path>`. Leaf help describes purpose, exact usage,
  arguments, options, defaults, units, bounds, incompatible combinations,
  output formats, state and failure semantics, examples, and relevant side
  effects. Include only sections that apply. Help must explain how to
  verify a result, not just how to invoke an operation.
- **One command owner:** `CLICommand` in
  [CLICommand.swift](../Sources/RoamerCLI/CLICommand.swift) supplies command
  identities, discovery, usage errors, and help. Dispatch uses those identities.
  The managed test runner's supported Xcode options also generate its help.
  Share implementation-owned defaults where practical. Verify documented
  arguments and bounds against the parser and core implementation.
  Do not introduce a separate help framework or generated manual.
- **Safe discovery:** Help and version work without an available device,
  credentials, network access, or a usable Xcode installation. Resolve help
  before operations or runtime checks. Valid help returns zero and writes to
  stdout; invalid command paths or mixed help/action requests fail nonzero
  with diagnostics on stderr and no operation side effects.
- **Version ownership:** Ship help inside the executable, in the same change
  and release as behavior. Always use the selected binary's advertised help,
  not the latest repository documentation or a remembered syntax. Link detailed
  guides by release tag; source builds use their matching checkout. Do not ship
  a second CLI manual. Preserve machine-readable output contracts; scripts
  should consume declared fields and states rather than parse explanatory prose.
- **Documentation boundaries:** The README is onboarding, feature guides
  explain stable invariants and implementation, and the Roamer Skill routes
  agents to actual CLI help or the matching Swift interface. The
  [XCUITest guide](features/automation.md) owns client setup and lifecycle;
  public Swift declarations own API signatures.
  Do not duplicate command tables, options, defaults, or version-specific
  protocols in Skills. Add extra documentation commands only for a real
  discoverability or schema need not met by ordinary help.
- **Verification:** Run the actual executable for every root, group, and
  leaf help path and alias, malformed requests, and argument/usage errors.
  Check exit status, stdout/stderr, absence of side effects, and parity
  with behavior. Verify the packaged executable too when publishing.
  See [Testing](testing.md).

## Concurrency and native boundaries

- Keep short argument and state operations synchronous. Assign explicit
  ownership for expensive I/O, deadlines, termination, and cancellation.
  An `async` declaration does not by itself move work off the current thread.
- Keep the test client and host version-compatible and share CLI/Core dispatch,
  deadlines and resource ownership. Do not add private platform bindings to the
  client or production consumer App. See [XCUITest integration](features/automation.md).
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
