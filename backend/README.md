# Tracker backend

A small server that holds the API keys the app must never contain. The app works without it. With it, the app can have OpenAI read a food photo, search USDA FoodData Central and look up barcodes in Open Food Facts.

It accepts food pictures, food text, search words and barcodes. A request with any other field, such as a heart rate, a dose or a body weight, is refused. So the app cannot send health or diary data here by mistake. The one free text is the note, which holds whatever the person types.

## Run it locally

You need Node 22 (22.18 or newer) and nothing else.

```sh
cd backend
npm run setup
npm start
```

`npm run setup` creates `.env` with a random pairing code and session secret. Food analysis starts in `mock` mode: it returns sample data, costs nothing and calls nobody. `curl http://127.0.0.1:8787/v1/health` shows that the server answers.

For real analysis put `AI_PROVIDER=openai` and your `OPENAI_API_KEY` into `.env`. Then try the model:

```sh
npm run check
npm run check -- --live
```

The first command checks the settings and sends nothing. The second sends one made-up label to OpenAI, compares the answer with what is printed on it and shows the cost, probably around a tenth of a cent.

## Connect the app

The server speaks plain HTTP on 127.0.0.1. The phone needs HTTPS, so put a reverse proxy on the same machine. For Caddy this is the whole configuration:

```
tracker.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

nginx needs five changes to its defaults: `client_max_body_size 16m`, `proxy_read_timeout 120s`, `access_log off`, `proxy_request_buffering off` and `proxy_buffering off`. It would otherwise reject photos over 1 MB, give up on a slow answer after 60 seconds, write every search word and barcode to its log, because those stand in the address of a request, and put photos and long answers into temporary files on the disk. Caddy passes them on without files and keeps no access log unless you add one.

In the app, enter the address and the `PAIRING_CODE` from `.env`. The app trades the code for a token that lasts 15 minutes and fetches a new one when it needs it. To lock out every phone, change `PAIRING_CODE` and `SESSION_SECRET` and restart.

The server allows ten pairing attempts a minute in total. If its address is public, a stranger can use them up and keep your phone from pairing. A VPN between phone and server prevents that, and so does a limit per address for `/v1/sessions` in the proxy.

[openapi.yaml](openapi.yaml) describes the endpoints. In mock mode a note that contains `mock:refused`, `mock:timeout`, `mock:unavailable`, `mock:rate-limit`, `mock:spend-limit` or `mock:malformed` produces that failure, so you can see how the app reacts.

## Settings

They come from `.env` or from the environment, and the environment wins. The server refuses to start with example secrets, unknown names in `.env` or values that contradict each other.

| Name | Default | Meaning |
|---|---|---|
| `PAIRING_CODE` | none, required | What you type into the app, at least 16 characters |
| `SESSION_SECRET` | none, required | Signs session tokens, at least 32 characters |
| `SESSION_TTL_SECONDS` | `900` | How long a token lasts |
| `HOST` | `127.0.0.1` | Address to listen on. Leave it unless the proxy runs on another machine. |
| `PORT` | `8787` | |
| `AI_PROVIDER` | `none` | `none`, `mock` or `openai` |
| `OPENAI_API_KEY` | empty | Needed for `openai` |
| `OPENAI_MODEL` | `gpt-6-luna` | If you change it, set both prices too |
| `OPENAI_IMAGE_DETAIL` | `high` | `low`, `high`, `original` or `auto` |
| `OPENAI_SUPPORTS_IMAGES` | `on` | Set to `off` for a model that reads text only |
| `PRICE_INPUT_USD_PER_MILLION` | `0.10` | Price of a million input tokens |
| `PRICE_OUTPUT_USD_PER_MILLION` | `0.50` | Price of a million output tokens |
| `DAILY_SPEND_LIMIT_USD` | `0.50` | A request that might exceed it is refused. Counted per UTC day. |
| `MAX_OUTPUT_TOKENS` | `16000` | Longest answer of the model |
| `PROVIDER_TIMEOUT_SECONDS` | `90` | Longest wait for the model, retry included |
| `MAX_BODY_BYTES` | `16000000` | Whole request, pictures in base64 |
| `MAX_IMAGES` | `10` | Pictures per request |
| `MAX_IMAGE_BYTES` | `2000000` | One picture |
| `MAX_IMAGE_PIXELS` | `12500000` | Width times height of one picture |
| `MAX_TEXTS` | `10` | Text inputs per request |
| `MAX_TEXT_CHARS` | `8000` | One text input |
| `MAX_NOTE_CHARS` | `1000` | The note |
| `DRAFTS_PER_MINUTE` | `10` | Food analyses, for the whole server |
| `LOOKUPS_PER_MINUTE` | `60` | Everything else, for the whole server |
| `FDC_API_KEY` | empty | Free key from [api.data.gov](https://api.data.gov/signup/). Without it food search is off. |
| `OPEN_FOOD_FACTS` | `on` | `on` or `off` |
| `HTTP_USER_AGENT` | `TrackerDiaryBackend/1.0 (contact not configured)` | Open Food Facts asks for a name, a version and a way to contact you |

## What a request costs

An estimate with the default model, at $0.10 per million input tokens and $0.50 per million output tokens (OpenAI's pricing page, read on 2026-12-27).

OpenAI counts one patch per 32 x 32 pixels, at most 2,500 patches per picture at detail `high`, times 1.2. Instructions and schema add about 3,100 tokens to every request, or 3,450 with seven pictures. The answer lengths are assumed.

One label photo, 1536 x 2048 pixels:

```
picture   48 x 64 = 3,072 patches, capped at 2,500, x 1.2 = 3,000 tokens
input     3,000 + 3,129 = 6,129 tokens x $0.10 / 1,000,000 = $0.000613
answer    800 tokens x $0.50 / 1,000,000                   = $0.000400
total     $0.001013, a tenth of a cent
```

One menu with seven phone screenshots, 1290 x 2796 pixels each:

```
pictures  41 x 88 = 3,608 patches, capped at 2,500, x 1.2 = 3,000 tokens, x 7 = 21,000 tokens
input     21,000 + 3,449 = 24,449 tokens x $0.10 / 1,000,000 = $0.002445
answer    40 dishes x 200 = 8,000 tokens x $0.50 / 1,000,000 = $0.004000
total     $0.006445, about two thirds of a cent
```

Two things can move these numbers. OpenAI's picture table does not list `gpt-6-luna`, so the 2,500 and the 1.2 come from its other current models. And if the model reasons before it answers, that is billed as output on top. The app gets the real token counts and cost with every draft.

The daily limit counts in memory, so a restart forgets it. Set a hard limit in your OpenAI project as well.

## What is kept, and where

On this server: nothing on disk, as long as the proxy in front of it is set up as described above. `npm start` runs Node without permission to write files. Finished drafts stay in memory for 10 minutes so a repeated request is not charged twice. Answers from the food databases stay for up to a day.

The log has one line per request: a random ID, the route, status, outcome, duration, model, token counts and the provider's error code. Pictures, notes, answers, search words, barcodes, session tokens and addresses are never logged.

At OpenAI: abuse monitoring logs for up to 30 days by default, and they can contain the picture, the note and the answer. The server sends `store: false`, which keeps OpenAI from saving the response for later use but does not remove those logs. Pictures are scanned for child abuse material, and a flagged picture can be kept for review. API data is not used for training unless the owner of the account opted in. All of this is from [OpenAI's data page](https://developers.openai.com/api/docs/guides/your-data), read on 2026-12-27.

USDA receives the search words and Open Food Facts receives the barcode. Both see the server's address and never the phone's.

## Not tried against the live services

The tests use made-up answers, and this code has never sent a request to OpenAI, USDA or Open Food Facts. Check these points with the first real key:

- OpenAI: the names `instructions`, `max_output_tokens`, `store` and `usage` in the Responses API, whether `gpt-6-luna` accepts this schema in strict mode and pictures at detail `high`, and how many tokens a picture really takes. `npm run check -- --live` covers all of it.
- USDA: saved real answers confirm the layout of search results for the "SR Legacy" data. The layout of a single food (`GET /v1/foods/{id}`) is a guess: the server reads two likely forms.
- Open Food Facts: how it reports a missing product, and the fields for quantity, countries and the last change. The server uses version 2 of their API, which is deprecated but documented with the field names it reads.

## Tests

```sh
npm install
npm test
npm run typecheck
```

`npm install` fetches TypeScript and the Node type definitions, which only the type check needs.
