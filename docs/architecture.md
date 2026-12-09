# Architecture and ownership

Roamer exposes a macOS CLI and test-only Swift client for Xcode and CoreSimulator
runtime capabilities. Each operation controls **one explicitly bound booted AVP
Simulator**. This page owns entry points, layering, state, execution paths,
and failure boundaries.
See the [feature guides](README.md#feature-guides) for feature-specific invariants.

## Entry points and dependency direction

`Sources/RoamerCLI/main.swift` enters `CLI.run(arguments:)`. `CLI.swift` parses
commands, validates positional arguments, invokes `RoamerCore`, and prints
results. `CLICommand.swift` owns command identity, summaries, usage, and
detailed help. Root discovery, nested command resolution, and usage errors
share that definition; the execution switch is exhaustive over the same
command identities. Help and version return before Simulator operations.

The selected executable's `--help` and `<command> --help` are the authoritative
user-facing command reference. The README offers onboarding examples;
feature guides own underlying invariants and implementation details.
See the [CLI design standard](standards.md#cli-help-and-versioned-contracts).

| Owner | Responsibilities | Does not own |
| --- | --- | --- |
| `RoamerCLI` | Syntax, argument boundaries, dispatch, exit feedback, finite test host | Private Simulator protocols or state restoration |
| `RoamerAutomation` | Test-only Swift API and local typed transport | Private runtime, production App integration, or device discovery |
| `RoamerCore/Simulator` | Device/PID binding, AX, scene, audio, record, output files | CLI help or host UI automation |
| `RoamerCore/Input` | Head pose, projection, gesture and keyboard trajectories, HID | C ABI layouts or cross-boot device selection |
| `RoamerCore/Runtime` | Private Xcode/Simulator objects, native synchronization, attach, restoration | A second set of product decisions unrelated to commands |
| `RoamerPrivateABI` | C/SIMD calling boundaries Swift cannot safely express | Business arguments, user state, or fallbacks |
| `RoamerCore/Support` | Subprocesses, errors, new output directories | Unproven cross-feature shared state |

See [Package.swift](../Package.swift) for actual SwiftPM targets and dependencies.
Layers describe responsibilities, not a requirement for new protocols, factories,
or targets.

## Device identity and state

`SimulatorService` owns inventory and selection. It resolves the requested
CoreSimulator device set and exact UDID, or requires a unique eligible booted
AVP in that set when no UDID is supplied. Inventory reports availability,
boot state, and the runtime version requirement; it is not ABI certification.
The selected `SimulatorDevice` binds the device set, UDID, canonical data path,
and boot identifier. Pass it through every `simctl` and private-runtime call;
do not rediscover a different target. Native resolution checks the selected
data path, boot state, and generation. App observation and actions also bind
to the actual running PID. A successful `launch` does not imply AX readiness
for `wait`.

`SimulatorStateStore` persists confirmed Roamer pose overrides and their native
camera references, bound to the device identity and boot identifier. Without an
override, spatial input uses the native-published pose. Native camera changes
and reboot invalidate overrides; interrupted delivery requires recovery.
A per-device state namespace and lock use the UDID and canonical data directory
so custom sets and path aliases cannot cross-contaminate operations.
Default screenshot paths are also device-specific.
Device lookup has no input or indicator side effects. See
[spatial input](features/spatial-input.md) for the handoff contract.
Transient taps, debuggers, audio device objects, file handles, and helpers
belong to the current operation and are not persisted in shared state.

## From command to effect

- **Test automation:** UI test → `RoamerAutomation` → local `test-session`
  host → shared `RoamerCore`. `roamer test` owns the Xcode child, local listener
  and output root for the run under a per-device test-run lock;
  `test-session` remains a single-session entry
  for custom launchers. Each scope binds the device and App PID and owns
  the same device input lock as CLI writers. `SimulatorInputCommand` shares
  input dispatch between the CLI and host; captures and recording reuse Core.
  See [XCUITest integration](features/automation.md).
- **Device and input:** CLI → SimulatorService/Input → `simctl` or Simulator
  HID → target Simulator/App. Coordinate-based input uses original Simulator
  screenshot pixels only.
- **Observation and AX:** Device → target PID → screenshot and native AX →
  recheck PID → atomically publish the manifest. Screenshot and AX are not
  the same frame.
- **Scene and debug:** Temporarily attach to the bound instance or enable its
  platform overlays, synchronize with actual rendering/display or obtain
  native capture, then release, restore, and publish evidence.
- **Audio and recording:** Read Simulator HostRoute. CoreAudio Process Tap
  captures this operation's confirmed Simulator sources. Read the native
  framebuffer directly, sample against the host clock, scale before a single
  hardware encoding pass, and write video and PCM into one MOV in real time.
  Do not capture the macOS desktop.

See the [feature guides](README.md#feature-guides) and
[private API boundaries](private-apis.md) for actual calls, outputs, and
restoration guarantees.

## Coordinates, trust, and recovery

Screenshot pixels, AX `nativeFrame`, and scene reference spaces are
**distinct**. Do not infer conversions from fixed scales, offsets, or image
dimensions. The pointer, keyboard, and foreground focus belong to the user's
macOS session. Roamer never borrows host interaction as a Simulator fallback.

Before external side effects, confirm the target and resource ownership.
Cancellation, timeout, or partial failure may release only objects created or
changed by the current operation. Expose both operation and restoration errors.
A successful command, file, or IPC ACK does not prove the target App responded
as expected. Verify outcomes through independent Fixture or native state
evidence as described in [Testing](testing.md).

## When changing behavior

Device binding or boot identity changes affect input, AX, debug, scene, and
audio. Update tests and feature guides when output schemas or non-atomic
semantics change. For runtime/C ABI changes, read [Private APIs](private-apis.md)
and verify the affected paths on a real Simulator. Do not expand into
physical-device control just because macOS exposes an AirPlay display.
