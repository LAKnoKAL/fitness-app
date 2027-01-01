import assert from "node:assert/strict";
import { test } from "node:test";
import { imageTokens } from "../src/drafts/tokens.ts";
import {
  PAIRING_CODE, type RecordedCall, WITH_OPENAI, draftBody, exampleDraft, image, neverAnswer, openAiAnswer, openAiError, until,
  withServer,
} from "./helpers.ts";

const MANY = { ...WITH_OPENAI, DRAFTS_PER_MINUTE: "600" };
const requestIdOf = (call: RecordedCall) => /request_id: (\S+)/.exec(call.body.instructions)?.[1] ?? "";
const goodAnswer = (call: RecordedCall) => openAiAnswer(exampleDraft(requestIdOf(call)));

/** An answer that arrives when the test says so. */
function heldAnswer() {
  const { promise, resolve } = Promise.withResolvers<void>();
  const answer = async (call: RecordedCall) => {
    await promise;
    return goodAnswer(call);
  };
  return { answer, release: resolve };
}

test("five identical requests at the same moment cost one call", () =>
  withServer(MANY, async (server) => {
    const { answer, release } = heldAnswer();
    server.internet.answer(answer);
    const body = draftBody();
    const running = Array.from({ length: 5 }, () => server.draft(body));
    await until(() => server.internet.calls.length > 0);
    // Give the four others time to arrive while the first is still waiting.
    await new Promise((resolve) => setTimeout(resolve, 50));
    release();
    const answers = await Promise.all(running);
    assert.equal(server.internet.calls.length, 1);
    for (const { status, body: reply } of answers) {
      assert.equal(status, 200);
      assert.deepEqual(reply, answers[0]?.body);
    }
    assert.equal(answers.filter(({ headers }) => headers.get("idempotency-replayed") === "true").length, 4);
  }));

test("a repeat gets the stored draft for ten minutes, even with its fields in another order", () =>
  withServer(MANY, async (server) => {
    server.internet.answer(goodAnswer);
    const { request_id, mode, locale, inputs } = draftBody();
    const first = await server.draft({ request_id, mode, locale, inputs });
    assert.equal(first.headers.get("idempotency-replayed"), null);
    server.clock.advance(9 * 60);
    const repeat = await server.draft({ inputs, locale, mode, note: "", request_id });
    assert.deepEqual(repeat.body, first.body);
    assert.equal(repeat.headers.get("idempotency-replayed"), "true");
    assert.equal(server.internet.calls.length, 1);

    server.clock.advance(61);
    await server.draft({ request_id, mode, locale, inputs });
    assert.equal(server.internet.calls.length, 2, "after ten minutes the result is gone");
  }));

test("the same request ID with other content is a conflict, before, during and after the call", () =>
  withServer(MANY, async (server) => {
    const { answer, release } = heldAnswer();
    server.internet.answer(answer);
    const body = draftBody();
    const running = server.draft(body);
    await until(() => server.internet.calls.length > 0);
    const changes = [
      { note: "інша" }, { mode: "log" }, { locale: "en" }, { inputs: [image("back")] },
      { inputs: [image("front", { width: 641 })] }, { inputs: [image("front"), image("back")] },
    ];
    for (const change of changes) {
      const { status, body: reply } = await server.draft({ ...body, ...change });
      assert.equal(status, 409);
      assert.deepEqual(reply, { error: { code: "conflict", reason: "request_id_reused" } });
    }
    release();
    assert.equal((await running).status, 200);
    assert.equal((await server.draft({ ...body, note: "інша" })).status, 409);
    assert.equal(server.internet.calls.length, 1);
  }));

test("a repeat after the token was renewed is not paid twice", () =>
  withServer(MANY, async (server) => {
    server.internet.answer(goodAnswer);
    const body = draftBody();
    await server.draft(body);
    const token = await server.newToken();
    const again = await server.draft(body, { token });
    assert.equal(again.status, 200);
    assert.equal(again.headers.get("idempotency-replayed"), "true");
    assert.equal((await server.draft({ ...body, note: "інша" }, { token })).status, 409, "the ID stays bound to its content");
    assert.equal(server.internet.calls.length, 1);
  }));

test("after a temporary failure the same request may try again, but only with the same content", () =>
  withServer(MANY, async (server) => {
    const body = draftBody();
    server.internet.answer(() => openAiError(502, "bad_gateway"), goodAnswer);
    assert.equal((await server.draft(body)).body.error.code, "provider_unavailable");
    assert.equal((await server.draft({ ...body, note: "інша" })).status, 409);
    assert.equal((await server.draft(body)).status, 200);
    assert.equal(server.internet.calls.length, 2);
  }));

test("a refusal is final for its request ID", () =>
  withServer(MANY, async (server) => {
    const refusal = [{ type: "message", content: [{ type: "refusal", refusal: "no" }] }];
    server.internet.answer(() => openAiAnswer({}, { output: refusal }));
    const body = draftBody();
    assert.equal((await server.draft(body)).body.error.code, "refused");
    assert.equal((await server.draft(body)).body.error.code, "refused");
    assert.equal(server.internet.calls.length, 1);
  }));

test("a phone that hangs up does not lose the draft: the repeat gets the running result", () =>
  withServer(MANY, async (server) => {
    const { answer, release } = heldAnswer();
    server.internet.answer(answer);
    const body = draftBody();
    const cancel = new AbortController();
    const dropped = fetch(`${server.url}/v1/food-drafts`, {
      method: "POST", body: JSON.stringify(body), signal: cancel.signal,
      headers: { "content-type": "application/json", authorization: `Bearer ${server.token}` },
    });
    await until(() => server.internet.calls.length > 0);
    cancel.abort();
    await assert.rejects(dropped);
    await until(() => server.closedConnections > 0);
    const repeat = server.draft(body);
    release();
    assert.equal((await repeat).status, 200);
    assert.equal(server.internet.calls.length, 1);
    assert.ok(server.logs.some((line) => line.includes("client_gone")));
  }));

test("more than four different calls at once have to wait", () =>
  withServer(MANY, async (server) => {
    const { answer, release } = heldAnswer();
    server.internet.answer(answer);
    const running = Array.from({ length: 4 }, () => server.draft(draftBody()));
    await until(() => server.internet.calls.length === 4);
    const fifth = await server.draft(draftBody());
    assert.deepEqual(fifth.body.error, { code: "rate_limited", reason: "too_many_running", retry_after_seconds: 10 });
    release();
    for (const { status } of await Promise.all(running)) assert.equal(status, 200);
    assert.equal((await server.draft(draftBody())).status, 200);
  }));

test("drafts per minute are limited and the answer says when to come back", () =>
  withServer({ ...WITH_OPENAI, DRAFTS_PER_MINUTE: "3" }, async (server) => {
    server.internet.answer(goodAnswer);
    for (let count = 0; count < 3; count++) {
      assert.equal((await server.draft(draftBody())).status, 200);
      server.clock.advance(10);
    }
    const limited = await server.draft(draftBody());
    assert.equal(limited.status, 429);
    assert.deepEqual(limited.body.error, { code: "rate_limited", reason: "too_many_requests", retry_after_seconds: 30 });
    assert.equal(limited.headers.get("retry-after"), "30");
    assert.equal(server.internet.calls.length, 3);
    server.clock.advance(30);
    assert.equal((await server.draft(draftBody())).status, 200);
  }));

/** One full answer is $0.008, and the input estimate adds less than a tenth of a cent. */
const TWO_CALLS = { ...MANY, DAILY_SPEND_LIMIT_USD: "0.0100" };

test("the daily ceiling counts what calls really cost and stops before the first one that might not fit", () =>
  withServer(TWO_CALLS, async (server) => {
    // 4,000 output tokens cost $0.002 and 3,000 input tokens $0.0003.
    const usage = { input_tokens: 3000, output_tokens: 4000 };
    server.internet.answer((call) => openAiAnswer(exampleDraft(requestIdOf(call)), { usage }));
    const first = await server.draft(draftBody());
    assert.equal(first.body.usage.cost_usd, "0.002300");
    const { body: capabilities } = await server.call("GET", "/v1/capabilities");
    assert.equal(capabilities.food_drafts.spending.used_today_usd, "0.002300");
    assert.equal(capabilities.food_drafts.spending.resets_at, "2026-12-28T00:00:00.000Z");

    const second = await server.draft(draftBody());
    assert.equal(second.status, 402);
    assert.deepEqual(second.body.error, { code: "spend_limit", reason: "daily_limit", retry_after_seconds: 12 * 3600 });
    assert.equal(server.internet.calls.length, 1, "the second request must not reach the provider");

    server.clock.advance(12 * 3600);
    const tomorrow = await server.draft(draftBody(), { token: await server.newToken() });
    assert.equal(tomorrow.status, 200);
  }));

test("a call that runs over midnight does not change the new day", () =>
  withServer({ ...MANY, SESSION_TTL_SECONDS: "3600" }, async (server) => {
    server.clock.advance(11.9 * 3600);
    await server.renewToken();
    const { answer, release } = heldAnswer();
    server.internet.answer(answer);
    const running = server.draft(draftBody());
    await until(() => server.internet.calls.length === 1);
    server.clock.advance(0.2 * 3600);
    release();
    assert.equal((await running).status, 200);
    const { spending } = (await server.call("GET", "/v1/capabilities")).body.food_drafts;
    assert.equal(spending.used_today_usd, "0.000000");
    assert.equal(spending.resets_at, "2026-12-29T00:00:00.000Z");
  }));

test("two calls at once cannot slip under the ceiling together", () =>
  withServer(TWO_CALLS, async (server) => {
    const { answer, release } = heldAnswer();
    server.internet.answer(answer);
    const running = server.draft(draftBody());
    await until(() => server.internet.calls.length === 1);
    assert.equal((await server.draft(draftBody())).body.error.code, "spend_limit");
    release();
    assert.equal((await running).status, 200);
    assert.equal((await server.draft(draftBody())).status, 200, "the cheap answer gave the reserved money back");
  }));

test("a call with an unknown outcome counts in full, a rejected one counts nothing", () =>
  withServer({ ...TWO_CALLS, PROVIDER_TIMEOUT_SECONDS: "1" }, async (server) => {
    const used = async () => (await server.call("GET", "/v1/capabilities")).body.food_drafts.spending.used_today_usd;
    server.internet.answer(() => openAiError(401, "invalid_api_key"));
    await server.draft(draftBody());
    assert.equal(await used(), "0.000000");

    server.internet.answer(() => { throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ECONNREFUSED" } }); });
    await server.draft(draftBody());
    assert.equal(await used(), "0.000000");

    server.internet.answer(neverAnswer);
    assert.equal((await server.draft(draftBody())).body.error.code, "timeout");
    assert.ok(Number(await used()) > 0.008, "a timeout may have been billed");
    assert.equal((await server.draft(draftBody())).body.error.code, "spend_limit");
  }));

test("an answer without usage counts in full too", () =>
  withServer(TWO_CALLS, async (server) => {
    server.internet.answer((call) => openAiAnswer(exampleDraft(requestIdOf(call)), { usage: undefined }));
    const { body } = await server.draft(draftBody());
    assert.equal(body.usage.input_tokens, null);
    assert.ok(Number(body.usage.cost_usd) > 0.008);
    assert.equal((await server.draft(draftBody())).body.error.code, "spend_limit");
  }));

test("picture tokens follow the published patch rule", () => {
  assert.equal(imageTokens(1024, 1024, "high"), 1229, "the worked example in OpenAI's documentation");
  assert.equal(imageTokens(32, 33, "high"), 3, "a started patch counts as a whole one");
  assert.equal(imageTokens(1290, 2796, "high"), 3000, "a phone screenshot reaches the limit of 2,500 patches");
  assert.equal(imageTokens(4032, 3024, "original"), 12_000);
});

test("a pairing code opens a session that ends after fifteen minutes", () =>
  withServer(MANY, async (server) => {
    server.internet.answer(goodAnswer);
    const opened = await server.call("POST", "/v1/sessions", { token: null, body: { pairing_code: ` ${PAIRING_CODE}\n` } });
    assert.equal(opened.status, 200);
    assert.equal(opened.body.token_type, "Bearer");
    assert.equal(opened.body.expires_in, 900);
    assert.equal(opened.body.expires_at, "2026-12-27T12:15:00.000Z");
    const { token } = opened.body;
    server.clock.advance(899);
    assert.equal((await server.draft(draftBody(), { token })).status, 200);
    server.clock.advance(1);
    const late = await server.draft(draftBody(), { token });
    assert.equal(late.status, 401);
    assert.equal(late.headers.get("www-authenticate"), "Bearer");
    assert.deepEqual(late.body, { error: { code: "unauthorized", reason: "expired_token" } });
    assert.equal(server.internet.calls.length, 1);
  }));

test("cancelling stops the call to the provider, and the same content may be sent again", () =>
  withServer(MANY, async (server) => {
    server.internet.answer(neverAnswer);
    const body = draftBody();
    const waiting = server.draft(body);
    await until(() => server.internet.calls.length > 0);
    const cancelled = await server.call("DELETE", `/v1/food-drafts/${body.request_id.toUpperCase()}`);
    assert.deepEqual(cancelled.body, { cancelled: true });
    assert.equal(server.internet.calls[0]?.init.signal?.aborted, true);
    const answer = await waiting;
    assert.equal(answer.status, 504);
    assert.equal(answer.body.error.reason, "cancelled");

    server.internet.answer(goodAnswer);
    assert.equal((await server.draft(body)).status, 200);
    const late = await server.call("DELETE", `/v1/food-drafts/${body.request_id}`);
    assert.deepEqual(late.body, { cancelled: false }, "nothing is running any more");
  }));

test("cancelling still works after the token was renewed", () =>
  withServer(MANY, async (server) => {
    server.internet.answer(neverAnswer);
    const body = draftBody();
    const waiting = server.draft(body);
    await until(() => server.internet.calls.length > 0);
    const token = await server.newToken();
    const stranger = await server.call("DELETE", `/v1/food-drafts/${crypto.randomUUID()}`, { token });
    assert.deepEqual(stranger.body, { cancelled: false });
    const cancelled = await server.call("DELETE", `/v1/food-drafts/${body.request_id}`, { token });
    assert.deepEqual(cancelled.body, { cancelled: true });
    assert.equal((await waiting).body.error.reason, "cancelled");
  }));
