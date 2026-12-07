# Native debug overlays

Owns `observe --debug`: temporarily enable platform XYZ axes and bounds for
the target bundle, capture after real render/display synchronization,
then restore the original state.

## Invariants

- The target PID must still be running and not traced by another debugger.
  Reject concurrent Roamer debug sessions before changing state.
- Platform XYZ/bounds must **actually appear** after setter invocation,
  GPU completion, and a subsequent displayed frame. Sleeps, ACKs, or
  pixel changes cannot establish that sequence.
- Original state is the sole basis for restoration. On completion, failure,
  or interruption, restore only options enabled by this invocation.
  Preserve options already enabled.
- The helper belongs to this invocation; do not install it or leave a
  background service. Expose restoration failures.

## Synchronization chain

Preserve this order:

1. Bind the target PID; reject traced or suspended instances.
2. Acquire the exclusive Roamer debug session.
3. Compile a temporary helper.
4. Recheck PID and target state.
5. Read original axis/bounds values; enable only disabled options.
6. Wait for post-camera GPU completion.
7. Wait for a subsequent `SimScreen.frame`.
8. Capture the screenshot.
9. Stop the helper and restore only changes from this run.
10. Confirm restoration through the same type of GPU and display fence.

## Failure and recovery

- An IOSurface seed or manual confirmation does not replace a real GPU
  and display fence.
- Do not connect to entitlement-protected rendered-content services.
- The compiled helper belongs to this invocation, not a shared asset or a
  persistent component of the target App.
- Restore the actual pre-call state; do not pretend restoration means
  always turning everything off or on.
- After a capture-body error, helper failure, or user interruption, still
  attempt restoration of owned changes and expose restoration failures.

## When changing behavior

This module spans RealitySimulation and SimulatorKit. Any synchronization
simplification must still establish **render completion after the setter,
followed by a displayed frame**. A helper reply or successful return is
not sufficient.

## Verification

Verify that XYZ axes and bounds are visible in a real screenshot. Cover
normal execution, repetition, screenshot failure, and concurrent sessions.
Restore only owned changes in each case and confirm macOS focus is unchanged.

See [Testing and acceptance](../testing.md).
