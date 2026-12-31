import assert from "node:assert/strict";
import { connect } from "node:net";
import { test } from "node:test";
import { PAIRING_CODE, SESSION_SECRET, WITH_OPENAI, draftBody, image, until, withServer } from "./helpers.ts";
import { Sessions } from "../src/session.ts";

const PROTECTED: [method: string, path: string][] = [
  ["GET", "/v1/capabilities"], ["POST", "/v1/food-drafts"], ["GET", "/v1/foods/search?q=egg"], ["GET", "/v1/foods/1"],
  ["GET", "/v1/products/4006381333931"],
];

/** Sends raw bytes and returns everything the server says until it closes the connection. */
function raw(url: string, text: string): Promise<string> {
  return new Promise((resolve, reject) => {
    const { hostname, port } = new URL(url);
    let answer = "";
    const socket = connect(Number(port), hostname, () => socket.write(text));
    socket.on("data", (chunk) => (answer += chunk));
    socket.on("close", () => resolve(answer));
    socket.on("error", reject);
    socket.setTimeout(5000, () => socket.destroy(new Error("the server kept the connection open")));
  });
}

test("only health works without a token", () =>
  withServer(WITH_OPENAI, async (server) => {
    const health = await server.call("GET", "/v1/health", { token: null });
    assert.deepEqual([health.status, health.body], [200, { status: "ok" }]);
    for (const [method, path] of PROTECTED) {
      const options = method === "POST" ? { body: draftBody() } : {};
      const answer = await server.call(method, path, { ...options, token: null });
      assert.equal(answer.status, 401, path);
      assert.deepEqual(answer.body, { error: { code: "unauthorized", reason: "missing_token" } });
    }
    assert.equal(server.internet.calls.length, 0);
  }));

test("forged, altered and foreign tokens are refused", () =>
  withServer(WITH_OPENAI, async (server) => {
    const [payload = "", signature = ""] = server.token.split(".");
    const claims = JSON.parse(Buffer.from(payload, "base64url").toString());
    const longer = Buffer.from(JSON.stringify({ ...claims, exp: claims.exp + 1e9 })).toString("base64url");
    const elsewhere = new Sessions({
      secret: `${SESSION_SECRET}x`, pairingCode: PAIRING_CODE, ttlSeconds: 900, now: server.clock.now,
    }).open(PAIRING_CODE).token;
    const lastCharacter = signature.endsWith("A") ? "B" : "A";
    for (const token of [`${longer}.${signature}`, `${payload}.${signature.slice(0, -2)}${lastCharacter}${lastCharacter}`, elsewhere]) {
      assert.equal((await server.call("GET", "/v1/capabilities", { token })).body.error.reason, "invalid_token");
    }
    for (const token of ["", "x", payload, `${payload}.`, `${server.token}.more`, `${"x".repeat(400)}.${signature}`]) {
      assert.equal((await server.call("GET", "/v1/capabilities", { token })).body.error.reason, "missing_token");
    }
    const basic = await server.call("GET", "/v1/capabilities", { headers: { authorization: `Basic ${server.token}` } });
    assert.equal(basic.status, 401);
    assert.equal((await server.call("GET", "/v1/capabilities")).status, 200);
  }));

test("a wrong pairing code is refused, and guessing is slowed down", () =>
  withServer({}, async (server) => {
    const pair = (code: unknown, extra: object = {}) =>
      server.call("POST", "/v1/sessions", { token: null, body: { pairing_code: code, ...extra } });
    // Starting the server used one of the ten attempts per minute.
    const attempts = [PAIRING_CODE.slice(0, -1), `${PAIRING_CODE}1`, PAIRING_CODE.toLowerCase(), "", "x".repeat(500)];
    for (const code of attempts) {
      assert.deepEqual((await pair(code)).body, { error: { code: "unauthorized", reason: "wrong_pairing_code" } });
    }
    assert.equal((await pair(12)).body.error.reason, "expected_text");
    assert.equal((await pair(PAIRING_CODE, { device: "x" })).body.error.reason, "unknown_field");
    assert.equal((await pair("x".repeat(2000))).body.error.code, "too_large");
    assert.equal((await pair("wrong")).status, 401);
    const blocked = await pair(PAIRING_CODE);
    assert.equal(blocked.status, 429, "even the right code has to wait now");
    assert.equal(blocked.headers.get("retry-after"), "60");
    server.clock.advance(60);
    assert.equal((await pair(PAIRING_CODE)).status, 200);
  }));

test("lookups share a limit per minute", () =>
  withServer({ LOOKUPS_PER_MINUTE: "2" }, async (server) => {
    await server.call("GET", "/v1/capabilities");
    await server.call("GET", "/v1/capabilities");
    const limited = await server.call("GET", "/v1/products/4006381333931");
    assert.deepEqual(limited.body.error, { code: "rate_limited", reason: "too_many_requests", retry_after_seconds: 60 });
  }));

test("unknown paths, methods and parameters are refused", () =>
  withServer({ FDC_API_KEY: "testfdckey" }, async (server) => {
    const unknown: [string, string][] = [
      ["GET", "/"], ["GET", "/v1"], ["GET", "/v1/food-drafts"], ["DELETE", "/v1/capabilities"], ["PUT", "/v1/sessions"], ["GET", "/v1/foods/"],
      ["GET", "/v1/foods/1/more"], ["GET", "/v1/products/%2e%2e"], ["GET", "/v1/health/"], ["OPTIONS", "/v1/food-drafts"], ["GET", "/.env"],
    ];
    for (const [method, path] of unknown) {
      const answer = await server.call(method, path);
      assert.equal(answer.status, 404, `${method} ${path}`);
      assert.deepEqual(answer.body, { error: { code: "not_found", reason: "no_such_route" } });
    }
    assert.equal((await server.call("GET", "/v1/foods/search?q=egg&weight=80")).body.error.field, "weight");
    assert.equal((await server.call("GET", "/v1/foods/1?weight=80")).body.error.field, "weight");
    assert.equal((await server.call("GET", "/v1/products/4006381333931?weight=80")).body.error.field, "weight");
    assert.equal((await server.call("GET", "/v1/products/4006381333931?market=Ukraine")).body.error.field, "market");
    assert.equal(server.internet.calls.length, 0);
  }));

test("every answer has the security headers and none has details about the software", () =>
  withServer(WITH_OPENAI, async (server) => {
    const answers = [
      await server.call("GET", "/v1/health", { token: null }), await server.call("GET", "/nowhere"), await server.call("GET", "/v1/capabilities"),
      await server.draft("{"),
    ];
    for (const { headers } of answers) {
      assert.equal(headers.get("content-type"), "application/json; charset=utf-8");
      assert.equal(headers.get("cache-control"), "no-store");
      assert.equal(headers.get("x-content-type-options"), "nosniff");
      assert.equal(headers.get("content-security-policy"), "default-src 'none'; frame-ancestors 'none'");
      assert.equal(headers.get("referrer-policy"), "no-referrer");
      assert.match(headers.get("x-request-id") ?? "", /^[\w-]{12}$/);
      assert.equal(headers.get("x-powered-by"), null);
      assert.equal(headers.get("server"), null);
      assert.equal(headers.get("access-control-allow-origin"), null, "no web page may read this");
    }
  }));

test("broken HTTP and oversized headers are cut off before any route runs", () =>
  withServer(WITH_OPENAI, async (server) => {
    assert.match(await raw(server.url, "NONSENSE\r\n\r\n"), /^HTTP\/1\.1 400 /);
    assert.match(await raw(server.url, `GET /v1/health HTTP/1.1\r\nHost: x\r\nX-Long: ${"a".repeat(9000)}\r\n\r\n`), /^HTTP\/1\.1 431 /);
    assert.match(await raw(server.url, "GET /v1/health HTTP/1.1\r\nConnection: close\r\n\r\n"), /^HTTP\/1\.1 400 /, "no Host header");
    const absolute = "GET http://elsewhere.test/v1/health HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n";
    assert.match(await raw(server.url, absolute), /^HTTP\/1\.1 404 /);
  }));

test("a declared size over the limit is refused before anything is uploaded", () =>
  withServer(WITH_OPENAI, async (server) => {
    const headers = `POST /v1/food-drafts HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer ${server.token}\r\n` +
      "Content-Type: application/json\r\nContent-Length: 99000000\r\n\r\n";
    const { hostname, port } = new URL(server.url);
    const answer = await new Promise<string>((resolve, reject) => {
      const socket = connect(Number(port), hostname, () => socket.write(headers));
      socket.once("data", (chunk) => { resolve(String(chunk)); socket.destroy(); });
      socket.setTimeout(2000, () => reject(new Error("no answer")));
    });
    assert.match(answer, /^HTTP\/1\.1 413 /);
  }));

test("slow clients and idle connections have deadlines", () =>
  withServer({}, async ({ server }) => {
    assert.equal(server.headersTimeout, 10_000);
    assert.equal(server.requestTimeout, 180_000);
    assert.equal(server.keepAliveTimeout, 130_000);
    assert.equal(server.maxConnections, 100);
    assert.equal(server.maxHeadersCount, 50);
  }));

test("an upload that stops halfway is dropped and never analysed", () =>
  withServer(WITH_OPENAI, async (server) => {
    const body = JSON.stringify(draftBody({ inputs: [image("front")] }));
    const { hostname, port } = new URL(server.url);
    await new Promise<void>((resolve) => {
      const socket = connect(Number(port), hostname, () => {
        socket.write(
          `POST /v1/food-drafts HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer ${server.token}\r\n` +
            `Content-Type: application/json\r\nContent-Length: ${body.length}\r\n\r\n${body.slice(0, 50)}`,
          () => setTimeout(() => socket.destroy(), 30),
        );
      });
      socket.on("close", () => resolve());
    });
    await until(() => server.logs.length > 0);
    assert.equal(server.lastLog.outcome, "client_gone");
    assert.equal(server.lastLog.reason, "upload_interrupted");
    assert.equal(server.internet.calls.length, 0);
  }));

test("parts that are not configured say so", () =>
  withServer({ OPEN_FOOD_FACTS: "off" }, async (server) => {
    const answers = {
      food_analysis_off: await server.draft(draftBody()), food_search_off: await server.call("GET", "/v1/foods/search?q=egg"),
      product_lookup_off: await server.call("GET", "/v1/products/4006381333931"),
    };
    for (const [reason, { status, body }] of Object.entries(answers)) {
      assert.equal(status, 501);
      assert.deepEqual(body, { error: { code: "not_configured", reason } });
    }
    assert.equal((await server.call("GET", "/v1/foods/1")).status, 501);
    const { body } = await server.call("GET", "/v1/capabilities");
    assert.deepEqual([body.food_drafts, body.foods, body.products], [{ available: false }, { available: false }, { available: false }]);
  }));
