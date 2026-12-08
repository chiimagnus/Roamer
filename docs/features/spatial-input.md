# Spatial input

Owns `home`, `pose`, `crown`, `indicator`, `gaze`, `click`, `long-press`,
`double-click`, `magnify`, `rotate`, and `drag`.

## Invariants

Gesture coordinates always come from the **original PNG pixels of the latest
`roamer screenshot`**. A scaled image preview is not a coordinate source.

Persist `pose` only after successful delivery. Reboot invalidates old pose.
The stored pose is the last successfully delivered Roamer pose for this boot,
not a live readback of Device Hub's camera. Manual camera changes can make it
stale.

Valid gaze, gesture and pose operations enable native XROS **Show Gaze Target**
before sending their input. `indicator on|off` explicitly controls visibility.
Read-only queries, recording, and other commands do not change visibility.
Visibility is not input ownership or a handoff protocol.

- Screenshot pixels, Accessibility `nativeFrame`, and scene reference space
  are three distinct coordinate systems. Never translate using fixed scales,
  offsets, or guessed values.
- visionOS performs final hit-testing. Roamer cannot select depth to click
  through a foreground window.
- Validate finite gesture duration, scale, rotation, and bounds before
  private ABI calls.
- If an input sequence fails, first release pressed/pinched state, then
  report the original error.
- Do not add host pointer movement, window activation, fixed macOS screen
  coordinates, or recorded-playback fallbacks.
- `RoamerPrivateABI` owns ABI boundaries, not gesture strategy, argument
  rules, or state.

## Mechanism and recovery

Roamer reads current display geometry and its stored head pose for this boot,
projects a gaze ray, and sends hand trajectories through Simulator HID. Actual
hit-testing depends on the target App's interactive state. Xcode's native
mouse input uses its own `PalomaSimController` state; Roamer sends HID messages
outside that host controller. Synchronization across manual camera changes
and CLI pose changes has not been verified. Do not treat indicator visibility,
IPC delivery, or the stored pose as proof of a correct manual handoff.

On abnormal exit, attempt to release the pressed/pinched state owned by this
run. Report both the original operation error and any cleanup failure.
Do not swallow failures or replay input automatically.

## When changing behavior

After changes to projection, head pose, trajectory sampling, or message
layout, verify that the target App actually receives the intended gestures.
A successful function return is not sufficient.

Reuse the existing gaze, trajectory, and HID path for new gestures.
Extend the ABI only when the platform message itself is different.

## Verification

Verify actual click/drag/magnify/rotate callbacks, visual changes after pose,
actual Crown changes in a progressive immersive space and restoration to the
initial state. Confirm host focus and pointer remain unchanged. Verify the
native gaze target and actual click target agree when switching between CLI
and manual mouse control, including nonzero translation and rotation, after
an interrupted gesture, and after manual camera movement. Check that status,
screenshot, observe, audio and recording preserve indicator visibility.

See [Testing and acceptance](../testing.md).
