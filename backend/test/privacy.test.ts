import assert from "node:assert/strict";
import { test } from "node:test";
import { Log, token } from "../src/log.ts";
import {
  FDC_KEY, OPENAI_KEY, PAIRING_CODE, SESSION_SECRET, WITH_OPENAI, draftBody, exampleDraft, image, json, openAiAnswer,
  openAiError, segment, withServer,
} from "./helpers.ts";

/** Each marker stands for one kind of content. None of them may appear in the log in any form. */
const MARKERS = {
  note: "MARKERNOTE", text: "MARKERTEXT", image: "MARKERIMAGE", requestId: "MARKERREQUESTID", inputId: "MARKERINPUT",
  unknownField: "MARKERFIELD", output: "MARKEROUTPUT", refusal: "MARKERREFUSAL", providerMessage: "MARKERPROVIDER",
  search: "MARKERSEARCH", foodName: "MARKERFOOD", wrongPairingCode: "MARKERPAIRING", path: "MARKERPATH", userAgent: "MARKERAGENT",
  secret: "MARKERSECRET", header: "MARKERHEADER",
};
const BARCODE = "4006381333931";

test("the log never contains content, credentials or addresses, whatever happens to a request", () =>
  withServer({ ...WITH_OPENAI, FDC_API_KEY: FDC_KEY, DRAFTS_PER_MINUTE: "600" }, async (server) => {
    const visit = (path: string) => server.call("GET", path, { headers: { "user-agent": MARKERS.userAgent, "x-forwarded-for": "203.0.113.7" } });
    const picture = image(MARKERS.inputId, { segments: [segment(0xfe, Buffer.from(MARKERS.image))] });
    const body = (changes: object = {}) =>
      draftBody({ note: MARKERS.note, inputs: [picture, { id: "ocr", type: "text", text: MARKERS.text }], ...changes });

    // Success and replay.
    const good = body({ request_id: `${MARKERS.requestId}-1` });
    const draft = exampleDraft(good.request_id, MARKERS.inputId);
    draft.candidates[0]!.name = MARKERS.output;
    server.internet.answer(() => openAiAnswer(draft, { model: `a model that saw ${MARKERS.output}` }));
    const first = await server.draft(good);
    assert.equal(first.body.extraction.model, "gpt-6-luna", "a strange model name is replaced by the configured one");
    assert.equal((await server.draft(good)).status, 200);

    // Every way a draft can fail.
    server.internet.answer(() => openAiAnswer({ meals: MARKERS.output }));
    await server.draft(body());
    server.internet.answer(() => openAiAnswer(`${MARKERS.output} {`));
    await server.draft(body());
    server.internet.answer(() => openAiAnswer({}, { output: [{ type: "message", content: [{ type: "refusal", refusal: MARKERS.refusal }] }] }));
    await server.draft(body());
    server.internet.answer(() => openAiError(400, `invalid ${MARKERS.providerMessage}`));
    await server.draft(body());
    server.internet.answer(() => { throw new Error(MARKERS.providerMessage); });
    await server.draft(body());
    await server.draft({ ...body(), [MARKERS.unknownField]: 1 });
    await server.draft(`{"note": "${MARKERS.note}" oops`);
    await server.draft(good, { token: `${MARKERS.secret}.${"x".repeat(43)}` });
    await server.draft({ ...good, note: `${MARKERS.note} changed` });

    // Lookups that work and that fail.
    server.internet.answer(() => json({ foods: [{ fdcId: 1, dataType: "Foundation", description: MARKERS.foodName, foodNutrients: [] }] }));
    assert.equal((await visit(`/v1/foods/search?q=${MARKERS.search}&locale=en`)).status, 200);
    await visit(`/v1/foods/search?q=${MARKERS.search}&profile=${MARKERS.search}`);
    server.internet.answer(() => json({ code: BARCODE, status: 1, product: { code: BARCODE, product_name: MARKERS.foodName } }));
    assert.equal((await visit(`/v1/products/${BARCODE}?market=UA`)).status, 200);
    await visit(`/${MARKERS.path}?q=${MARKERS.path}`);

    // Pairing.
    await server.call("POST", "/v1/sessions", { token: null, body: { pairing_code: MARKERS.wrongPairingCode } });
    const secondToken = await server.newToken();

    const log = server.logs.join("\n");
    assert.equal(server.logs.length, server.requests, "every request leaves one line");
    for (const [kind, marker] of Object.entries(MARKERS)) {
      assert.ok(!log.toUpperCase().includes(marker), `${kind} is in the log`);
      const encoded = Buffer.from(marker).toString("base64").slice(1, -4);
      assert.ok(!log.includes(encoded), `${kind} is in the log as base64`);
    }
    for (const secret of [OPENAI_KEY, FDC_KEY, PAIRING_CODE, SESSION_SECRET, server.token, secondToken, BARCODE]) {
      assert.ok(!log.includes(secret));
    }
    assert.doesNotMatch(log, /\d+\.\d+\.\d+\.\d+|::1|localhost/, "no addresses");
  }));

test("a line has the request ID, route, status, outcome, time and token counts, and nothing else", () =>
  withServer(WITH_OPENAI, async (server) => {
    const body = draftBody();
    server.internet.answer(() => openAiAnswer(exampleDraft(body.request_id)));
    const { headers } = await server.draft(body);
    const { ms, id, ...rest } = server.lastLog;
    assert.equal(id, headers.get("x-request-id"));
    assert.ok(Number.isInteger(ms));
    assert.deepEqual(rest, {
      time: "2026-12-27T12:00:00.000Z", route: "POST /v1/food-drafts", status: 200, outcome: "ok", model: "gpt-6-luna-2026-05-18",
      attempts: 1, input_tokens: 3000, output_tokens: 500, upstream_status: 200,
    });
    await server.draft(body);
    assert.equal(server.lastLog.outcome, "replayed");
    assert.equal(server.lastLog.input_tokens, undefined, "a replay costs nothing, so it counts nothing");
    await server.call("GET", "/v1/products/4006381333931?market=UA");
    assert.equal(server.lastLog.route, "GET /v1/products/{barcode}");
  }));

test("a bug is logged by type and place, answered without details, and its message is dropped", () =>
  withServer(WITH_OPENAI, async (server) => {
    server.internet.answer(() => { throw new Error("unused"); });
    // Break something inside the server that nobody planned for.
    const broken = JSON.parse;
    const body = JSON.stringify(draftBody({ note: "MARKERNOTE" }));
    let answer;
    try {
      JSON.parse = ((text: string, ...rest: []) => {
        if (text.includes("MARKERNOTE")) return new Proxy({}, { ownKeys() { throw new TypeError(`MARKERNOTE\n    at home`); } });
        return broken(text, ...rest);
      }) as typeof JSON.parse;
      answer = await server.draft(body);
    } finally {
      JSON.parse = broken;
    }
    assert.equal(answer.status, 500);
    assert.deepEqual(answer.body, { error: { code: "internal_error", reason: "unexpected" } });
    const crash = JSON.parse(server.logs.at(-2)!);
    assert.equal(crash.crash, "TypeError");
    assert.ok(crash.at.some((frame: string) => frame.includes("input.ts")), JSON.stringify(crash.at));
    assert.ok(!server.logs.join().includes("MARKERNOTE"));
    assert.ok(!server.logs.join().includes("at home"));
    assert.equal(server.lastLog.outcome, "internal_error");
  }));

test("a value that is not an identifier is replaced even if a future change passes it to the log", () => {
  assert.equal(token("gpt-6-luna"), "gpt-6-luna");
  assert.equal(token("GET /v1/products/{barcode}"), "GET /v1/products/{barcode}");
  assert.equal(token("two\nlines"), "?");
  assert.equal(token("з'їв рибу"), "?");
  assert.equal(token("x".repeat(81)), "?");

  const lines: string[] = [];
  const entry = { id: "a1", route: "unmatched", status: 200, outcome: "з'їв рибу", ms: 1 };
  new Log((line) => lines.push(line), () => 0).request(entry);
  assert.deepEqual(JSON.parse(lines[0]!), { ...entry, time: "1970-01-01T00:00:00.000Z", outcome: "?" });
});

test("a crash line keeps places and drops messages, even one that imitates a stack", () => {
  const lines: string[] = [];
  const log = new Log((line) => lines.push(line), () => 0);
  log.crash("id", "a thrown string");
  assert.deepEqual(JSON.parse(lines[0]!), { time: "1970-01-01T00:00:00.000Z", id: "id", crash: "string", at: [] });

  const imitating = new Error("MARKER\n    at MARKER (file:///MARKER.ts:1:1)");
  // The stack is written on first use. After that it keeps the old message, which can no longer be cut off by length.
  const reworded = new Error("MARKER\n    at MARKER");
  assert.ok(reworded.stack?.includes("MARKER"));
  reworded.message = "other";
  for (const error of [imitating, reworded]) log.crash("id", error);
  for (const line of lines.slice(1)) {
    assert.ok(!line.includes("MARKER"), line);
    assert.ok(JSON.parse(line).at[0].includes("privacy.test.ts"));
  }
});
