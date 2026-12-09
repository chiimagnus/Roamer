# Notice and attribution

Roamer is licensed under the [GNU Affero General Public License v3.0](LICENSE).
This page records documentation references and dependency boundaries. It does
not replace the LICENSE or constitute a comprehensive third-party license audit.
Update it when introducing dependencies, source material, copied assets, or
changes to the documentation structure.

## Documentation references

The documentation responsibilities and maintenance approach draw on Bailey's
[development guidelines](https://github.com/chiimagnus/Bailey/blob/main/AGENTS.md)
and [documentation index](https://github.com/chiimagnus/Bailey/blob/main/docs/README.md).
That organization is based on a
[pinned revision of Tinycast](https://github.com/abue-ammar/tinycast/tree/808f2d8792474fac3608217c6e14708e947182fd/docs).

Roamer adopts a concise development entry point, focused core documents,
feature-page invariants, one testing standard, and a contribution workflow
linked to PR evidence. The content is written for Roamer's SwiftPM project,
private Simulator runtime, independent Fixture, and actual outputs. It does
not inherit Bailey's app identity, MVVM, signing, or SSH conventions, nor
Tinycast's product behavior or license.

## Project and runtime

[Package.swift](Package.swift) currently declares only this repository's Swift
and C targets, with no third-party SwiftPM package dependencies. Roamer uses
frameworks and interfaces supplied by Apple Xcode and the operating system,
including CoreSimulator, SimulatorKit, and RealitySimulation. **Using private
interfaces does not imply Apple support or endorsement.**

Native calls, automation, and Fixture evidence may involve Apple's private
formats and internal symbols. Preserve original copyright, licenses, and
attribution when adding upstream source, assets, or generated resources.
Do not overwrite third-party license text while editing documentation.

## Test automation consumers

The `RoamerAutomation` SwiftPM product is distributed under the same
AGPL-3.0 license as this repository. Linking it only to a test target is an
architectural boundary, not a license exception. External consumers should
review the applicable license obligations for their combined test software
and distribution before adopting it. No production App dependency is needed.
