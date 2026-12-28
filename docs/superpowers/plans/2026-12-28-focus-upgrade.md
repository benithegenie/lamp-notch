# Focus Upgrade Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show the focus task and its next step, peek for 20 s when a block ends, and extend a block by 5 minutes.

**Architecture:** `LampFocusBank` gains a phase and an `extend`; it stays the only owner of the saved block. `LampStore` publishes the phase and banks at the end of the window. SwiftUI only displays it.

**Tech Stack:** Swift, SwiftUI, Defaults, XCTest through the root `Package.swift`.

**Spec:** `docs/superpowers/specs/2026-12-27-focus-upgrade-design.md`

## Global Constraints
- No server changes, no new dependencies, no sound, pause, task links or automatic breaks.
- Window after the end: exactly 20 s. Extension: exactly 5 min, counted from the saved end; start unchanged.
- A block is not added to the outbox while it can still be extended, unless the user presses Done.
- `boringNotch/Lamp/Core/` imports Foundation only. Never edit `project.pbxproj`.
- Commands need `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

## Review Focus
- +5 min pressed while banking is in flight: refused, or the extension would be silently lost.
- +5 min pressed twice at once: 10 minutes added, start unchanged.
- Mac wakes long after the end: banked with the original end, no peek.
- Relaunch inside the window: peek returns and the block is not banked early.
- Clearing the focus task: `id` is sent as JSON `null`, not omitted.

---

### Task 1: Timer rules and server op (slice focus-core)

**Files:** Modify `boringNotch/Lamp/Core/LampStoreSupport.swift`, `boringNotch/Lamp/Core/LampClient.swift`; Test `LampTests/LampCoreTests.swift`

**Interfaces (produces):**
- `LampFocusBank.window: TimeInterval` = 20 and `LampFocusBank.extra: TimeInterval` = 300 (public static let)
- `public enum Phase: Equatable { case idle, running(end: Date), ended(end: Date), due }` nested in `LampFocusBank`
- `public func phase(length: TimeInterval, now: Date = Date()) -> Phase`
- `@discardableResult public func extend(length: TimeInterval, now: Date = Date()) -> Bool`
- `LampOp.setFocusTask(id: Int?)`

- [ ] **Step 1: Write failing tests** using the existing `Cell`/`bank(_:add:)` helpers; block start `t0`, end `t0+1500`:
  - `testPhaseBoundaries`: no block → `.idle`; `t0+1499` → `.running`; `t0+1500` and `t0+1519` → `.ended`; `t0+1520` → `.due`
  - `testExtendWhileRunningMovesOnlyTheEnd`: returns true, start `t0`, end `t0+1800`; a second call gives `t0+2100`
  - `testExtendInWindowCountsFromSavedEnd`: at `t0+1510` → true, end `t0+1800`, phase `.running`
  - `testExtendAfterWindowRefused`: at `t0+1520` → false, saved block unchanged
  - `testExtendWithoutBlockRefused`: false, nothing written
  - `testExtendDuringBankingRefused`: `add` suspended as in `testBankStartDuringAddSurvivesAndOldBlockQueued`; extend → false; after resuming, one add with end `t0+1500`
  - `testExtendedBlockBankedOnceWithFullLength`: extend, then `bankEnded` at `t0+1820` → one add, `(t0, t0+1800)`; the encoded `bankFocusBlock` has `minutes` 30
  - `testStopInWindowBanks`: `stop` at `t0+1505` → true, one add with end `t0+1500`
  - `testSetFocusTaskEncoding`: id 7 → `{"op":"setFocusTask","id":7}`; nil → key `id` present and `NSNull`
- [ ] **Step 2:** Run `swift test`; expected: compile failure on the missing names.
- [ ] **Step 3: Implement.** `extend` returns false when `inFlight != nil`, when idle, or when due; otherwise writes `(start, end + extra)`. `bankEnded`, `begin` and `stop` keep their behaviour. Encode the id with `encode(id, forKey:)`, not `encodeIfPresent`.
- [ ] **Step 4:** Run `swift test`; expected: all pass, the 34 existing tests included.
- [ ] **Step 5:** Commit `lamp: extend a focus block, end window, set focus task`.

### Task 2: Tab and peek (slice focus-ui)

**Files:** Create `boringNotch/Lamp/LampFocusPeek.swift`; Modify `boringNotch/Lamp/LampStore.swift`, `boringNotch/Lamp/LampTabView.swift`, `boringNotch/ContentView.swift`

**Interfaces:** Consumes everything Task 1 produces, and the existing `LampDay.focusTask` (`title`, `next`). Produces `LampStore.isFocusEnded: Bool` (published), `extendFocus()`, `setFocusTask(_ id: Int) async`.

- [ ] **Step 1: Store.** `tickFocus()` switches on `bank.phase(length:)`:
  - running: as today, `isFocusEnded = false`
  - ended: `isFocusing = false`, `isFocusEnded = true`, `clock.remaining = nil`, the 1 s timer keeps running; on entering this phase call `refresh()` once
  - due: both flags false, stop the timer, bank and flush exactly as the ended branch does today
  - idle: both flags false, stop the timer

  `extendFocus()` calls `bank.extend(length:)` then `tickFocus()`. `setFocusTask(id)` sends `nil` when `id` is already `day?.focusTask?.id`, else `id`, through `model.send` with key `focus`. Done reuses `stopFocus()`, which already banks an ended block.
- [ ] **Step 2: Lamp tab.** On each task row a plain button after the tick: SF Symbol `target`, accent colour when it is the focus task, otherwise secondary; accessibility label and help "Focus on this task" / "Stop focusing on this task". Above the focus control, when `focusTask` exists: its title, and `Next: <next>` when `next` is not nil, one line each. Running: time, **+5 min**, **Stop**. Ended: "Block done", **+5 min**, **Done**. The two lines and buttons also work when the error card is shown.
- [ ] **Step 3: Peek.** `LampFocusPeek`: focus task title, or "Focus block done" without one; `Next: <next>` when present; **+5 min** and **Done**. Fixed width 300, one line per text, styled like the existing peeks.
- [ ] **Step 4: ContentView.** One computed `showsFocusPeek`: `lamp.isFocusEnded && vm.notchState == .closed && !vm.hideOnClosed`. When true, show the peek below the closed row, next to the `sneakPeek` block. Add `!showsFocusPeek` to both hover-open guards in `handleHover`. The countdown row and its `computedChinWidth` branch also apply while `isFocusEnded`. Nothing else in ContentView changes.
- [ ] **Step 5:** Run `swift test` and the app build; expected: both exit 0.
- [ ] **Step 6:** Commit `lamp: focus task, next step and end peek`.

### Owner check on screen
The list under "Checks" in the spec; needs the owner, the notch cannot be seen by the agent.
