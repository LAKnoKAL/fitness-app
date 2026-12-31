import assert from "node:assert/strict";
import { test } from "node:test";
import { createBackend } from "../src/app.ts";
import { loadConfig } from "../src/config.ts";
import { costOf, formatUsd, microToPico, parseMicroUsd } from "../src/cost.ts";
import { ExpiringMap, RateLimiter } from "../src/limits.ts";
import { FDC_KEY, FakeClock, REQUIRED } from "./helpers.ts";

test("expired entries really leave memory, and the map never grows past its cap", () => {
  const clock = new FakeClock();
  const map = new ExpiringMap<string>(3, clock.now);
  map.set("short", "a", 1000);
  map.set("long", "b", 5000);
  clock.advance(1);
  assert.equal(map.get("short"), undefined);
  assert.equal(map.size, 2);
  map.removeExpired();
  assert.equal(map.size, 1);
  assert.equal(map.get("long"), "b");

  for (const key of ["c", "d"]) map.set(key, key, 5000);
  map.set("long", "renewed", 5000);
  map.set("e", "e", 5000);
  assert.equal(map.size, 3);
  assert.equal(map.get("c"), undefined, "the oldest goes first");
  assert.equal(map.get("long"), "renewed");
});

test("a running server clears every store once a minute", (t) => {
  t.mock.timers.enable({ apis: ["setInterval"] });
  const cleared = t.mock.method(ExpiringMap.prototype, "removeExpired");
  const server = createBackend(loadConfig({ ...REQUIRED, AI_PROVIDER: "mock", FDC_API_KEY: FDC_KEY }), { writeLog: () => {} });
  t.mock.timers.tick(59_000);
  assert.equal(cleared.mock.callCount(), 0);
  t.mock.timers.tick(1000);
  assert.equal(cleared.mock.callCount(), 4, "drafts, food searches, foods and products");
  server.emit("close");
  t.mock.timers.tick(120_000);
  assert.equal(cleared.mock.callCount(), 4, "a stopped server leaves no timer behind");
});

test("the rate limiter counts a sliding window", () => {
  const clock = new FakeClock();
  const limiter = new RateLimiter(2, 60_000, clock.now);
  assert.equal(limiter.take(), 0);
  clock.advance(30);
  assert.equal(limiter.take(), 0);
  assert.equal(limiter.take(), 30);
  clock.advance(29.5);
  assert.equal(limiter.take(), 1, "never tells anybody to come back in zero seconds");
  clock.advance(0.5);
  assert.equal(limiter.take(), 0);
  assert.equal(limiter.take(), 30, "refused attempts take no slot");
});

test("money is counted in whole numbers", () => {
  assert.equal(parseMicroUsd("0.10"), 100_000);
  assert.equal(parseMicroUsd("12"), 12_000_000);
  assert.equal(parseMicroUsd("0.000001"), 1);
  for (const text of ["", ".5", "1.", "-1", "1e3", "0,10", "0.0000001", "1234"]) assert.equal(parseMicroUsd(text), null, text);
  // $0.10 per million tokens is 100,000 picodollars per token.
  const price = { inputPerToken: 100_000, outputPerToken: 500_000 };
  assert.equal(costOf({ input: 3, output: 1 }, price), 800_000);
  assert.equal(formatUsd(800_000), "0.000001", "rounded up");
  assert.equal(formatUsd(0), "0.000000");
  assert.equal(formatUsd(microToPico(1_234_567)), "1.234567");
});
