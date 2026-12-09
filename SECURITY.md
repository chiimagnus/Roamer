# Security and vulnerability reporting

This page defines Roamer's vulnerability reporting process and trust boundaries.
Review it when adding permissions, connecting physical devices, or changing
private runtime interfaces, Simulator selection, debugging, media capture,
or outputs.

## Report privately

Check the [maintainer's GitHub profile](https://github.com/chiimagnus) for an
available **private** contact channel. Do not post credentials, exploitable
private-interface details, device identifiers, screenshots, or target App data
in a public issue.

Include minimal reproduction steps, Roamer version or commit, macOS, Xcode,
visionOS Simulator environment, impact, and observed evidence. No response
deadline or encrypted email address is promised here.

Use the [bug report template](.github/ISSUE_TEMPLATE/bug_report.yml) for ordinary
non-security bugs. Public reports must not contain real private data.

## Trust and permission boundaries

- **Simulator, not Mac input:** Roamer must not drive the host pointer, keyboard,
  foreground window, or Device Hub. A macOS virtual display does not grant
  control privileges on Vision Pro.
- **Device and target identity:** Confirm exactly one booted AVP Simulator,
  its UDID, and the target PID. Reject poses, AX nodes, and debugging sessions
  from an earlier boot or App instance.
- **Test host:** Accept one same-user local socket connection in a host-owned
  private directory. Bind the selected device and running App; the endpoint
  is not a remote server or a general command-execution interface. Treat
  same-user processes and the test code as trusted. Keep captured artifacts local
  unless their owner explicitly authorizes sharing. See [XCUITest integration](docs/features/automation.md).
- **Private interfaces:** Fail on class, selector, or C/SIMD ABI mismatch.
  Do not bypass signing, entitlements, or system-service permissions, or put
  guessed addresses or fallback implementations into production.
- **Debugger and resource ownership:** Never take over an existing debugger.
  Manage only this operation's attachments, overlays, files, process taps,
  aggregates, and temporary helpers. Clean up and restore owned state on
  failure, interruption, and cancellation.
- **Inspection and media outputs:** Screenshots, AX, scenes, PCM, and video may
  contain private information. Do not upload or commit them by default, or
  spread target App data through errors and logs. New output directories need
  clear ownership; never delete unknown files.
- **Releases:** GitHub Releases and Homebrew must use artifacts of the same
  verified version. Do not commit credentials, keys, or tokens.
  See [Release](docs/release.md) for the actual publishing process.

Follow [Testing](docs/testing.md) for permission denial, target changes, resource
release, recovery, and final side effects. Simulator tests do not establish
physical Vision Pro security. See [Private APIs](docs/private-apis.md) for
more detail.
