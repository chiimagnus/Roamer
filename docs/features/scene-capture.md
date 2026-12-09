# Scene capture and geometry views

Owns `scene`: briefly attach to the target App, read Apple's native spatial
scene debug representation, decode entity hierarchy, transforms, and
model-local bounds, then detach and publish JSON, the original plist, a real
screenshot, and geometry debug views. The
[Swift test API](automation.md#spatial-input-and-scene-inspection) uses this same capture.

## Invariants

- Never take over another debugger or proceed with a stopped/zombie target.
  Detach this invocation's debugger and confirm actual recovery.
- Data must come from this invocation's native Apple scene capture, not
  a stale plist, Fixture, or previous result.
- Local transforms, composed reference transforms, model-local bounds,
  and screenshot coordinates are distinct. Do not merge coordinate systems
  across scenes automatically.
- Delete only `.reality` assets proven to have been created by this capture
  and whose normalized paths are inside the target temporary directory.
  If ownership is unknown, report failure and retain them.
- Expose timeout, interruption, detach failure, and cleanup failure.
  CLI success must not conceal leftover external state.

## Capture sequence

1. Bind to the current PID and confirm that it is neither traced nor stopped.
2. Create a new output directory.
3. Establish an owned LLDB attachment.
4. Invoke the verified native Apple view-debugger capture ABI. Use uniquely
   scoped expression identifiers to avoid collisions with target symbols.
   The complete native scene expression has a 30-second budget within the
   60-second debugger watchdog; larger consumer scenes may take longer than
   the small Fixture. Report actual execution time on expression failure.
5. Retrieve the actual native capture.
6. Detach and confirm the target resumes in an untraced running state.
7. Clean only temporary `.reality` assets proven to belong to this capture.
8. Decode entities, capture the screenshot, and generate geometry views.
9. Recheck the PID before publishing `scene.json`.

## Data semantics

- `localTransformColumns` is the entity-local transform.
  `referenceTransformColumns` composes the parent chain into the scene's
  reference transform, including platform-created ancestor transforms.
  That native reference is not necessarily the App's world or content root.
- `localModelBounds` comes only from the entity's own
  `ModelComponent.mesh.bounds`, not aggregate subtree bounds or collision shape.
- Each native scene has its own reference space; multiple scenes are not
  automatically merged.
- Entity IDs are not guaranteed stable across App restarts.
- Native capture, the subsequent screenshot, and four geometry views are
  not the same frame or a common viewer-camera coordinate system.
- Geometry views are debugging illustrations, not sources of click coordinates.

## Safety boundaries

Reject existing debuggers and traced, stopped, or zombie targets.
Expose timeout, interruption, detach, and cleanup failures.
Delete only capture-created `.reality` files within the normalized target
temporary directory; retain unknown assets and report the error.
Fail fast on invalid native data version, bundle ID, hierarchy, transforms,
quaternions, or bounds. Do not substitute old plists, Fixture oracles,
or previous successful captures.

## Verification

Compare production `scene.json` with the independent `spatial.json` oracle.
Verify raw-to-published parent composition including platform ancestors,
then compare Fixture geometry in its declared content-root reference space.
Do not assume that the two origins coincide. Verify zero-thickness planes, model-local bounds, changed
entities, a new session after reopening, the index, and four geometry views.

See [Testing and acceptance](../testing.md).
