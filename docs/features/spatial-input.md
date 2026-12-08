# Spatial input

Owns `home`, `pose`, `handoff`, `crown`, `indicator`, `gaze`, `click`, `long-press`,
`double-click`, `magnify`, `rotate`, and `drag`.

## Invariants

Gesture coordinates always come from the **original PNG pixels of the latest
`roamer screenshot`** of the same selected device. A scaled image preview is
not a coordinate source. Pin the device and set for the whole sequence,
including `handoff`.

Use the last native camera pose published by Device Hub unless a confirmed
Roamer pose override is active for this boot and that native pose remains
unchanged. Mark delivery uncertain before sending a pose; only commit the
override after successful delivery and native-reference verification.
A changed boot or a newly published native pose invalidates the old override.
Legacy or uncertain state requires explicit recovery (`handoff` or a new pose).
Serialize Roamer input sequences, Crown/indicator writes, and reboot per
device. Resolve geometry and pose inside the input lock and check the boot
before and after input. Do not operate the manual camera concurrently.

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

Roamer reads current display geometry and resolves the effective head pose
before projecting gaze rays and sending hand trajectories through Simulator HID.
Build gaze and both hands from the same effective head pose at the shared
collection-message boundary. Transform hand positions with rotation and
translation, hand orientations with rotation, and gaze directions with rotation
only. This also applies to release messages after failures and interruption.
Xcode's native `PalomaSimController` publishes its camera both to Simulator HID
and to the virtual headset remote service. The remote `getPose:` reads the
native-published reference; it is not a readback of Roamer's separate HID
override. The native camera is not overwritten by Roamer.

Ordinary gaze and gestures at the native camera do not create a pose
override, so they do not need a separate handoff. Only use `pose` when the
viewpoint must change.

The native UI's `PalomaSimConfiguration.setPose` updates its in-process
`PalomaSimController`. The separately accessible virtual-headset remote
service's `setPose:` publishes a guest-side reference and is not that
controller setter. No cross-process camera setter or callback has been
verified that updates the host controller from Roamer. Isolated Simulator
experiments confirmed that writing the remote service as well as HID does
not correct the offset of an unchanged native-reference gaze ray. Do not
add host injection, pointer monitoring, timed resets, or a second session
protocol to simulate shared ownership.

After a Roamer pose override, run `roamer handoff` before returning control
to the user. This sends the native-published pose
through HID, clears Roamer's override, and preserves the gaze indicator.
The view may return to its previous manual position. The next native mouse
movement supplies the user's gaze. `roamer handoff --dry-run` reads the native
target as JSON without changing input or state. Individual CLI invocations
cannot infer the end of a multi-command automation sequence.
The lock only coordinates updated Roamer processes, not Device Hub.
Do not equate HID delivery with a verified manual handoff; actual alignment
still requires real Simulator acceptance. The manual A/B test on visionOS
27.2 confirmed an offset after a Roamer pose override and exact mouse/gaze
alignment after restoring the native pose; it did not establish shared
camera ownership or automatic takeover after an override.

On input failure, SIGINT, or SIGTERM, stop the remaining sequence and attempt
to release only the pressed/pinched state owned by this run. Wait for an
in-flight HID completion (or its deadline) before releasing. A short pose
transaction finishes recording its delivery outcome before reporting an
interruption; a nonzero exit does not mean no effect occurred.
Report both the original operation error and any cleanup failure.
SIGKILL and process crashes cannot run cooperative cleanup.
Do not swallow failures or replay input automatically.

## When changing behavior

After changes to projection, head pose, trajectory sampling, or message
layout, verify that the target App actually receives the intended gestures.
A successful function return is not sufficient.

Reuse the existing gaze, trajectory, and HID path for new gestures.
Extend the ABI only when the platform message itself is different.

## Verification

Verify actual click/drag/magnify/rotate callbacks (including drag direction
and gesture values after translated and rotated head poses), visual changes after pose,
actual Crown changes in a progressive immersive space and restoration to the
initial state. Confirm host focus and pointer remain unchanged. Verify the
native gaze target and actual click target agree when switching between CLI
and manual mouse control, including nonzero translation and rotation, after
an interrupted gesture, and after manual camera movement. Check that status,
screenshot, observe, audio and recording preserve indicator visibility.

See [Testing and acceptance](../testing.md).
