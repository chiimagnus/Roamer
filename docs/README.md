# Roamer documentation

These guides describe current behavior and maintenance requirements.
**Roamer controls Apple Vision Pro Simulator only, not a physical Vision Pro.**
Mac Virtual Display and AirPlay are not Simulator control channels.
For first use, see the [README](../README.md) or
[Simplified Chinese README](../README.zh-CN.md). For Swift testing, follow the
[XCUITest integration guide](features/automation.md) from package setup to
test results. Command syntax is built into the installed CLI: start with
`roamer --help`, then read the relevant command's help. Use the guides from
the same source tag or revision as your executable.

Contributors start with [AGENTS.md](../AGENTS.md). English is the primary
documentation language.

If documentation conflicts with implementation, check the CLI, platform
contracts, and reproducible tests. Each detailed contract has one owner;
update the relevant page when changing behavior. The "Update when" column
identifies the maintenance trigger.

## Core guides

| Document | Owns | Update when |
| --- | --- | --- |
| [Architecture](architecture.md) | CLI, Simulator, runtime, input, persistent state, and side-effect ownership | Entry points, layering, processes, or state ownership change |
| [Standards](standards.md) | Swift, arguments, concurrency, errors, and engineering conventions | Coding conventions or platform baseline changes |
| [Testing](testing.md) | **Single definition of done**, test layers, maximum feasible coverage, isolation, and real acceptance | Test entry points, coverage, Fixture, or acceptance criteria change |
| [Development](development.md) | Toolchain, local builds, debugging, and Fixture setup | Dependencies, build process, or local requirements change |
| [Release](release.md) | CI, versions, architecture, GitHub Releases, and Homebrew | Workflows, package format, or distribution change |
| [Private APIs](private-apis.md) | Shared trust and recovery boundaries for private Xcode/Simulator interfaces | Private ABI, runtime checks, or ownership change |

## Feature guides

Each feature guide starts with a brief description followed by `## Invariants`
as its first second-level heading. Describe mechanisms, failure and recovery,
and verification rather than duplicating the executable's versioned help.
The [CLI design standard](standards.md#cli-help-and-versioned-contracts)
defines command discovery and the boundary between help, guides, and Skill.

| Document | User capability | Update when |
| --- | --- | --- |
| [XCUITest integration](features/automation.md) | Swift package setup, test launcher, scoped camera, input, AX, scene and recording | Public API, host lifecycle, version or integration changes |
| [Simulator control](features/simulator-control.md) | Select a Simulator, launch or terminate Apps, reboot, take screenshots | Device, PID, boot, or display semantics change |
| [Spatial input](features/spatial-input.md) | Gaze, gestures, head pose, handoff, Crown, gaze indicator | Projection, trajectories, camera control, or platform messages change |
| [Keyboard input](features/keyboard-input.md) | Key/type, modifiers, input mode, release | Key codes, characters, or focus semantics change |
| [Accessibility](features/accessibility.md) | Observe/wait/press, AX data, deadline | AX reading, instance identity, or output structure changes |
| [Debug overlay](features/debug-overlay.md) | Native render synchronization and restoration for observe --debug | Overlay, helper, synchronization, or restoration changes |
| [Scene capture](features/scene-capture.md) | Scene capture, entities, geometry views | LLDB, data interpretation, cleanup, or outputs change |
| [Audio and recording](features/audio-feedback.md) | Audio status/capture, recording, time synchronization | Audio source, route, recording, or output state changes |

## Testing and contributing

The [Simulator Fixture](../Tests/SimulatorFixture/README.md) guide explains
the independent test App and oracle. The [external XCUITest acceptance record](../Tests/AutomationProbe/README.md)
contains consumer reproduction and measured results. [Testing](testing.md)
owns acceptance requirements.

[Contributing](../CONTRIBUTING.md) describes the contribution process,
[Security](../SECURITY.md) owns vulnerability reporting and trust boundaries,
and [Notice](../NOTICE.md) records attribution and licenses. Issue and PR
templates collect reproduction and verification evidence. Root
[AGENTS.md](../AGENTS.md) is the single AI development entry point.
The [Roamer Skill](../skills/roamer/SKILL.md) guides agents using the CLI or
Swift test API, not agents maintaining Roamer itself.

## Maintaining documentation

1. Verify current facts using `Sources/RoamerCLI/CLI.swift`, `Package.swift`,
   tests, workflows, and actual execution. Use CodeGraph to locate call chains.
2. Identify the affected feature and shared contract owners first. Maintain
   each detailed fact in one place; index new capabilities so readers can
   find them.
3. Feature guides own invariants and failure semantics. Testing owns shared
   acceptance criteria. Contributions and PRs link those criteria and collect
   evidence rather than redefining them.
4. Current progress and stop decisions belong to the existing
   `.github/features/<slug>/`: `idea.md` for requirements, `todo.toml` for
   status, and `plan-pX.md` for implementation. Preserve historical audits
   and research in their original context, including their original language.
   Do not infer today's support from an old plan.
5. When adding, moving, merging, or removing pages, update indexes and live
   references. Check path case and heading anchors. Remove obsolete instructions
   when the old implementation is replaced.
6. Report implementation, automated tests, real Simulator acceptance, and
   release status separately. Documentation work does not grant permission
   to operate a Simulator, physical device, or release workflow.
