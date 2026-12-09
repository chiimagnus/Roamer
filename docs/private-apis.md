# Private API boundaries

Roamer uses private Xcode, CoreSimulator, SimulatorKit, and RealitySimulation
interfaces. This page owns shared cross-feature rules; the feature guides
own their specific behavior.

## Shared rules

- **Verified interfaces only:** Fail explicitly when classes, selectors,
  method encodings, layouts, or private messages do not match the current
  verified runtime. Never guess calls.
- **No silent fallback:** Do not substitute Device Hub, macOS pointer or
  keyboard input, fixed sleeps, pixel changes, old caches, Fixture data,
  or a previous successful result.
- **Own the state you change:** Confirm ownership before modifying platform
  state. Restore only changes made by the current operation on completion,
  failure, or interruption.
- **Expose external side effects:** Do not swallow detach, restoration,
  cleanup, timeout, or subprocess termination failures.
- **No host interaction:** Do not activate Simulator, move the host pointer,
  or steal focus for convenience.
- **No parallel prototypes:** Remove experimental probes after a production
  replacement. Keep one owner of the production path.

## Feature ownership

- [Simulator lifecycle](features/simulator-control.md): CoreSimulator,
  `simctl`, PID, screenshots, and boot generation.
- [Spatial input](features/spatial-input.md): Simulator HID, Paloma/Indigo
  messages, and `RoamerPrivateABI`.
- [Keyboard input](features/keyboard-input.md): HID usage, modifiers, and input mode.
- [Accessibility](features/accessibility.md): AXPTranslator, deadlines,
  and node/PID binding.
- [Debug overlay](features/debug-overlay.md): RealitySimulation, SimulatorKit,
  render/display fences, and restoration.
- [Scene capture](features/scene-capture.md): LLDB, view-debugger, native scene
  data, and temporary asset ownership.
- [Audio and recording](features/audio-feedback.md): CoreSimulator HostRoute,
  audio capture, and recording.

Keep feature-specific details in these guides. The [XCUITest host](features/automation.md)
uses the same native paths; the Swift client does not invoke private interfaces.

## Runtime and ABI

`Sources/RoamerCore/Runtime` owns private platform bindings and side effects
that cannot live in stable product layers. Simulator/Input continue to own
command semantics.

`Sources/RoamerPrivateABI` exists only for C function pointer and SIMD ABI
boundaries Swift cannot safely express. Do not move Objective-C runtime,
argument validation, or recovery policy into the C layer.

## Xcode and Simulator updates

When private interfaces change:

1. Establish the new behavior with an isolated probe or existing Feature evidence.
2. Add fail-fast checks for the new classes, selectors, encodings, or data versions.
3. Update the minimal relevant unit tests.
4. Verify actual Simulator behavior according to the corresponding feature guide.
5. For cross-App capabilities, repeat verification in an unmodified App.
6. Remove prototypes and fallbacks replaced by the production implementation.
7. Update only the long-lived documentation that actually changed.

Keep exploratory addresses, symbol dumps, experimental logs, commit SHAs,
and transient Xcode bugs in `.github/features/**`, not the core guides.
