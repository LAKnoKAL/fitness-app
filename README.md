# Tracker

A private iPhone diary for food, calories burned, pills and goals. You type or say what you ate, photograph a label or a menu, check the proposed entry and save it. Everything works offline and stays on the phone. The interface is Ukrainian, with English as the second language.

What is finished and what is still open is in [PROGRESS.md](PROGRESS.md).

| Today | Conversation | Label | Menu | Pills |
|---|---|---|---|---|
| ![Calories left today](docs/screenshots/today.jpg) | ![A sentence becomes a proposed entry](docs/screenshots/chat.jpg) | ![Values read from a photo of a pack](docs/screenshots/label.jpg) | ![Advice from photos of a menu](docs/screenshots/menu.jpg) | ![Doses by part of the day](docs/screenshots/pills.jpg) |

| Week | Weight | Today, dark | Week, dark | Pills, dark |
|---|---|---|---|---|
| ![Eaten and burned by day](docs/screenshots/week.jpg) | ![Weight with its mean](docs/screenshots/weight.jpg) | ![Today in the dark theme](docs/screenshots/today-dark.jpg) | ![The week in the dark theme](docs/screenshots/week-dark.jpg) | ![Pills in the dark theme](docs/screenshots/pills-dark.jpg) |

All entries in the pictures are invented.

## Run it in the simulator

You need a Mac with Xcode 27 (built with 27.3) and an iOS simulator.

```sh
open Tracker.xcodeproj
```

Choose the scheme `Tracker` and an iPhone, then press Run. No accounts, keys or certificates are needed.

## Put it on your iPhone

1. Copy the signing sample and fill in your team ID and a bundle prefix of your own. Git ignores the copy.

   ```sh
   cp Config/Local.sample.xcconfig Config/Local.xcconfig
   ```

2. Connect the iPhone, unlock it and turn on Developer Mode in Settings, Privacy & Security.
3. Pick the phone in Xcode and press Run, or do the same without opening Xcode:

   ```sh
   scripts/install.sh "Name of the iPhone"
   ```

4. The first time, the iPhone refuses to open the app until you trust your certificate: Settings, General, VPN & Device Management.

A free Apple account can sign the app for seven days at a time. After that, run the script again: the entries on the phone stay. HealthKit and the Share extension need the app group and capability that Xcode creates for your team on the first build.

Then go through [docs/DEVICE-QA.md](docs/DEVICE-QA.md). Reminders, Apple Health, the camera and the Share extension can only be judged on a phone.

## Check it

```sh
scripts/verify.sh
```

This runs the domain tests, the backend tests, the text and design checks, an app build and the tests of the app itself. With `--ui` it also runs the 90 UI tests in a simulator, which takes over an hour. `WORKERS=3` in front of the command halves that. Logs land in `build/verify`.

While working on the domain only this is faster:

```sh
swift test --package-path Packages/TrackerKit
```

## What is where

| Folder | Content |
|---|---|
| `Packages/TrackerKit` | Calculations, records, parsers, schedules, reports. No Apple UI frameworks, so it is tested on the Mac |
| `App` | SwiftUI screens |
| `ShareExtension` | Saves shared photos and text as a draft |
| `Shared` | Colours, type and controls used by both |
| `backend` | Optional server for cloud food analysis and food lookup, see [its README](backend/README.md) |
| `docs` | [Architecture and rules](docs/ARCHITECTURE.md), [design rules](docs/DESIGN.md), [integrations, cost and permissions](docs/INTEGRATIONS.md), research notes |
| `Tools/Evaluate` | Measures on the Mac how well labels and menus are read, see [docs/EVALUATION.md](docs/EVALUATION.md) |
| `Tests` | Tests of the app model, and UI tests on invented data. [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) says which test covers which case of the specification |

## Your own starting values

Onboarding can offer your profile and targets for confirmation. Put them into `App/Private/PrivateProfile.json`, using `Config/PrivateProfile.sample.json` as the template. Git ignores that folder. Without the file the app starts empty.

## Before you share this code

`Claude-Build-Prompt.md`, `Research-and-Requirements.md` and `Tracker-Claude-Kit` contain personal example values. Remove them, `Config/Local.xcconfig` and `App/Private` first.
