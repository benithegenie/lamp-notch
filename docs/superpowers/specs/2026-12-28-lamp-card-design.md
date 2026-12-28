# The hedgehog's card in the notch

Status: awaiting owner approval. Branch `feat/lamp-card`, from `origin/main` (PR 1 and PR 2 merged).

## Why
The owner wants the little screen that opens from the hedgehog (the Motivation Widget's task card) inside the notch.
The Lamp tab shows the same data today, but barely: no top task, due dates, separate lists, streak or notes.

**Goals:** the Lamp tab carries the card's content in the owner's chosen layout; the focus upgrade keeps working.
**Non-goals:** the hedgehog, the break timer, the quote card after a block, an offline queue for edits, goal and date pickers
(quick add already reads "essay fri #thesis"), any change to The Lamp's server or the Motivation Widget.
**Anti-goals:** a second source of truth (order, streaks and lists stay as the server sends them); a taller Home or Shelf.

## Approaches
1. **A, wide: picked by the owner.** Two columns, 640 wide as now, taller. No sideways resize between tabs.
2. B, tall: the card as it is, about 330 wide. Familiar, but the notch changes width on this tab.
3. Showing the original card in a web view. Ruled out: it only works inside the widget's own app.

## Layout
Lamp tab: 640 x 320. Home and Shelf stay 640 x 190; the height animates when switching.

**Left**
- The motivational line: the card's texts, "If my life was a movie, what would the audience be screaming right now?" before the
  first block of the day, "Don't half-ass it." during a block, otherwise nothing.
- **Now**, with "4d streak · 2 today" on the right. The top unfinished task, large, with tick, due date and one line below.
  While a block runs or has just ended, the focus task, its next step and its links are here instead.
- "Next time start with…", when on offer (below).
- Add a task.
- Focus: length and Start; time, +5 min and Stop; or Block done, +5 min and Done, as today. **Open The Lamp** beside it.

**Right**, one scrolling column
- **Practice** 1/2: round tick, name, streak from 2 days up.
- **Pad**: the other tasks. **Inbox** with its count: captured tasks, never the top task.
- The daily quote, last.

**A task row:** tick, ◎, title, ★, one line below, due date, link, and delete on hover.
- Line below: "follow up with X" for a waiting task, otherwise "next: " and the first open checklist item. Goal or area is the tooltip.
- Due: "late", "today", "tomorrow", otherwise "Dec 31"; late and today in colour. Same rule as the card.
- Link ↗: the first http(s) link in the notes; only http and https are opened, in the browser.
- Delete removes the task from The Lamp at once, as on the card.

**Next time start with…** Offered when a block of at least 1 minute ends or is stopped and a focus task was set. Enter adds the
text (max 200 characters) to that task's checklist through `addTaskItem`, with the block's start as `clientKey`, so a retry cannot
add it twice. The task is the one set when the block ended. Gone once sent or when the next block starts. A failed send keeps the text.

**Open The Lamp** opens the server address from Settings in the browser.

Offline: as today, an error card replaces the server's content; focus still works.

## Where it goes
- `Lamp/Core/LampModels.swift`: `focus {today, streak}`, optional so an older server still decodes.
- `Lamp/Core/LampClient.swift`: `deleteTask`, `addTaskItem`.
- `Lamp/Core/LampCard.swift` (new): list split, line below, due text, link, motivational line, restart offer. Pure and tested.
- `Lamp/LampStore.swift`, `Lamp/LampTabView.swift`, `Lamp/LampTaskRow.swift` (new).
- `sizing/matters.swift`, `BoringViewModel.swift`, `ContentView.swift`: height by tab; the window is as tall as the tallest tab.
  The drag-to-shelf area stays 190 high.

## Checks
Unit tests for everything in `LampCard.swift`, both new ops, and decoding with and without `focus`.
On screen (owner): switch tabs, compare with the hedgehog's card, tick, add, open a link, delete a test task, write a restart note,
Wi-Fi off, drag a file to the shelf, and click a window just below the closed notch.
