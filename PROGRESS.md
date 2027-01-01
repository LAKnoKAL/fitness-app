# Progress

State on 2027-01-01. All five milestones are built, and the app runs in the simulator. It is not on an iPhone yet. What only a real phone can show is open, see the last column.

## Requirements

Each row is in one of three states. **Tested**: automated tests cover it on this Mac. **Manual check pending**: the code is there and was tested with stand-ins, and somebody has to look at it on the iPhone. **Blocked**: it cannot be finished here, with the reason.

| Requirement | State | Where |
|---|---|---|
| Diary: add, change, undo, relaunch; day, week and month agree | Tested | Domain tests, `DiaryFlowTests`, cases N01 to N09 |
| Portions, packs, spoons, raw and cooked, leftovers, dishes divided over days | Tested | `QuantityTests`, `BatchUndoTests`, cases S04, S07, S18 |
| Sentences in Ukrainian, English and Polish, corrections in words | Tested | `SentenceTests`, `ChatTests`, `ConversationTests` |
| Old messages from another chat | Tested | `PastMessagesTests` |
| Labels and menus from photos | Tested on drawn pictures, manual check pending on real ones | `PictureTests`, [docs/EVALUATION.md](docs/EVALUATION.md) |
| Barcode with the camera | Manual check pending | The simulator has no camera |
| Share extension | Tried by hand in the simulator, manual check pending on a locked phone | [docs/DEVICE-QA.md](docs/DEVICE-QA.md), section 2 |
| Cloud analysis, USDA and Open Food Facts through your server | Tested with made-up answers, blocked for the live services | Needs a server with HTTPS and your own keys |
| ChatGPT subscription | Blocked | OpenAI does not offer it to private iPhone apps, see [docs/INTEGRATIONS.md](docs/INTEGRATIONS.md) |
| Energy from Apple Health, once and without double counting | Tested with invented data, also against the Health store of a simulator. Manual check pending with a watch | Cases E01 to E07, S09, S10 |
| Reading Health in the background | Manual check pending | The signing profile of a free account allows it |
| Weight, trend, estimate without Health | Tested | `WeightTrendTests`, `ActivityTests` |
| Schedules, trips, clock changes, repeated and old alerts | Tested | Cases P01 to P03, S11 to S13 |
| Alerts on a locked phone, in a Focus, after a restart | Manual check pending | [docs/DEVICE-QA.md](docs/DEVICE-QA.md), section 4 |
| Medications from Apple Health | Tested with invented data, manual check pending | iOS 26 or later |
| Stock, vitamins and minerals from food and pills, supplement labels | Tested, labels only on drawn pictures | Cases V01, V02, S14 |
| Goals for day, week and month, exceptions, reports | Tested | Cases G01 to G03, R01, R02 |
| CSV, PDF, export, import, erasing | Tested, manual check pending for alerts and the Keychain after erasing | Cases S16, S17 |
| Light, dark, English, the largest text | Every screen looked at in the simulator, key screens also on the smallest iPhone | [docs/DESIGN.md](docs/DESIGN.md) |
| VoiceOver | Names and order checked in the simulator, manual check pending | |
| Accuracy on real food | Blocked | Takes weighed meals, and labels and menus photographed with consent |

[docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) names the test behind every supplied acceptance case.

## Decisions of the user after the specification

- Meals have a name (breakfast, lunch, dinner, snack) and a day. No screen asks for or shows an hour.
- Pills have a part of the day: morning, midday, evening. The three hours are set once in the reminder settings.
- A dark theme, and a check of every screen against the ten signs of generic design.

## Checks that ran on this state

```sh
WORKERS=3 scripts/verify.sh --ui
```

macOS 27.3, Xcode 27.3 (27C47), iOS SDK 27.3, iPhone 17 simulator.

| Check | Result |
|---|---|
| Package | 1354 tests passed |
| Server | 168 tests passed |
| Tests of the app itself | 177 passed |
| UI tests | 88 of 90 passed. The other two looked for a label that had changed, were corrected and then passed |
| Texts, design rules, acceptance cases | fine |
| Release build for the iPhone, signed with a free account | succeeded in a copy of the project. It was not installed |

The simulators ran iOS 27.0. The app is built for iOS 17.0 and later and has not run on anything older than 27.0.

## Open risks

- Reminders are only as reliable as iOS. Keep your present reminder next to the app for at least a week.
- A free Apple account signs the app for seven days. After that it does not open until it is installed again. The entries stay.
- There is no copy of the diary anywhere else. A lost phone is a lost diary, unless you export it now and then.
- Calories guessed from a dish name, a menu or a photo can be far off. The app shows a range and says that it is an estimate.
- On a strongly creased pack a value can still come from the next row. Compare the numbers with the pack before you save.

## Known limits

- One workout recorded by two apps counts as two in the number of workouts. Burned energy is not affected.
- Words typed on a page inside the settings, such as the address of the server, are lost when an alert is opened at that moment.
- Copying Ukrainian text out of the PDF gives a wrong "к". It looks right on paper.
- Dishes of a menu that the server read do not say which model read them. Entries from photos do.

## Next

Install it with `scripts/install.sh` and go through [docs/DEVICE-QA.md](docs/DEVICE-QA.md). The phone has to be unlocked. Fill in `App/Private/PrivateProfile.json` first if the first start should offer your own values, see [README.md](README.md).
