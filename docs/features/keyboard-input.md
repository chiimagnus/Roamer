# Keyboard input

Owns `key` and `type`. The `key` command sends verified HID usages and
chords. The `type` command maps a limited character set to keystrokes after
confirming that the visionOS input mode is supported.

## Invariants

- Both commands use Simulator HID, not macOS keyboard events.
- Keystrokes go to the current Simulator input focus. AX readiness or an
  App's first-responder state does not prove that it receives Simulator keys.
- Modifiers require complete down/up pairs. Release them on failure.
- `type` supports the verified visionOS English (US) input mode only.
  Roamer does not switch input modes automatically.
- Do not fall back to paste, clipboard injection, or the host IME.
- Xcode 27 AVP Simulator does not currently support the Command modifier
  through Roamer. Do not add support based only on the HID table.

## Mechanism and recovery

`KeyboardChord` parses chords. `KeyboardTextPlan` limits characters to
representable input. `SimulatorHIDController` sends keys and modifiers
inside the Simulator. Before sending text, check the actual input mode
without changing the user's keyboard settings.

On interruption or failure, release modifiers and keys already held.
CLI `ok` does not prove the foreground App received text; use an independent
keyboard oracle.

## When changing behavior

Verify USB HID usages and modifiers before adding keys or characters,
then update parser and planning tests. An encodable character does not
prove the Simulator produces the intended text.

Input-mode checks reject unverified `type` operations; they do not change
the user's settings.

## Verification

Use the Fixture's **Key events** and **Raw key codes** pages to verify down/up,
`modifierFlags`, and final text.

See [Testing and acceptance](../testing.md).
