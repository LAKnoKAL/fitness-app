# Integrations, cost and permissions

The app asks for nothing at launch. Each permission is requested when you use the feature that needs it, and the diary works without any of them.

## Permissions on the phone

| Permission | Asked when | Without it |
|---|---|---|
| Camera | You take a photo or scan a barcode | Choose photos, paste, or type |
| Photos | Never. The system picker hands over only the photos you pick | |
| Apple Health, read only | You tap "Connect" under calories burned | Food budget and diary work. Calories burned stay unknown, or you choose an estimate |
| Notifications | You save a schedule with reminders, want reminders for an imported diary, or tap "Allow notifications" | The list of due pills in the app keeps working |
| Apple Health medications (iOS 26 and later) | You tap "Choose medications", once for each. What you allowed is read again when you open that screen | Your own schedule in the app |

Apple Health does not tell an app whether reading was refused. The app therefore says "no readable data" and never claims that access was denied. It writes nothing to Apple Health.

## Services outside the phone

All of them are off until you connect a server of your own and agree to each kind of data.

| Service | What it gets | Cost | State |
|---|---|---|---|
| OpenAI through your server | Text read from a photo, or the photo itself without metadata, plus your note about the food, what you want to know and the language of the answer. The app shows all of it before it goes | About $0.001 per label, about $0.006 for a menu of seven screenshots with `gpt-6-luna` ($0.10 per million input tokens, $0.50 output, read on 2026-12-27). The server stops at $0.50 a day unless you change it | Built and tested with sample data. Never tried against the live service |
| USDA FoodData Central through your server | The food name you search for | Free with a key from api.data.gov | Same |
| Open Food Facts through your server | A barcode | Free | Same |
| ChatGPT subscription | Nothing | | Not available, see below |

With a barcode your server also gets the country where you bought the product, to tell whether a record is meant for it. It passes the country on to nobody.

OpenAI keeps abuse monitoring logs for up to 30 days even though the server asks it not to store the response. A picture that its automatic check flags can be kept longer. USDA and Open Food Facts do not state how long they keep request logs.

Health data, pills, goals, your profile and the diary are never part of a request. The server refuses any field it does not know.

The server asks the model to quote the printed ingredients of a menu dish. The app reads them for allergies and for its estimate.

### Why a ChatGPT subscription cannot be used

OpenAI separates signing in from using the subscription of the person who signed in. On 2026-12-27 its documentation offered the second only to open-source apps, locally hosted apps and selected partners. A private iPhone app is in none of these groups. Settings show the option as unavailable and say why. The app does not switch to the paid interface on its own.

Sources: [quickstart](https://developers.openai.com/siwc/quickstart), [plan usage for open-source and local apps](https://developers.openai.com/siwc/token-sharing-open-source), [help page](https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites). The notes from reading them are in [research/openai-chatgpt-plan.json](research/openai-chatgpt-plan.json).

### Adding another provider

A provider is a type that conforms to `FoodInterpreting` in `TrackerDomain/Ports/FoodInterpreting.swift`. It describes itself (who receives the data, model, price, how long data is kept, why it may be unavailable) and turns a `FoodAnalysisRequest` into an answer in the format of `FoodDraft.schema.json`. `FoodAnalysisService` checks consent before the call and validates the answer after it, so a provider can do neither wrong. `MockInterpreter` is the one the tests use.

## Data shipped with the app

- 118 generic foods from USDA SR Legacy (April 2018), public domain. Values are averages.
- EU label reference values for vitamins and minerals, Annex XIII of Regulation 1169/2011.
- US Daily Values, compared with [the FDA's table](https://www.fda.gov/food/nutrition-facts-label/daily-value-nutrition-and-supplement-facts-labels) on 2026-12-28.
- Factors from IU to µg and mg for vitamins A, D and E, from the FDA guidance ["Converting Units of Measure"](https://www.fda.gov/media/129863/download) of August 2019. For A and E they depend on the form, so the app asks when a label does not name it.
- The Mifflin-St Jeor equation for the optional resting estimate.

No upper limits are shipped; you can enter your own.

## The limit of 64 alerts

iOS keeps a limited number of waiting alerts per app. Apple states 64 in the documentation of the older class [UILocalNotification](https://developer.apple.com/documentation/uikit/uilocalnotification) and says that the system keeps the ones due first. The pages of the current framework give no number. The app plans for fewer than 64, shows until when reminders are set, and fills up again whenever it is opened.
