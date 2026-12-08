# Simulator lifecycle and screenshots

Owns `status`, `screenshot`, `launch`, `terminate`, and `reboot`.

## Invariants

- Require **exactly one** booted Apple Vision Pro Simulator. Fail explicitly
  if none or multiple are available; do not guess the device.
- `launch` establishes process launch, not UI or Accessibility readiness.
  Use `wait` when AX is needed.
- `screenshot` uses `simctl io <udid> screenshot` to capture the entire
  Simulator display, not an App-only image.
- Reboot invalidates old head pose. State is scoped to the Simulator boot
  identifier, and a new boot uses the native-published camera pose.
- Subprocess deadlines must cover both process exit and stdout/stderr drain;
  descendants holding pipes must not cause indefinite waits.
- Do not activate Simulator.app, Device Hub, or host UI to control devices.

## Mechanism and recovery

`SimulatorService.bootedAVP()` reads the booted list from `simctl` and
filters for the AVP Simulator type. Device UDID and target App PID are distinct
identities. `SimulatorStateStore` binds head pose to the UDID and boot
identifier; never reuse an earlier generation's state.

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
and usable screenshots. Confirm the UDID stays the same while boot identity
changes and old pose is rejected. Check that macOS foreground focus and pointer
are unchanged before and after Roamer operations.

See [Testing and acceptance](../testing.md).
