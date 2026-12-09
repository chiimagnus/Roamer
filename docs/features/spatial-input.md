# Spatial input

Owns `home`, `pose`, `handoff`, `crown`, `indicator`, `gaze`, `click`, `long-press`,
`double-click`, `magnify`, `rotate`, and `drag`.

## Invariants

Gesture coordinates always come from the **original PNG pixels of the latest
Simulator screenshot** of the same selected device (CLI or Swift capture).
A scaled image preview is not a coordinate source. Pin the device and set for the whole sequence,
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

Valid CLI gaze, gesture and pose operations enable native XROS **Show Gaze Target**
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

## Camera control and handoff

Keep camera changes explicit. Gaze and gestures at the native viewpoint do not
create an override. Use `pose` only when the viewpoint must change, then
`handoff` at the end of the automation sequence, including recoverable failures.

`handoff` sends the last native-published pose through HID, clears Roamer's
override and preserves the gaze indicator. The view may return to the manual
position; the next native mouse movement supplies the user's gaze.
`handoff --dry-run` reports the native target without changing state.
A CLI invocation cannot know when a multi-command sequence ends.
The per-device lock coordinates Roamer processes, not Device Hub.

**Decision (2026-12-09): retain explicit handoff.** The `screenshot --pose`
prototype (temporary viewpoint followed by automatic camera restoration)
was tested and rejected. It leaves the camera states separate, and the
captured pixels no longer describe the restored viewpoint.
Keep screenshots observational; do not reintroduce the option, per-command
camera resets, or implicit CLI session state. The separate, explicit
[XCUITest scope](automation.md) uses the same pose and handoff transaction,
keeps screenshots observational, and preserves indicator visibility.

The native UI's `PalomaSimConfiguration.setPose` updates its in-process
`PalomaSimController`. The remote service's `setPose:` is a different setter.
Isolated experiments confirmed that writing both remote and HID poses does
not correct an unchanged native-reference gaze ray. No reliable external
interface to update the native controller has been verified.
Reconsider explicit handoff only if a shared native camera state can be
verified with actual mouse/gaze/click alignment, without host injection,
pointer monitoring or timed resets.

A manual A/B test on visionOS 27.2 confirmed mouse/gaze alignment after
handoff, not shared camera ownership or automatic takeover.

## Input failure and recovery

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

Verify actual gesture callbacks, including drag direction and gesture values
under translated and rotated head poses. Verify pose changes visually.
Require actual Crown changes and restoration in a progressive immersive
space; the 27.2 retest did not establish a reversible mapping (the native
getter was nonmonotonic and opposite deltas did not restore the initial value).

Verify manual gaze/click alignment after handoff, including nonzero poses,
interrupted gestures and native camera movement. Confirm host focus and
pointer remain unchanged. Status, screenshot, observe, audio and recording
must preserve indicator visibility.

See [Testing and acceptance](../testing.md).
