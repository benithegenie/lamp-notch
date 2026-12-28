# Focus upgrade: task, next step, end peek, +5 min

Status: approved 2026-12-28, implemented on this branch. Branch `feat/focus-upgrade`, from `feat/lamp-tab` (PR 1, still open).

## Why
The notch timer says how long is left, not what the block is for, and ends without a signal.
Idea borrowed from Veylit; no Veylit code is used.

**Goals:** see and choose the task being focused on, see its next step, notice a block ending,
extend a block in one click.
**Non-goals:** sound, pause, task links, automatic breaks, ticking the next step (needs a server op).
**Anti-goals:** losing a finished block; counting an extended block twice; opening the whole notch unasked.
**Constraints:** no server changes. The server ignores a second block with the same `startedAt`, so a
block must not be sent while it can still be extended.

## Approaches (block end)
1. **Peek with buttons: picked by the owner.** One click, notch stays closed. Hover-to-open is
   suppressed while it shows, as it already is for `sneakPeek`.
2. Text-only peek, hover opens the Lamp tab. Simpler, one step more.
3. Open the Lamp tab by itself. Hardest to miss, covers the screen mid-work.

## Behaviour
**Task.** Each task row in the Lamp tab gets a ◎ button: sends `setFocusTask` with the task id, or
`null` when it is already the focus task. The focus area shows `focusTask.title` and
"Next: `focusTask.next`" when present. Both come from the server; the notch keeps no copy of its own.
Choosing needs a connection; a failure shows the tab's existing error card.

**+5 min.** Moves the saved end 5 minutes later, start unchanged, so 25 becomes one 30-minute block.
Available while running and for 20 s after the end. Repeatable. After the end it counts from the
original end, not from the click. Works offline.

**End of a block.** For 20 s after the saved end the block is "ended, not banked":
- closed notch: a drop-down with the task title (or "Focus block done"), the next step, **+5 min**, **Done**
- Lamp tab, if open: the same two buttons in place of Stop
- the day is refreshed once, so the next step is current

Done, or 20 s passing, banks the block through the existing outbox. +5 min returns to the countdown.

**Edges**
- App quits in the window: the start and end are already saved; the next launch banks the block, or
  shows the peek if still inside the 20 s.
- Mac asleep past the window: banked on wake, no peek.
- +5 min once banking has begun, or after the window: refused, block unchanged.
- Stop before the originally chosen length has passed drops the block, as today. Stop after it, on an
  extended block, saves the time actually worked (start to the click), so a finished block is never lost.
  (Added 2026-12-28 after review; the approved text dropped it.)
- `hideOnClosed` (full screen) hides the peek, as it hides the countdown. The block still banks.

## Where it goes
- `Lamp/Core/LampStoreSupport.swift`: `extend` and the 20 s window on `LampFocusBank`, clock injected.
- `Lamp/Core/LampClient.swift`: `setFocusTask` op, encoding an explicit `null`.
- `Lamp/LampStore.swift`: running / ended / idle state; bank at the end of the window.
- `Lamp/LampTabView.swift`: ◎, task, next step, buttons.
- `Lamp/LampFocusPeek.swift` (new) and `ContentView.swift`: show the peek, suppress hover-open.

## Checks
Unit tests (`swift test`): extend while running, in the window, after it, and during banking; an
extended block is sent once with its full minutes; relaunch inside and after the window;
`setFocusTask` encodes an id and `null`.
On screen (owner): choose a task, +5 min while running and from the peek, Done, ignore the peek,
hover during the peek, Wi-Fi off, music playing; the block's minutes and task are right in The Lamp.

## Left to the builder
Spacing, fonts and animation, within Boring Notch's existing peek style.
