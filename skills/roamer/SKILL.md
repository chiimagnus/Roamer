---
name: roamer
description: Operate, inspect, and validate visionOS apps in Apple Vision Pro Simulator using Roamer CLI or its Swift XCUITest API.
---

# Roamer

Choose the path according to the task:

- Interactive development, one-off inspection and debugging: use the selected
  `roamer` executable's advertised `--help`. Do not probe unadvertised options.
  See [installation](https://github.com/chiimagnus/Roamer#install) if needed.
- Repeatable native UI tests: link `RoamerAutomation` only to the UI test
  target and use the matching CLI's `test` command to manage the host and
  Xcode run. Read `roamer test --help` when advertised, then the matching
  release tag's `docs/features/automation.md` and public Swift declarations
  in the [Roamer repository](https://github.com/chiimagnus/Roamer). For a
  source build, use its checkout. Older releases may only support the CLI;
  check availability. Custom runners may use `test-session` directly.
  Check both test results and host recovery; do not issue separate CLI input
  while a test scope owns it or add test controls to the production App.

For either path:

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
  Follow the selected interface's output, state, and lifecycle contracts.
- Prefer the native viewpoint unless the task requires a camera change.
  After an automation sequence that overrides the camera, restore native
  control on the same device using the scope's handoff or the advertised CLI
  recovery command, including after recoverable failures. Recover only owned state.
  Preserve the gaze indicator; do not move the host pointer to simulate recovery.
- Verify actual app behavior, not just command success. Inspect uncertain
  results before retrying. Keep useful evidence and manage only resources
  owned by the current task.

Use Xcode and `simctl` for native builds, installation, and test execution.
