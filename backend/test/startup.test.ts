import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { ConfigError, type Settings, loadConfig, readSettings } from "../src/config.ts";
import { runCheck } from "../src/operatorCheck.ts";
import { FakeInternet, OPENAI_KEY, PAIRING_CODE, REQUIRED, SESSION_SECRET, WITH_OPENAI, openAiAnswer, openAiError, until } from "./helpers.ts";

const root = fileURLToPath(new URL("..", import.meta.url));
const example = readFileSync(join(root, ".env.example"), "utf8");

function problemsOf(settings: Settings): string {
  try {
    loadConfig(settings);
    return "";
  } catch (error) {
    assert.ok(error instanceof ConfigError);
    return error.problems.join("\n");
  }
}

test("defaults are safe: loopback only, no analysis, nothing paid", () => {
  const config = loadConfig(REQUIRED);
  assert.equal(config.host, "127.0.0.1");
  assert.equal(config.ai, null);
  assert.equal(config.fdcApiKey, null);
  assert.deepEqual(config.notices, []);
});

test("the default model comes with its own price, another model needs one", () => {
  const { ai } = loadConfig({ ...REQUIRED, ...WITH_OPENAI });
  assert.equal(ai?.model, "gpt-6-luna");
  assert.deepEqual(ai.priceText, { input: "0.10", output: "0.50", checkedOn: "2026-12-27" });
  assert.deepEqual(ai.price, { inputPerToken: 100_000, outputPerToken: 500_000 });
  const other = { ...REQUIRED, ...WITH_OPENAI, OPENAI_MODEL: "gpt-5.6-luna" };
  assert.match(problemsOf(other), /set both PRICE_ settings/);
  assert.match(problemsOf({ ...other, PRICE_INPUT_USD_PER_MILLION: "0.20" }), /set both PRICE_ settings/);
  const priced = loadConfig({ ...other, PRICE_INPUT_USD_PER_MILLION: "0.20", PRICE_OUTPUT_USD_PER_MILLION: "1.20" });
  assert.deepEqual(priced.ai?.priceText, { input: "0.20", output: "1.20", checkedOn: null });
});

test("incoherent settings are refused, all of them at once and without repeating secrets", () => {
  const cases: [Settings, RegExp][] = [
    [{}, /PAIRING_CODE is missing[\s\S]*SESSION_SECRET is missing/],
    [{ ...REQUIRED, PAIRING_CODE: "short" }, /at least 16/],
    [{ ...REQUIRED, SESSION_SECRET: "x".repeat(31) }, /at least 32/],
    [{ PAIRING_CODE: SESSION_SECRET, SESSION_SECRET }, /must differ/],
    [{ ...REQUIRED, AI_PROVIDER: "openai" }, /OPENAI_API_KEY is required/],
    [{ ...REQUIRED, AI_PROVIDER: "openai", OPENAI_API_KEY: "your-key-here" }, /does not look like a real key/],
    [{ ...REQUIRED, AI_PROVIDER: "gemini" }, /none, mock, openai/],
    [{ ...REQUIRED, PORT: "eighty" }, /PORT must be a whole number/],
    [{ ...REQUIRED, PORT: "70000" }, /PORT must be a whole number/],
    [{ ...REQUIRED, DAILY_SPEND_LIMIT_USD: "lots" }, /amount in dollars/],
    [{ ...REQUIRED, ...WITH_OPENAI, DAILY_SPEND_LIMIT_USD: "0.001" }, /below 0\.008000/],
    [{ ...REQUIRED, MAX_IMAGE_BYTES: "15000000" }, /MAX_BODY_BYTES is too small/],
    [{ ...REQUIRED, OPENAI_IMAGE_DETAIL: "best" }, /low, high, original, auto/],
    [{ ...REQUIRED, HTTP_USER_AGENT: "Tracker\r\nX-Injected: 1" }, /plain ASCII/],
    [{ ...REQUIRED, FDC_API_KEY: "not a key" }, /FDC_API_KEY/],
  ];
  for (const [settings, expected] of cases) {
    const problems = problemsOf(settings);
    assert.match(problems, expected);
    for (const secret of [PAIRING_CODE, SESSION_SECRET, OPENAI_KEY]) assert.ok(!problems.includes(secret));
  }
  const several = problemsOf({ PORT: "x", AI_PROVIDER: "x" });
  assert.equal(several.split("\n").length, 4);
});

test("allowed but surprising settings are pointed out", () => {
  const exposed = loadConfig({ ...REQUIRED, HOST: "0.0.0.0" });
  assert.match(exposed.notices.join(), /HTTPS reverse proxy/);
  const unused = loadConfig({ ...REQUIRED, AI_PROVIDER: "mock", OPENAI_API_KEY: OPENAI_KEY });
  assert.match(unused.notices.join(), /nothing is sent to OpenAI/);
});

test("the example secrets are refused, and setup replaces them", () => {
  const folder = mkdtempSync(join(tmpdir(), "tracker-backend-"));
  try {
    const copied = join(folder, "copied.env");
    writeFileSync(copied, example);
    const problems = problemsOf(readSettings(pathToFileURL(copied), {}));
    assert.match(problems, /PAIRING_CODE still has the example value[\s\S]*SESSION_SECRET still has the example value/);
  } finally {
    rmSync(folder, { recursive: true });
  }
});

test("a misspelt setting in .env is an error, and the environment wins over the file", () => {
  const folder = mkdtempSync(join(tmpdir(), "tracker-backend-"));
  try {
    const file = join(folder, "test.env");
    writeFileSync(file, "DAILY_SPEND_LIMT_USD=0.10\n");
    assert.throws(() => readSettings(pathToFileURL(file), {}), /DAILY_SPEND_LIMT_USD in \.env is not a known setting/);
    writeFileSync(file, "PORT=9000\nHOST=127.0.0.1\n");
    assert.deepEqual(readSettings(pathToFileURL(file), { PORT: "9001", UNRELATED: "x" }), { PORT: "9001", HOST: "127.0.0.1" });
    assert.deepEqual(readSettings(pathToFileURL(join(folder, "missing.env")), {}), {});
  } finally {
    rmSync(folder, { recursive: true });
  }
});

interface Finished {
  code: number | null;
  output: string;
}

function run(args: string[], env: Record<string, string> = {}): { child: ChildProcess; finished: Promise<Finished>; output: () => string } {
  const child = spawn(process.execPath, args, { cwd: root, env: { PATH: process.env.PATH ?? "", ...env } });
  let output = "";
  child.stdout?.on("data", (chunk) => (output += chunk));
  child.stderr?.on("data", (chunk) => (output += chunk));
  const finished = new Promise<Finished>((resolve) => child.on("close", (code) => resolve({ code, output })));
  return { child, finished, output: () => output };
}

const scripts = JSON.parse(readFileSync(join(root, "package.json"), "utf8")).scripts as Record<string, string>;
/** The command behind `npm start`, so the test covers the same flags. */
const startArguments = (scripts.start ?? "").split(" ").slice(1);

test("npm start refuses to run with the example secrets", async () => {
  const env = { PAIRING_CODE: "replace-me-pairing-code", SESSION_SECRET: "replace-me-session-secret-0123456789", PORT: "0" };
  const { code, output } = await run(startArguments, env).finished;
  assert.equal(code, 1);
  assert.match(output, /The server did not start/);
  assert.match(output, /PAIRING_CODE still has the example value/);
  assert.match(output, /SESSION_SECRET still has the example value/);
});

test("Node itself stops the server from writing files", async () => {
  const target = join(tmpdir(), `tracker-backend-write-${process.pid}`);
  const write = `require("node:fs").writeFileSync(${JSON.stringify(target)}, "diary")`;
  const { code, output } = await run([...startArguments.slice(0, -1), "-e", write]).finished;
  assert.equal(code, 1);
  assert.match(output, /ERR_ACCESS_DENIED/);
  assert.equal(existsSync(target), false);
});

test("npm start listens on loopback, answers and stops cleanly", async () => {
  const env = { ...(REQUIRED as Record<string, string>), PORT: "0", AI_PROVIDER: "mock", OPEN_FOOD_FACTS: "off" };
  const { child, finished, output } = run(startArguments, env);
  try {
    await until(() => output().includes("Barcode lookup"));
    const [, url] = /listening on (http:\/\/127\.0\.0\.1:\d+)/.exec(output()) ?? [];
    assert.ok(url, output());
    assert.match(output(), /Food analysis: sample data, no picture is analysed/);
    assert.equal((await fetch(`${url}/v1/health`)).status, 200);
    await until(() => output().includes('"route":"GET /v1/health","status":200,"outcome":"ok"'));
  } finally {
    child.kill("SIGTERM");
  }
  const { code } = await finished;
  assert.equal(code, 0);
  assert.ok(!output().includes(PAIRING_CODE) && !output().includes(SESSION_SECRET));
});

test("npm run setup writes working secrets once and never overwrites them", async () => {
  const folder = mkdtempSync(join(tmpdir(), "tracker-backend-"));
  try {
    const file = join(folder, "created.env");
    const first = await run(["src/setup.ts", file]).finished;
    assert.equal(first.code, 0, first.output);
    const content = readFileSync(file, "utf8");
    const config = loadConfig(readSettings(pathToFileURL(file), {}));
    assert.match(config.pairingCode, /^[2-9A-HJKMNP-Z]{5}(-[2-9A-HJKMNP-Z]{5}){3}$/);
    assert.equal(config.ai?.provider, "mock");
    assert.ok(!first.output.includes(config.pairingCode) && !first.output.includes(config.sessionSecret));
    assert.equal(statSync(file).mode & 0o777, 0o600, "readable by its owner only");
    const second = await run(["src/setup.ts", file]).finished;
    assert.equal(second.code, 1);
    assert.match(second.output, /already exists/);
    assert.equal(readFileSync(file, "utf8"), content);
  } finally {
    rmSync(folder, { recursive: true });
  }
});

async function check(settings: Settings, live: boolean, internet = new FakeInternet()) {
  const lines: string[] = [];
  const passed = await runCheck(loadConfig({ ...REQUIRED, ...settings }), {
    live, print: (line) => lines.push(line), fetch: internet.fetch,
  });
  return { passed, text: lines.join("\n"), calls: internet.calls.length };
}

/** What a model that reads the synthetic label correctly would answer. */
function labelReading(protein: number) {
  const value = (nutrient: string, amount: number, unit: string) => ({
    nutrient, value: amount, unit, qualifier: "equals", visible_text: `${nutrient} ${amount} ${unit}`,
  });
  return {
    request_id: "operator-check", mode: "label", question: null, warnings: [],
    candidates: [
      {
        candidate_id: "c1", name: "Fish in tomato sauce", role: "packaged_product", availability: "unknown", price: null, currency: null,
        portion: { low: null, value: 500, high: null, unit: "g", source: "label", state: "as_sold" }, portion_meaning: "package_net",
        consumed_fraction: null, package_net_g: 500, pieces_per_package: null, dairy: "not_listed",
        facts: [
          {
            basis_value: 100, basis_unit: "g", serving_g: null,
            values: [
              value("energy", 544, "kJ"), value("energy", 130, "kcal"), value("fat", 8.1, "g"), value("carbohydrate", 8.3, "g"),
              value("protein", protein, "g"), value("salt", 0.9, "g"),
            ],
          },
        ],
        observations: [{ input_id: "label", evidence: "Net weight 500 g" }], assumptions: [],
      },
    ],
  };
}

test("the check sends nothing unless it is told to", async () => {
  const quiet = await check(WITH_OPENAI, false);
  assert.deepEqual([quiet.passed, quiet.calls], [true, 0]);
  assert.match(quiet.text, /Nothing was sent/);
  assert.match(quiet.text, /model gpt-6-luna, \$0\.10 in and \$0\.50 out/);
  assert.ok(!quiet.text.includes(OPENAI_KEY));
  assert.match((await check({ AI_PROVIDER: "mock" }, true)).text, /never looks at a picture/);
  assert.match((await check({}, true)).text, /Food analysis is off/);
});

test("the live check compares the answer with the printed label", async () => {
  const good = await check(WITH_OPENAI, true, new FakeInternet().answer(() => openAiAnswer(labelReading(5.2))));
  assert.deepEqual([good.passed, good.calls], [true, 1], good.text);
  assert.match(good.text, /Every printed value was read correctly/);
  assert.match(good.text, /3000 reported/);
  const misread = await check(WITH_OPENAI, true, new FakeInternet().answer(() => openAiAnswer(labelReading(52))));
  assert.equal(misread.passed, false);
  assert.match(misread.text, /Not read correctly: protein 5\.2 g/);
  const failed = await check(WITH_OPENAI, true, new FakeInternet().answer(() => openAiError(404, "model_not_found")));
  assert.equal(failed.passed, false);
  assert.match(failed.text, /not_configured, provider_model_not_found[\s\S]*404 model_not_found/);
});
