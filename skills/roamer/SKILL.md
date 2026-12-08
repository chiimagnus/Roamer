---
name: roamer
description: Operate, inspect, and validate visionOS apps in Apple Vision Pro Simulator with Roamer CLI.
---

# Roamer

Use the selected `roamer` executable's `--help` as the source of truth.
Follow its advertised command paths and read their help before using them.
Do not probe unadvertised help flags on older executable versions.
If the CLI is missing, see the [installation guide](https://github.com/chiimagnus/Roamer#install).

- Confirm the intended Simulator and app. Use the advertised inventory and
  device-selection capabilities; pin the same device and device set throughout
  an automation sequence. `xcrun simctl list devices -j` is read-only inventory.
  Never guess a device or substitute host pointer/keyboard automation or
  physical headset control for Simulator operations.
- Observe, act, and verify. Prefer supported Accessibility actions; use fresh
  original screenshot pixels for spatial gestures, never scaled previews or
  unrelated coordinate spaces.
- Choose evidence according to the result: screenshots for static appearance,
  recordings for motion or A/V timing, actual measurements for performance.
  Follow the installed command's output, state, and lifecycle contracts.
- Prefer the native viewpoint unless the task requires a camera change.
  After an automation sequence that overrides the camera, restore native
  control on the same device using the advertised recovery command
  (`handoff` when available), including after recoverable failures.
  Preserve the gaze indicator; do not move the host pointer to simulate recovery.
- Verify actual app behavior, not just command success. Inspect uncertain
  results before retrying. Keep useful evidence and manage only resources
  owned by the current task.

Use Xcode and `simctl` for native builds, installation, and test execution.
