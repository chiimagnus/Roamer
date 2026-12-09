# Local development

This page covers the macOS toolchain, builds, CLI debugging, Fixture setup,
and local isolation. See [Testing](testing.md) for acceptance requirements
and [Release](release.md) for publishing.

## Environment

- Apple Silicon Mac, macOS **26.6+**.
- Full Xcode **27+** with a visionOS **27+** Apple Vision Pro Simulator runtime.
- SwiftPM follows [Package.swift](../Package.swift) (currently
  `swift-tools-version: 6.4`).
- One selected booted AVP Simulator per device operation. **Mac Virtual
  Display/AirPlay cannot substitute for it.** Roamer does not control
  physical Vision Pro.

Inspect the toolchain and devices without starting, rebooting, or modifying
a Simulator:

```sh
swift --version
xcodebuild -version
xcrun simctl list devices
```

When selecting another full Xcode installation, use `DEVELOPER_DIR` for the
current command. Command Line Tools do not substitute for a missing private
Simulator runtime. The private ABI depends on the installed Xcode and Simulator
versions; read [Private APIs](private-apis.md) before upgrading.

## Build and run

From the repository root:

```sh
swift build
swift test
swift build -c release
.build/release/roamer --version
.build/release/roamer --help
.build/release/roamer observe --help
.build/release/roamer audio capture --help
```

SwiftPM produces `.build/release/roamer`. The executable's help is the
command reference, maintained in
[`CLICommand.swift`](../Sources/RoamerCLI/CLICommand.swift).
All help paths and version work even without a usable Xcode installation.
With no booted Simulator, device-dependent commands fail explicitly.
Do not seize foreground UI to verify them.

See the [README](../README.md#install) for Homebrew installation and
[XCUITest integration](features/automation.md) for a consumer test setup.
Do not introduce a Makefile, second CLI backend, or App packaging project for it.

## Fixture and real execution

The [Simulator Fixture](../Tests/SimulatorFixture/README.md) is an independent
visionOS App and oracle for actual input and output. Its README owns preparation
commands and page-level operations; [Testing](testing.md) owns when to run it,
what to cover, and acceptance.

Before real acceptance, select the intended Simulator and a target App that may
be interrupted. Pin the same `--device` and optional `--device-set` across all
commands. Use a new, task-owned `.build/acceptance/<run-id>/` directory.
Commands may activate or terminate an App inside the Simulator or reboot the
whole Simulator; do not perform these operations on an existing user session
without authorization. Clean up only the Fixture, helpers, debugger, evidence,
and native state owned by the current task.

## Diagnose failures

1. Establish the trigger using command syntax, errors, and device/PID binding.
   Identify which boundary failed.
2. Run `rtk codegraph sync`, then
   `rtk codegraph explore "<symbol or question>"` or
   `rtk codegraph node <symbol or file>` to locate actual calls and common
   owners. Read source and tests for paths outside the index.
3. For private runtime changes, use isolated probes and current platform
   evidence. Do not experiment, retry obsolete values, or fall back to host
   interaction in production paths.
4. For reproducible defects, establish a failing case with the real
   preconditions, fix the root cause, run all affected verification, and
   confirm the outcome in the actual target App.

Do not commit temporary research data, native logs, or screenshots containing
private directory information. Preserve existing Feature plans and evidence
in their original context. If the documentation disagrees with the real build,
correct the evidence and documentation rather than creating another script.
