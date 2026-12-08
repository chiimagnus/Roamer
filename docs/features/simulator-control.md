# Simulator lifecycle and screenshots

Owns `devices`, `status`, `screenshot`, `launch`, `terminate`, and `reboot`.

## Invariants

- Bind **one booted, available, supported Apple Vision Pro Simulator per
  operation**. Global `--device <udid>` selects an exact UDID;
  `--device-set <path>` selects a CoreSimulator device set. Both precede the
  command. Without an explicit UDID require exactly one eligible device in
  that set. Never fall back to a different device.
- `devices` is read-only inventory, including unavailable and shutdown AVPs.
  `isSupported` describes the runtime version requirement, not successful
  verification of every private API.
- `launch` establishes process launch, not UI or Accessibility readiness.
  Use `wait` when AX is needed.
- `screenshot` uses `simctl io <udid> screenshot` to capture the entire
  Simulator display, not an App-only image. The default output PNG is
  device-specific; use distinct explicit paths to preserve successive captures.
  Capture leaves camera pose and gaze indicator visibility unchanged.
  See [camera control and handoff](spatial-input.md#camera-control-and-handoff).
- Reboot invalidates old head pose. State is scoped to the Simulator boot
  identifier, and a new boot uses the native-published camera pose.
- Subprocess deadlines must cover both process exit and stdout/stderr drain;
  descendants holding pipes must not cause indefinite waits.
- Do not activate Simulator.app, Device Hub, or host UI to control devices.

## Mechanism and recovery

`SimulatorService.bootedAVP()` selects from the same inventory as `devices`.
The bound `SimulatorDevice` carries the set, exact UDID, canonical data path,
and initial boot generation into subprocess and native paths. Device UDID,
boot identity, and target App PID are distinct. The state store and input/debug
locks use the selected device's namespace. Check the original boot before
and after operations; this detects replacement, not an atomic exclusion of
external Simulator lifecycle changes. Reboot intentionally establishes a new
boot and clears only the selected device's pose override.

Launch, reboot, and screenshot ultimately call `simctl`. Expose subprocess
timeout, interruption, and failure. Do not switch devices automatically.
A file's existence does not establish that a screenshot can be decoded.

## When changing behavior

Device selection, PID binding, display geometry, and screenshot semantics
are shared by several capabilities. Also review spatial input, Accessibility,
debug overlays, and scene capture.

Persist device-level state only if it must survive invocations.
Do not put operation-local state into `SimulatorStateStore`.

## Verification

In addition to basic tests, verify real device discovery, launch/terminate/reboot,
and usable screenshots. Test zero, one, and multiple eligible devices, invalid
UDIDs, custom sets and concurrent independent input/capture. Confirm the UDID
stays the same while boot identity
changes and old pose is rejected. Check that macOS foreground focus and pointer
are unchanged before and after Roamer operations.

See [Testing and acceptance](../testing.md).
