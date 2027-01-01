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
8. **Energy is counted once.** Burn = resting + active from Health. Workouts, steps and exercise minutes are context. Exercise never changes the food budget. Burn and balance need resting energy for all but two hours of the day, and hours without data are named next to the number. A longer gap makes active energy and exercise minutes partial too. Steps count once the day is over. A running day is compared only up to the last sample, and not when food was logged after it.
9. **No dose advice.** The app never suggests taking, catching up or changing a dose, and never builds a schedule from a photo or AI.
10. **Privacy.** Health data, doses, profile and diary history never leave the phone. Cloud food analysis is opt-in per provider and receives only what the preview showed.

## Decisions worth knowing

- **The diary opens in `TrackerApp.init`**, before any screen. An answer on a reminder can start the app in the background, where no screen appears.
- **Meals have a name and no visible hour.** `MealSlot` (breakfast, lunch, dinner, snack) is what a person chooses. An instant is still stored, from `MealSlot.instant(on:isPlan:now:in:)`, because entries need an order. It is never shown.
- **Doses have a part of the day.** `DosePart` is morning, midday or evening. Each has one hour, set once in the reminder settings, and `MedicationEditor.changeHours` moves every schedule that uses it. Schedules still store a wall-clock time, so older data and imports keep working.
- **Recording a dose asks for now or a part of the day.** `IntakeTime` decides what the form starts with: now, or as planned when the day of the dose is over. The moment of a tap is stored and shown, a part of the day is shown by its name.
- **Doses are planned in operations of their own.** After an undo that touched a schedule, `StoreEngine.planningToTakeBack` names the planning to undo as well, then `OccurrencePlanner.refresh` runs. The planner also closes doses of a version that was over before their day, which happens when a newer version comes with an import.
- **Screens about doses go by the clock of the phone** (`ReminderModel.today`, `calendar`). The zone of the diary decides only which day an entry belongs to. On a trip doses keep their clock until the person answers, also through edits.
- **An alert opens its dose through `ReminderModel`**, which waits until an open form is closed. SwiftUI would close a form of a lower screen without a word. A sheet that holds nothing is closed only when no form stands on it.
- **A supplement label fills in a form and nothing else.** `SupplementLabel` reads the ingredients on the phone, and each line is checked in the product form. It never reads an amount to take, a schedule or anything about a medicine. An amount for another or an unknown serving is listed without a number.
- **A typed number from a package goes through `TypedAmount`.** "5,000 IU" is five thousand, and "1,000 mg" is a question.
- **Carbohydrates are stored without fibre**, as European and Ukrainian labels print them. USDA and American labels count the fibre in. `LabelNormalizer` takes it out when both figures are known and keeps the printed one as `totalCarbohydrate`. Whoever stores a snapshot stores the convention the normaliser returned, or the fibre would be taken out twice.
- **A cooked weight needs a yield** when the values come from a pack (`FoodSnapshot.isListedUncooked`). Counted pieces do not.
- **Products learn from entries.** The weight of a spoon, a density or a yield goes into the product with the same transaction, whether it is answered in a review, on a saved entry or in the conversation. Whatever is made again uses the product as it is now.
- **A spoon of a liquid has a volume.** Liquids of the built-in table take 15 ml for a level tablespoon and 5 ml for a teaspoon, and their own density makes a weight of it. It is always an estimate. A powder or a heap is a question.
- **One barcode can be two products.** The same code from two countries stays apart, because the recipes can differ.
- **Undo respects shared dishes.** An undo that would leave more than the whole, or a portion without its dish, is refused (`BatchPortions.checkUndo`).
- **A damaged diary is set aside, never deleted.** SQLite's check and a second try to open the file decide. A store whose first page is broken is repaired from the newest changes in `diary.store-wal`. A locked or full phone is no damage. Only for a damaged file the app offers to start a new diary (`AppModel.startAgain`). The old files stay on the phone until the person deletes them in the settings.
- **The app switcher shows a blank page.** iOS keeps a picture of the last screen on disk. `PrivacyCover` puts a blank window over it when the app goes to the background.
- **What a reply is about is one `Subject`**: its pictures, all words, day, mode and draft. It moves from line to line as a whole, so nothing said earlier is lost. A draft keeps every line and its day, and opening it again saves nothing.
- **An amount seen in a picture is an offer.** `Portion.offer` counts nothing until the person says how much of it was eaten.
- **Words about what was left or kept** look only at meals of that day or the last twelve hours. Only a correction may reach the days around. `ChangeReader` tries its rules in a fixed order, and a new kind of sentence gets a row in `ChatTests`.
- **A photo is read where it lies.** `RecognizedLine.box` is the place in the photo and is what gets covered. `slope` and `quarterTurns` say how the page lay, and `PageSlant` puts the lines straight before a label or a menu is read. A value that could belong to two rows is asked for. `Tools/Evaluate` measures this and is no part of the app, see [EVALUATION.md](EVALUATION.md).
- **A cloud request is built from what the preview showed.** `PersonalLines` finds addresses, phone numbers, mail addresses, names and the status bar. Such lines are left out of the text and painted over in the photo. It goes by words and patterns and can miss one, so the person sees every line and can add or remove single ones. The sheet shows the text or the picture taken from the request itself. The request ID is a hash of the content with a salt that changes at every launch: sending the same thing twice within ten minutes is one request for the server, also when the app has opened a new session in between, and the ID reveals nothing about the content. Nothing is sent until the server has confirmed its terms while the sheet is open.
- **The sheet before sending starts with who gets it and for how long**, because its button is also the permission. Then come the photos and the note, and last what the request asks for and costs.
- **Cancelling reaches the server.** The app sends `DELETE /v1/food-drafts/{request_id}`, and the server stops the call to the provider. The same happens when the person withdraws the permission, disconnects the server or asks again with other words.
- **Erasing removes files, not records.** Removing records needs free space and a file in order. `AppModel.eraseDiary` deletes the folder of the diary first, so it works on a full phone and with a broken file, and then lets every service erase what it keeps elsewhere.
- **A running period is compared with as many days of the one before**, and the report names those days. The first note under a number says what its bar shows. What a row leaves out stands on the page of the metric and in the printed report.
- **A file holds only what was chosen.** `ExportContent` collects everything for the tables and the printed report. A part that is switched off is not read at all, so no total can give it away.
- **An import asks before it changes what runs here.** All versions of a schedule in the file are one decision, and nothing about a schedule that is known here comes in unasked. New schedules come in without alerts until the person switches them on, and their parts of the day take the hours of this phone.
- **Records of a file stay out together.** A dose needs its product, a schedule and a stock count need the doses, a complete day needs its food (`ImportPreview.Item.needs`).
- **Old files stay readable.** `EarlyArchive` in the tests is a diary from the first version. Never write it anew.
- **Apple Health can start the app in the background**, without a window and while the phone is locked. `HealthModel.init` listens from the first moment, and every call gets its answer, also when nothing could be read.
- **A typed weight names a day and no hour.** Its stored time only keeps the order, so it is never shown or exported.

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
- A debug screen whose name ends in `Answer`, such as `photoLabelAnswer`, sends its draft and shows the reply. Without it the draft only opens.
