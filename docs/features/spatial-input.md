# Spatial input

Owns `home`, `pose`, `crown`, `indicator`, `gaze`, `click`, `long-press`,
`double-click`, `magnify`, `rotate`, and `drag`.

## Invariants

Gesture coordinates always come from the **original PNG pixels of the latest
`roamer screenshot`**. A scaled image preview is not a coordinate source.

Persist `pose` only after successful delivery. Reboot invalidates old pose.

Every ordinary binding to the current AVP Simulator enables native XROS
**Show Gaze Target** by default. `indicator off` disables it temporarily;
the next ordinary binding enables it again.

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

Roamer reads current display geometry and head pose for this boot, projects
a gaze ray, and sends hand trajectories through Simulator HID. Actual
hit-testing depends on the target App's interactive state.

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
initial state. Confirm host focus and pointer remain unchanged.

See [Testing and acceptance](../testing.md).
