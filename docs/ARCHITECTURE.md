# Architecture

## Layers

| Where | What | May import |
|---|---|---|
| `Packages/TrackerKit/Sources/TrackerDomain` | Every calculation, state change, parser, schedule, report and preview | Foundation only |
| `…/TrackerStore` | SwiftData rows behind `RecordBackend`, protected directories | Domain, SwiftData |
| `…/TrackerInbox` | Files handed from the Share extension to the app | Domain |
| `…/TrackerAdapters` | Vision, HealthKit, UserNotifications, Keychain, backend client | Domain and Apple frameworks |
| `Shared/` | Colours, type, rows and buttons for the app and the extension | SwiftUI |
| `App/` | SwiftUI screens and view state. No arithmetic on nutrients, energy or doses | All of the above |
| `ShareExtension/` | Saves shared images and text as a local draft | Domain, Inbox |
| `backend/` | Optional TypeScript server for cloud food analysis and food lookup | Nothing from the app |

Protocols the domain needs from the outside live in `TrackerDomain/Ports`.

## Rules that must not be broken

1. **Exact numbers.** Quantities, nutrients, goals and energy are `Rational`. `Double` is for chart geometry and image coordinates only. Round once, on display, with `NumberStyle`.
2. **Unknown is not zero.** A missing nutrient, amount or health metric is `nil` or a `MissingFact`. Totals carry coverage (`NutrientTotal`). Never write `?? 0` for a displayed value.
3. **Only `MealState.consumed` counts as intake.** Suggestions, plans and drafts never do.
4. **Nothing is saved without a confirmation.** Parsers and AI return proposals. A person confirms a `ChangePreview`, and its transaction is applied.
5. **All writes are `DiaryTransaction`s** with an operation ID and expected revisions. Retries are harmless, stale edits fail, undo restores the exact earlier content. Never write to SwiftData directly.
6. **History is immutable.** Diary entries embed the `FoodSnapshot` they used. Dose events embed the ingredient panel. A catalogue or label update never changes the past.
7. **Time.** Store UTC instants plus the original zone. Group with `ReportingCalendar`. Resolve wall-clock times with `WallClock`. Never add 86 400 seconds to reach tomorrow. The clock is injected (`TimeSource`); domain code never calls `Date()`.
8. **Energy is counted once.** Burn = resting + active from Health. Workouts, steps and exercise minutes are context. Exercise never changes the food budget.
9. **No dose advice.** The app never suggests taking, catching up or changing a dose, and never builds a schedule from a photo or AI.
10. **Privacy.** Health data, doses, profile and diary history never leave the phone. Cloud food analysis is opt-in per provider and receives only what the preview showed.

## Decisions worth knowing

- **The diary opens in `TrackerApp.init`**, before any screen. An answer on a reminder can start the app in the background, where no screen appears.
- **Meals have a name and no visible hour.** `MealSlot` (breakfast, lunch, dinner, snack) is what a person chooses. An instant is still stored, from `MealSlot.instant(on:isPlan:now:in:)`, because entries need an order. It is never shown.
- **Doses have a part of the day.** `DosePart` is morning, midday or evening. Each has one hour, set once in the reminder settings, and `MedicationEditor.changeHours` moves every schedule that uses it. Schedules still store a wall-clock time, so older data and imports keep working.
- **Carbohydrates are stored without fibre**, as European and Ukrainian labels print them. USDA and American labels count the fibre in. `LabelNormalizer` takes it out when both figures are known and keeps the printed one as `totalCarbohydrate`. Whoever stores a snapshot stores the convention the normaliser returned, or the fibre would be taken out twice.
- **A damaged diary is set aside, never deleted.** SQLite's own check decides whether a file is damaged or only unreadable at the moment, for example because the phone is locked. Only in the first case the app offers to start a new diary (`AppModel.startAgain`). The old files stay on the phone until the person deletes them in the settings.
- **The app switcher shows a blank page.** iOS keeps a picture of the last screen on disk. `PrivacyCover` puts a blank window over it when the app goes to the background.
- **A cloud request is built from what the preview showed.** `PersonalLines` finds addresses, phone numbers, mail addresses, names and the status bar. Such lines are left out of the text and painted over in the photo. It goes by words and patterns and can miss one, so the person sees every line and can add or remove single ones. The sheet shows the text or the picture taken from the request itself. The request ID is a hash of the content with a salt that changes at every launch: sending the same thing twice within ten minutes is one request for the server, also when the app has opened a new session in between, and the ID reveals nothing about the content. Nothing is sent until the server has confirmed its terms while the sheet is open.
- **Cancelling reaches the server.** The app sends `DELETE /v1/food-drafts/{request_id}`, and the server stops the call to the provider. The same happens when the person withdraws the permission, disconnects the server or asks again with other words.
- **Erasing removes files, not records.** Removing records needs free space and a file in order. `AppModel.eraseDiary` deletes the folder of the diary first, so it works on a full phone and with a broken file, and then lets every service erase what it keeps elsewhere.

## What is kept, and for how long

| Data | Where | Until |
|---|---|---|
| Diary records and every earlier version of them | SwiftData store in `Application Support`, unreadable between a restart of the phone and its first unlock, and readable from then on, because a button on an alert can start the app when the phone is about to be locked again. Not in backups | The person erases the diary |
| Pictures of an open draft | One protected folder per draft | The draft is saved, discarded or a week old |
| Text recognised in pictures | Memory only. It is read again when a draft is reopened | The conversation closes |
| Notes, and answers of a cloud analysis, inside a draft | The store, as a `TemporaryRecord`: it goes with its earlier versions and its lines in the journal | The draft is discarded, its entry can no longer be taken back with one tap, or a week |
| Lines of the conversation | The same way | Two days |
| Files of a damaged diary, after a new one was started | A protected folder inside the folder of the diary | The person deletes them in the settings, or erases the diary |
| Chosen theme and language | Settings of the app group, for the Share extension | The app is deleted. Erasing the diary leaves them |
| Copy of Apple Health totals | One protected file | It is replaced on every refresh, and removed when reading is turned off |
| Cloud address and permissions; pairing code | Protected file; Keychain | "Disconnect" or erasing the diary |
| Exports | Protected temporary folder | The share sheet closes |
| Photos and text from the Share extension | Protected folder of the app group | The app takes them into a draft at its next start, or after a week |

## Conventions

- The domain returns values and codes, never user-facing sentences. The app turns codes into text with `tr("table.key")`. Lexicons for understanding Ukrainian, English and Polish input are the exception.
- New persisted types conform to `DiaryRecord`, with their own case in `RecordKind`. When the coded shape changes, bump `payloadVersion` and implement `migrate`.
- Identifiers that must be unique per thing (a day review, a dose slot) come from `StableID`.
- Swift 6 language mode. Packages are nonisolated by default; the app target defaults to the main actor.
- A closure handed to UIKit or another Objective-C framework must be `nonisolated` or `@Sendable` unless the framework promises the main thread. In the app target it is tied to the main actor otherwise, and the first call from another thread ends the app. SwiftUI resolves `UIColor(dynamicProvider:)` on its render thread, which is how this was found.
- Tests use Swift Testing, synthetic data and fixed clocks. Test names state the behaviour.
- Comments explain why, not what. No commented-out code, no TODOs without an entry in `PROGRESS.md`.
