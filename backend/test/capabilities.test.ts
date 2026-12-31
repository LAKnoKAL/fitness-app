import assert from "node:assert/strict";
import { test } from "node:test";
import { type Settings, loadConfig } from "../src/config.ts";
import { costOf } from "../src/cost.ts";
import { buildPrompt } from "../src/drafts/prompt.ts";
import { type DraftRequest, REQUEST_MODES } from "../src/drafts/request.ts";
import { costCeiling, estimateInputTokens } from "../src/drafts/tokens.ts";
import {
  FDC_KEY, OPENAI_KEY, PAIRING_CODE, REQUIRED, SESSION_SECRET, WITH_OPENAI, draftBody, exampleDraft, openAiAnswer, withServer,
} from "./helpers.ts";

async function capabilities(settings: Settings): Promise<any> {
  let body: unknown;
  await withServer(settings, async (server) => {
    const answer = await server.call("GET", "/v1/capabilities");
    assert.equal(answer.status, 200);
    assert.equal(server.internet.calls.length, 0, "describing the server must not call anybody");
    body = answer.body;
  });
  return body;
}

test("with OpenAI the app learns the recipient, the price, the limits and what is kept", async () => {
  const { food_drafts: drafts, foods, products, limits, server_storage: storage } = await capabilities({
    ...WITH_OPENAI, FDC_API_KEY: FDC_KEY,
  });
  const { extraction_version: version, retention, ...rest } = drafts;
  const { at_most: ceiling, ...price } = rest.price;
  assert.deepEqual(Object.keys(ceiling), ["request_usd", "picture_usd", "text_usd", "thousand_characters_usd"]);
  assert.deepEqual({ ...rest, price }, {
    available: true, provider: "openai", recipient: "OpenAI (api.openai.com)", is_sample_data: false, model: "gpt-6-luna",
    supports_images: true, image_detail: "high", modes: ["menu", "log", "label", "correction"],
    price: { currency: "USD", input_per_million_tokens: "0.10", output_per_million_tokens: "0.50", checked_on: "2026-12-27" },
    spending: { daily_limit_usd: "0.500000", used_today_usd: "0.000000", resets_at: "2026-12-28T00:00:00.000Z" },
  });
  assert.match(version, /^food-draft-1\.[0-9a-f]{8}$/);
  assert.equal(retention.days, 30);
  assert.equal(retention.used_for_training, false);
  assert.match(retention.note, /up to 30 days[\s\S]*store: false[\s\S]*does not remove/);
  assert.equal(foods.available, true);
  assert.equal(foods.attribution.name, "USDA FoodData Central");
  assert.deepEqual(products, { available: true });
  assert.deepEqual(limits, {
    body_bytes: 16_000_000, images: 10, image_bytes: 2_000_000, image_pixels: 12_500_000, texts: 10, text_characters: 8000,
    note_characters: 1000, drafts_per_minute: 10, lookups_per_minute: 60, candidates: 60, answer_timeout_seconds: 90,
  });
  assert.deepEqual(storage, { on_disk: false, draft_replay_minutes: 10 });
});

test("sample data is marked as such and names no recipient", async () => {
  const { food_drafts: drafts } = await capabilities({ AI_PROVIDER: "mock" });
  assert.equal(drafts.provider, "mock");
  assert.equal(drafts.is_sample_data, true);
  assert.equal(drafts.recipient, null);
  assert.equal(drafts.retention.days, 0);
  assert.equal(drafts.price.checked_on, null);
});

test("what is switched off says only that", async () => {
  const body = await capabilities({ OPEN_FOOD_FACTS: "off" });
  assert.deepEqual(body.food_drafts, { available: false });
  assert.deepEqual(body.foods, { available: false });
  assert.deepEqual(body.products, { available: false });
  assert.equal(body.limits.answer_timeout_seconds, null);
});

test("the operator's own price is not presented as a checked one", async () => {
  const settings = { ...WITH_OPENAI, PRICE_INPUT_USD_PER_MILLION: "0.20", PRICE_OUTPUT_USD_PER_MILLION: "0.50" };
  const { price } = (await capabilities(settings)).food_drafts;
  assert.deepEqual([price.input_per_million_tokens, price.checked_on], ["0.20", null]);
});

test("no request is held at more than the parts the app adds up beforehand", () => {
  const { ai } = loadConfig({ ...REQUIRED, ...WITH_OPENAI });
  assert.ok(ai);
  const ceiling = costCeiling(ai);
  let seed = 7;
  const upTo = (limit: number) => (seed = (seed * 48_271) % 2_147_483_647) % (limit + 1);
  for (let round = 0; round < 400; round++) {
    const pictures = upTo(7), texts = upTo(3), note = upTo(1) ? "а".repeat(1 + upTo(999)) : null;
    const inputs: DraftRequest["inputs"] = [
      ...Array.from({ length: pictures }, (_, index) => ({
        id: `img-${index}`, type: "image_jpeg" as const, base64: "", width: 1 + upTo(4000), height: 1 + upTo(4000),
      })),
      ...Array.from({ length: texts }, (_, index) => ({ id: `text-${index}`, type: "text" as const, text: "б".repeat(upTo(8000)) })),
    ];
    const request: DraftRequest = {
      requestId: crypto.randomUUID(), mode: REQUEST_MODES[upTo(3)]!, locale: "uk", note, inputs, fingerprint: "",
    };
    const input = estimateInputTokens(request, buildPrompt(request, ai.imageDetail, "0".repeat(24)), ai.imageDetail);
    const held = costOf({ input, output: ai.maxOutputTokens }, ai.price);
    const characters = (note?.length ?? 0) + inputs.reduce((sum, item) => sum + (item.type === "text" ? item.text.length : 0), 0);
    const most = ceiling.request + pictures * ceiling.picture + texts * ceiling.text
      + Math.ceil(characters / 1000) * ceiling.thousandCharacters;
    assert.ok(held <= most, `${held} is more than ${most} for ${pictures} pictures and ${texts} texts`);
  }
});

test("spending moves with every paid draft", () =>
  withServer(WITH_OPENAI, async (server) => {
    const body = draftBody();
    server.internet.answer(() => openAiAnswer(exampleDraft(body.request_id)));
    const { usage } = (await server.draft(body)).body;
    // 3,000 input and 500 output tokens, as the fake provider reports.
    assert.equal(usage.cost_usd, "0.000550");
    const { spending } = (await server.call("GET", "/v1/capabilities")).body.food_drafts;
    assert.equal(spending.used_today_usd, "0.000550");
  }));

test("no secret is ever part of the answer", async () => {
  const text = JSON.stringify(await capabilities({ ...WITH_OPENAI, FDC_API_KEY: FDC_KEY }));
  for (const secret of [OPENAI_KEY, FDC_KEY, PAIRING_CODE, SESSION_SECRET]) assert.ok(!text.includes(secret));
});
