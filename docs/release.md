# CI and releases

This page owns versions, CI, arm64 packages, and the actual Homebrew workflow.
Update it when workflows, toolchains, or package formats change.
See [Development](development.md) for local builds and [Testing](testing.md)
for acceptance requirements.

## Supported environment and artifacts

Roamer supports **Apple Silicon, macOS 26.6+, Xcode 27+, and visionOS 27+
AVP Simulator**, not physical Vision Pro. [Package.swift](../Package.swift)
defines the minimum OS. `Sources/RoamerCLI/RoamerVersion.swift` defines the
program version.

Homebrew installs a precompiled **arm64** executable rather than compiling
source during installation. Running it still requires the local private
Xcode/Simulator runtime. There is no separate App signing/notarization process
or Intel distribution channel; do not invent a certificate workflow.

The CLI archive contains only `roamer` and `LICENSE`, which Homebrew installs.
Progressive command help is compiled into the executable, so every installed
binary carries its own versioned command reference without needing a separate
manual, network access or Xcode. Full user guides and Swift API source live in
the matching repository tag. Do not bundle contributor docs or duplicate
the executable's help in separate packaged files.

Since v0.4.0, the same repository tag versions the `RoamerAutomation`
SwiftPM product and its matching macOS CLI. Xcode resolves the source
package directly from the repository; no separate SDK archive or registry
publication is needed. Verify remote tag resolution and import in a
consumer, in addition to the executable release. Local fixed-revision
verification is not remote package availability. See the
[XCUITest integration guide](features/automation.md) for setup.

## CI

[ci.yml](../.github/workflows/ci.yml) runs on pushes to `main` and PRs targeting
`main`. It currently uses the `xcode-27` runner for Swift tests, arm64 release
builds, binary architecture, minimum macOS version, and CLI version checks.
**Documentation-only changes are not filtered out by the workflow.**

CI does not launch a real AVP Simulator Fixture or verify spatial input, focus,
A/V content, or physical devices. Contributors must still perform affected
real acceptance according to [Testing](testing.md).
When CI changes, check the actual triggers, commands, and runner instead of
maintaining another command list here.

## Publish a release

1. Update `RoamerVersion.current` for the approved release scope, merge into
   `main`, and confirm that commit's CI push run passed.
2. With authorization, create and push a matching `vMAJOR.MINOR.PATCH` tag.
   Do not move a published tag.
3. [release.yml](../.github/workflows/release.yml) verifies the tag and version,
   that the commit belongs to `main`, that its CI passed, and that a release
   does not already exist. It then runs tests and the arm64 build.
4. Package the single `roamer-macos-arm64.tar.gz` containing `roamer` and
   `LICENSE`. Attest the artifact and create the GitHub Release.
5. The [Homebrew tap](https://github.com/chiimagnus/homebrew-tap) updater uses
   the official attachment and verifies its SHA-256. It runs every six hours
   or on manual dispatch; a new Release is not proof that Homebrew is updated.

Verify source/tag, CI, attachment, attestation, Homebrew formula, and user
installation separately. On the extracted and installed binary, check
`--version`, `--help`, and the advertised leaf help (including `test --help`);
help must work without a usable Xcode installation. Its versioned guide links
must point to the published tag. **A successful local build is not a published
GitHub Release or an updated Homebrew tap.** Keep historical `v0.1.0`.
Documentation changes do not authorize a release.

See the [README](../README.md#install) for installation.
