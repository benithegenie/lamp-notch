# Lamp Notch — Boring Notch fork with a Lamp tab

## Context
Beni wants a notch app like Boring Notch, built on The Lamp and the Motivation
Widget. Boring Notch is open source (GPL-3.0), so we fork it instead of rebuilding
it: music, the volume/brightness HUD, the shelf and the notch animation come
with it. The work is one new **Lamp tab** that reads and writes the day through
The Lamp's existing `/api/companion` route. Beni picked this approach over an
Electron notch window and over a native app built from scratch (both were
weaker on music/HUD or much bigger).

## Design
**Goals:** the notch, when open, shows a Lamp tab with:
- today's tasks (top of the pad, in `padCompare` order as the API returns them),
  each one tickable, plus quick add (the `addTask` op; the server parses the text)
- a focus timer: start → countdown in the closed notch → on finish `bankFocusBlock`
- practices with tick (`togglePractice`), the streak, and the day's quote line
- Boring Notch's music, HUD and shelf left as they are

**Non-goals (v1):** a general offline queue (only finished focus blocks are kept
and retried, see below), reminders (the companion still raises them), planning or
reset rituals, replacing the Electron widget (both apps run side by side).

**Anti-goals:** losing a finished focus block; a second source of truth (the
notch never computes streaks, order or pad groups itself, it shows what the API
returns); one notch tab breaking the rest of the app when The Lamp is unreachable.

**Constraints:**
- The API contract is the one at `src/app/api/companion/route.ts`: `GET` returns
  the day, `POST {op,…}` returns the whole day again (plus `createdId`). Bearer
  `COMPANION_TOKEN`. **No server changes planned**, so the widget feed contract is untouched.
- The Electron companion generates its own token for its local server, so the
  notch app points at the **deployed Lamp (Vercel) + its COMPANION_TOKEN** by
  default, with base URL and token as settings (token in the Keychain). *(My call:
  prod is reachable whenever the Mac is online, without needing the companion running.)*
- `bankFocusBlock` is idempotent (`focus_blocks.started_at` UNIQUE), so a finished
  block that fails to send is saved to disk and resent until it succeeds.
- Fork stays GPL; personal use only unless it is published as open source.
- Focus: run the timer in one app at a time. Two timers would bank two blocks.

**Left to the builder:** SwiftUI layout of the tab within Boring Notch's existing
tab and view patterns, poll interval (my call: refresh on notch open + every 60 s
while open), and the error card copy.

## Plan
1. **Fork and baseline** — confirm license and the current repo state of
   `TheBoredTeam/boring.notch`; fork to `benithegenie/lamp-notch`, clone to
   `~/Projects/LampNotch`; build it unchanged in Xcode and run it. Read how it
   registers a notch tab/view and where its settings live. Commit the design as
   `docs/superpowers/specs/2026-12-17-lamp-tab-design.md`.
2. **LampClient (Swift)** — `GET`/`POST` `/api/companion`, Codable models for
   only the fields used, Keychain token, base URL setting. Unit tests decode a
   saved real `GET` response fixture (captured with curl from the deployed Lamp).
3. **Focus block outbox** — a finished block is written to a JSON file in
   Application Support, then sent; resent on launch/next open until 2xx. Test: a
   failed send keeps the block, and a resent duplicate is harmless.
4. **Lamp tab UI** — tasks (tick, quick-add field), practices + streak + quote,
   focus start/stop with countdown shown in the closed notch. An "Offline / check
   token" card on any failure; the other tabs are not affected.
5. **Settings pane** — base URL + token fields in Boring Notch's existing settings.
6. **Review loop** per day-run mode (REVIEWER = claude-opus-5-5), then a
   whole-branch review.

## Verification
- `xcodebuild test` for the client and outbox tests.
- Run the app: open the notch → Lamp tab shows the same tasks/practices as
  Today in The Lamp; tick a task and confirm on the Lamp web page; quick-add
  "test notch fri" lands on Friday; start a 1-min focus block, finish it, and
  see it on Today; turn Wi-Fi off, finish a block, turn it on and confirm it
  arrives once.
- Music, HUD and shelf still work as before.

## Build notes (found in step 1)
- Xcode 26.6 is installed but not the active developer dir: prefix commands with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- Only some folders are synchronized: `private`, the XPC helper, and `boringNotch/Lamp`
  (added for this work). A `.swift` file under `boringNotch/Lamp/` is compiled into the app
  with no further project-file edit; anywhere else in `boringNotch/` it needs a file reference.
- There is no test target. The pure-Foundation Lamp core lives in
  `boringNotch/Lamp/Core/` and a root `Package.swift` builds just that folder, so
  `swift test` runs its tests (`LampTests/`). Core code must not import AppKit,
  SwiftUI or Defaults.
- Tabs: `enum NotchViews` (enums/generic.swift), `TabSelectionView.swift`, switch in
  `ContentView.swift:347`. Closed notch: `ContentView.swift:62-73`. Settings:
  `SettingsView.swift` panes, keys in `models/Constants.swift` (Defaults library).
