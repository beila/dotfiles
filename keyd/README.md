# keyd — system-level key remapping

System daemon, applies at evdev level.
Not affected by GNOME keymap resets.

Split into four files:
- `common` — shared bindings included by all configs
- `default.conf` — all keyboards except Kinesis/ThinkPad, includes common
- `kinesis.conf` — Kinesis Advantage2 aliases (Mac mode) + includes common
- `thinkpad.conf` — ThinkPad laptop keyboard, Copilot key remap + includes common

See each file for detailed comments and layout diagrams.

## XMonad Key Bindings

- prog1/f21/XF86TouchpadToggle (Super tap) → Albert toggle
- prog2/f22/XF86TouchpadOn (Alt_L tap) → ghostty scratchpad 1
- prog3/f23/XF86TouchpadOff (Alt_R tap) → ghostty scratchpad 2
- Hold left or right Alt alone for 150 milliseconds to show that side's Ghostty picker. From an attached session, keep holding until 500 milliseconds to switch to the previous running session. Typing in the picker or releasing Alt early leaves it open. Starting in a picker with history recalls a session once at the first threshold. An initial picker stays open. For an Alt shortcut, press the other key before the first threshold. On the Kinesis, use the End and PgDn thumb keys.
- Note: keyd v2.6.0 maps prog1/2/3 to f21/f22/f23 (evdev 191/192/193), not KEY_PROG1/2/3
- VolumeUp/Down/Mute → volume-osd
- BrightnessUp/Down → brightness-osd
- Super+VolumeUp → cycle-audio-output
- Super+VolumeDown → cycle-audio-input
