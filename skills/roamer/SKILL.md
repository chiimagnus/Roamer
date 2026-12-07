---
name: roamer
description: Operate, inspect, and validate visionOS apps in Apple Vision Pro Simulator using Roamer CLI. Use for actual Simulator interaction and evidence collection, not physical headset control or macOS desktop automation.
---

# Roamer

Use `roamer` for Simulator interaction and feedback. Use Xcode and `simctl`
for native builds, installation, and test execution, not host UI automation.

## Establish the target

- Resolve the executable with `command -v roamer` and read its `--help`.
  Use `--version` when reporting the build. Installed and development builds
  can have different capabilities even with the same version number.
  If missing, follow the [installation guide](https://github.com/chiimagnus/Roamer#install).
- Require exactly one booted Apple Vision Pro Simulator. Use
  `xcrun simctl list devices booted -j` for read-only inventory.
  Ordinary Roamer device binding, including status and screenshots, may enable
  the native gaze indicator; `indicator off` is temporary.
  Do not select an ambiguous target or reboot to resolve ambiguity.
- Confirm the target bundle ID and running instance. Use `launch` when needed,
  then `wait` for Accessibility readiness. `wait` does not launch the app.
  AX readiness does not establish keyboard focus.

## Observe, act, verify

- Use a fresh evidence parent directory, for example `out=$(mktemp -d)`.
  Output-directory commands require a new child path whose parent exists.
  For static inspection use `roamer screenshot "$out/frame.png"`.
  For app semantics use `roamer observe "$bundle" "$out/before"` with the
  confirmed bundle ID. Read the resulting manifest and referenced screenshot.
- Treat AX failure or unavailability as unknown, not an empty interface.
  Inspect actual attribute errors and supported actions. AX and screenshot
  are not an atomic snapshot; screenshots cover the Simulator display.
- Prefer `press` for nodes supporting native Press. Use a fresh node ID from
  the same running instance. For spatial gestures, use original pixels from
  the latest screenshot, not a scaled preview, AX `nativeFrame`, or scene
  coordinates. Refresh after pose or layout changes. Foreground occlusion
  and hit testing are determined by visionOS.
- Confirm the receiving field before keyboard input. Follow the actual
  help for supported characters and modifiers. Do not switch input modes
  automatically or substitute host typing or paste.
- Verify the requested outcome with a new observation, screenshot, or actual
  app state. Command success alone is not evidence of the app's response.
  Inspect uncertain or partial outcomes before retrying non-idempotent input.

## Choose additional feedback only when needed

- Use `observe --debug` for native axes and bounds; check that the temporary
  overlay is restored. Use `scene` for entity hierarchy, transforms, and model
  bounds. It temporarily attaches to and pauses the app; do not take over an
  existing debugger. Verify detachment and app recovery. Scene reference
  spaces are separate, model bounds are not collision shapes or subtree bounds,
  and scene capture and screenshot are not the same frame.
- Use screenshots for static visual results, audio capture for sound, and
  recording for motion or A/V timing. For capture or recording, read
  [Recording and audio](references/recording.md). Use actual test results or
  measurements for numerical correctness and performance.

Keep useful evidence in the task-owned output directory. Do not overwrite old
results, upload private captures by default, or terminate resources belonging
to another session. Diagnose unsupported capabilities instead of falling back
to host pointer, keyboard, or Device Hub interaction.

For detailed output contracts, use the repository's
[feature guides](https://github.com/chiimagnus/Roamer/blob/main/docs/README.md).
When maintaining Roamer itself, follow its repository `AGENTS.md`.
