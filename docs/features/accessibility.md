# Accessibility and observation

Owns ordinary `observe`, `wait`, and `press`, including their
[Swift test API](automation.md#spatial-input-and-scene-inspection) equivalents.
See [Debug overlay](debug-overlay.md) for the `observe --debug` overlay contract.

## Invariants

- `observe` binds to the current target PID. The screenshot and AX tree
  **are not an atomic frame**. Keep AX failures as `failed` or `unavailable`,
  not an empty node list.
- `wait` uses one absolute deadline covering device, process, and AX
  requests. Succeed only when AX is actually readable for the **same running instance**.
- `press` uses a node ID containing the PID. Reject stale nodes after restart
  or instance replacement. Native Press ACK does not establish the business outcome.
- `nativeFrame`, screenshot pixels, and scene XYZ are distinct.
  Do not convert them heuristically. Use a new output directory and do not
  fill missing evidence with cached data.

## Observation

An ordinary `observe`:

1. Binds to the target App's current PID.
2. Creates a new output directory.
3. Captures the entire Simulator screenshot.
4. Reads the native Accessibility tree for that PID.
5. Checks that the PID has not changed.
6. Publishes `observation.json`.

Keep the non-atomic relationship between screenshot and AX explicit.
Preserve native AX failures as `failed` or `unavailable`, not empty trees.
Use a new directory. On failure, retain produced evidence without substituting
old results.

## Wait and Press

- `wait` waits for readable AX on the **current running instance**.
  It does not launch the App or enable the Simulator's Accessibility service.
  The actual system service must be active. A real XCUITest session activates
  automation accessibility; after it exits, native AX may become unreadable.
  Report native errors and bounded timeouts rather than an empty tree or
  changing system accessibility preferences on the user's behalf.
- One absolute timeout covers device lookup, process lookup, and AX reply.
  Default: 30 seconds; explicit range: 0.1–300 seconds.
- A PID change during the wait is an instance change, not a successful wait.
- `press` rejects node IDs belonging to an old PID.
- Native action success means the platform accepted Press, not that the App
  finished its business action. Verify with a fresh observation or App state.

## Coordinate boundary

`nativeFrame` is the original platform/window coordinate value, not screenshot
pixels or scene XYZ. Do not add scaling, offsets, or heuristic conversion here.

## When changing behavior

AX selectors, method encodings, attributes, and action types are private ABI.
Verify against the actual SDK/runtime as described in
[Private APIs](../private-apis.md), fail fast, and do not retain an old backend
as a fallback.

## Verification

Real acceptance includes cold-start `wait`, a short deadline, ordinary
`observe`, actual `press`, rejection of stale nodes after restart, and
cross-App reading in an unmodified App.

See [Testing and acceptance](../testing.md).
