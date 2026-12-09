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

The source package also exports `RoamerAutomation` for test targets.
After a release containing that product, consumers can pin the matching
source tag and use its host executable. Before publication, a consumer may
resolve an immutable commit from a local Git repository and build its host
from the same commit. The [consumer acceptance record](../Tests/AutomationProbe/README.md)
includes the actual fixed-revision XCUITest workflow. Do not claim the library
is available in a release until its tag actually contains the product.
See [programmable automation](features/automation.md).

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
installation separately. **A successful local build is not a published GitHub
Release or an updated Homebrew tap.** Keep historical `v0.1.0`.
Documentation changes do not authorize a release.

See the [README](../README.md#install) for installation.
