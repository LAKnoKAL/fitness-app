# Progress

State on 2026-12-29, 07:00. Work stopped in the middle because a usage limit was reached. The app builds and runs in the simulator. It is not on the iPhone yet.

## Where each milestone stands

| Milestone | State |
|---|---|
| 1. Offline diary, exact arithmetic, undo | Works |
| 2. Chat, photos, labels, menus, barcode, optional server, old messages | Works in the simulator. A review found 37 things to fix in the chat and 20 in the server part, see below |
| 3. Apple Health, energy balance, weight | Works with invented data, also against the real Health store of a simulator. Never run with a watch |
| 4. Pills, schedules, reminders, stock, vitamins | Works with invented data, with morning, midday and evening. Two serious findings about importing schedules are open |
| 5. Goals, reports, CSV, PDF, export and import | Works with invented data |
| Install on the iPhone | Not started |

## What the user asked for last

1. Bring in the rest of the fixes: health, reports, export and import, pills, and the way sentences are read are in. Chat and menus are not.
2. Run all tests: not done as a whole. What ran is below.
3. Check every screen against the ten signs of generic design: only the pills screens, light and Ukrainian.
4. Update the documents: begun.

## Checks that ran on this state

| Check | Result |
|---|---|
| `swift test --package-path Packages/TrackerKit` | 1152 passed. One of them only after a corrected number, repeated together with its suite |
| `Tests/AppTests` (70 tests) | passed |
| UI: Activity (11), Conversation (4), Picture (6), Reports (3), Goals (3), Transfer (2), TransferScreens (2), FirstStart (2) | passed, five of them at the second attempt after a repair |
| `scripts/strings.py check`, `scripts/design-check.py`, `scripts/acceptance.py check` | fine |

Not run on this state: the UI tests of pills, doses, products, diary, old messages, the damaged diary and the server, and `cd backend && npm test`.

`scripts/verify.sh` and `scripts/install.sh` have never been tried. The simulators ran iOS 27.0, nothing older.

## Known problems, worst first

1. Importing a newer version of a schedule leaves the doses it dropped ringing for up to 35 days, so the phone can ask for two tablets instead of one (time-1).
2. An import with every choice left as it is can end the schedule that runs on this phone (last entry in `third/fix-transfer.md`).
3. A supplement label can be read with doubled or lost amounts: «у 2-х капсулах», a salt in brackets, "5,000 IU" typed as printed (panel-1, 2, 3, 11).
4. A product corrected in the library is still logged with its old numbers (food-1).
5. Words written after a photo do not reach the draft, so a reopened draft lands on another day (talk-draft-words).

## Unfinished work

Everything is in `docs/pending`, only on this Mac.

- `fix-talk.patch` and `fix-menu.patch` hold the chat and the menus, nearly finished. `fix-store.patch` holds raw and cooked weights and own measures. `fix-reports.patch` and `fix-transfer.patch` hold the hours without data and the day note in reports and exports. The other patches are small leftovers. Nobody has reviewed them.
- `third/` holds the confirmed findings of the review, one file per part. The files that begin with `lead-` are about the chat, the server, food entry and the start of the app. `health-unconfirmed.md` still needs a second reader. Reports, export and the way sentences are read have not been reviewed.

To go on:

1. Finish and bring in the chat, the menus and the store, one at a time, with their tests.
2. Fix the findings in `third/`, beginning with the known problems above.
3. Run `scripts/verify.sh --ui`. `WORKERS=3` makes it faster.
4. Look at every screen in light, dark, English and the largest text, against `docs/DESIGN.md`.
5. Finish the documents. A draft of this file with one row per requirement is `docs/pending/PROGRESS-draft.md`.
6. Install on the iPhone with `scripts/install.sh`. The phone has to be unlocked.
