# Contributing to Roamer

Roamer provides a CLI and test-only Swift API for **Apple Vision Pro Simulator**, not physical Vision Pro.
Start with the [README](README.md) as a user, or with [AGENTS.md](AGENTS.md)
and the [documentation index](docs/README.md) as a contributor.

## Report a bug or request a feature

Check existing [issues](https://github.com/chiimagnus/Roamer/issues) and
[pull requests](https://github.com/chiimagnus/Roamer/pulls) first.

For bugs, include the actual and expected results, minimal reproduction steps,
Roamer version or commit, macOS, Xcode, visionOS Simulator runtime, and the
number of booted devices. For input, AX, or A/V issues, include the target
App, input mode, output status, and whether an external debugger is attached.
For XCUITest issues, include the host and package revisions and both exit statuses.

Logs, screenshots, device identifiers, and output directories can contain
private information. Redact them before sharing. Follow [SECURITY.md](SECURITY.md)
for vulnerabilities; do not publish credentials or exploit instructions in an issue.

For feature requests, describe the user task and its value. Distinguish current
Simulator capabilities, unverified private platform capabilities, and physical
Vision Pro as a separate product boundary. Do not describe future support as
already implemented.

## Make a change

See [Development](docs/development.md) for setup and commands, and
[Architecture](docs/architecture.md) for layers and side-effect ownership.
Read [Private APIs](docs/private-apis.md) before changing private interfaces,
then locate the current runtime and actual call chain.

Use the existing `.github/features/<slug>/` structure for complex requirements,
plans, and implementation evidence. Small, well-defined changes do not need a
new plan. Understand the existing code and fix the failed invariant at its
owner instead of adding another backend, host-input fallback, or obsolete
compatibility code.

## Before submitting

[Testing](docs/testing.md#definition-of-done) defines the single completion standard.
Cover all applicable test environments, conditions, failures, boundaries,
extremes, and feasible combinations. Run real Simulator and Fixture acceptance
tests wherever possible. A passing `swift test`, CLI `ok`, or green CI run
does not prove complete App behavior. Report each untested condition,
its reason, impact, and follow-up verification.

For testable defects, preserve a failing regression that reproduces the actual
precondition, then use Red → Green → Refactor. Update the affected guides,
index, English and localized user documentation, and consumed output schemas.
Remove replaced prototypes and fallbacks in the same change. For documentation
alone, follow the documentation acceptance checks without unnecessarily
starting or rebooting a Simulator.

Review the full diff for correctness, private information, and local paths;
run `git diff --check`. Commit independent changes atomically. Prefer a clear
English subject for public contributions, and explain the actual change,
rationale, completed verification, and untested limitations in the body.

## Pull requests

Use the [PR template](.github/PULL_REQUEST_TEMPLATE.md) to lead with the problem,
observable change, and user benefit in plain language, then report actual tests.
Include related requirements, root cause, trade-offs, and
unresolved defects when relevant. For visual, spatial-input, or media changes,
include comparable evidence from the same Simulator conditions and an
independent oracle where feasible. Use screenshots for static changes and
recordings when motion or A/V synchronization matters; non-visual changes do
not need a demo.

Physical hardware, protected services, existing user Simulator sessions, and
third-party Apps are not default test assets. Before rebooting, attaching a
debugger, tapping audio, or changing global input mode, confirm ownership,
permission, and recoverability. Do not perform unauthorized high-impact
operations merely to increase test coverage.

## License and attribution

Roamer is licensed under [AGPL-3.0](LICENSE). Preserve existing copyright
and license text. See [NOTICE.md](NOTICE.md) for documentation references and
third-party attribution.
