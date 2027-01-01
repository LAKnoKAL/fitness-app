import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { test } from "node:test";
import { SETTINGS, loadConfig } from "../src/config.ts";
import { costOf } from "../src/cost.ts";
import { buildPrompt } from "../src/drafts/prompt.ts";
import type { DraftRequest } from "../src/drafts/request.ts";
import { estimateInputTokens, imageTokens } from "../src/drafts/tokens.ts";
import { HTTP_STATUS, REASONS } from "../src/errors.ts";
import { REQUIRED, WITH_OPENAI, withServer } from "./helpers.ts";

const read = (name: string) => readFileSync(new URL(`../${name}`, import.meta.url), "utf8");
const readme = read("README.md");
const contract = read("openapi.yaml");

test("the README and .env.example list every setting with its real default", () => {
  const example = read(".env.example");
  for (const [name, value] of Object.entries(SETTINGS)) {
    const isSecret = name === "PAIRING_CODE" || name === "SESSION_SECRET";
    const shown = isSecret ? "none, required" : value === "" ? "empty" : `\`${value}\``;
    assert.ok(readme.includes(`| \`${name}\` | ${shown} |`), `${name} in README.md`);
    const [, inExample] = new RegExp(`^#?${name}=(.*)$`, "m").exec(example) ?? [];
    assert.ok(inExample !== undefined, `${name} in .env.example`);
    if (!isSecret && name !== "AI_PROVIDER") assert.equal(inExample.replaceAll('"', ""), value, name);
  }
});

test("the cost examples in the README are what the code computes", () => {
  const { ai } = loadConfig({ ...REQUIRED, ...WITH_OPENAI });
  assert.ok(ai);
  const examples = [
    { mode: "label", pictures: 1, width: 1536, height: 2048, answer: 800 },
    { mode: "menu", pictures: 7, width: 1290, height: 2796, answer: 8000 },
  ] as const;
  for (const { mode, pictures, width, height, answer } of examples) {
    const request: DraftRequest = {
      requestId: crypto.randomUUID(), mode, locale: "uk", note: null, fingerprint: "",
      inputs: Array.from({ length: pictures }, (_, index) => ({ id: `img-${index + 1}`, type: "image_jpeg", base64: "", width, height })),
    };
    const input = estimateInputTokens(request, buildPrompt(request, "high", "0".repeat(24)), "high");
    const inPictures = pictures * imageTokens(width, height, "high");
    const number = (value: number) => value.toLocaleString("en-US");
    const dollars = (inputTokens: number, outputTokens: number) =>
      `$${(costOf({ input: inputTokens, output: outputTokens }, ai.price) / 1e12).toFixed(6)}`;
    const shown = [
      `${Math.ceil(width / 32)} x ${Math.ceil(height / 32)} = ${number(Math.ceil(width / 32) * Math.ceil(height / 32))} patches`,
      `${number(inPictures)} + ${number(input - inPictures)} = ${number(input)} tokens x $0.10 / 1,000,000`,
      `= ${dollars(input, 0)}`,
      `${number(answer)} tokens x $0.50 / 1,000,000`,
      `= ${dollars(0, answer)}`,
      `total     ${dollars(input, answer)}`,
    ];
    for (const text of shown) assert.ok(readme.includes(text), `"${text}" is not in the README`);
  }
});

test("a proxy set up as described writes no photo, search word or barcode to its disk", () => {
  const nginx = readme.split("\n").find((line) => line.startsWith("nginx needs")) ?? "";
  for (const setting of ["access_log off", "proxy_request_buffering off", "proxy_buffering off"]) {
    assert.ok(nginx.includes(`\`${setting}\``), setting);
  }
});

test("docs/INTEGRATIONS.md counts the foods the app comes with", () => {
  const foods: unknown[] = JSON.parse(read("../Packages/TrackerKit/Sources/TrackerDomain/Resources/reference-foods.json"));
  const [, count] = /(\d+) generic foods/.exec(read("../docs/INTEGRATIONS.md")) ?? [];
  assert.equal(Number(count), foods.length);
});

test("the failures the mock can play are the ones the README names", () => {
  const source = read("src/drafts/mockProvider.ts");
  const triggers = [...source.matchAll(/"(mock:[\w-]+)"/g)].map((match) => match[1]);
  assert.equal(triggers.length, 6);
  for (const trigger of triggers) assert.ok(readme.includes(`\`${trigger}\``), trigger);
});

test("openapi.yaml names every route, code, status and reason", async () => {
  const documented = [...contract.matchAll(/^ {2}(\/v1\/\S+):\n {4}(get|post|delete):/gm)].map(([, path, method]) => `${method?.toUpperCase()} ${path}`);
  const implemented = [...read("src/app.ts").matchAll(/method: "(\w+)",\s+path: "([^"]+)"/g)].map(([, method, path]) => `${method} ${path}`);
  assert.equal(implemented.length, 8);
  assert.deepEqual(documented.sort(), implemented.sort());
  for (const [code, status] of Object.entries(HTTP_STATUS)) {
    assert.ok(contract.includes(`| ${status} | \`${code}\` |`), code);
    assert.ok(contract.includes(`                - ${code}\n`), `${code} in the enum`);
    const [, reasons = ""] = new RegExp(`- \`${code}\`: ([\\w\\s,]+?)\\n +(?:-|field:)`).exec(contract) ?? [];
    assert.deepEqual(reasons.split(/,\s+/).sort(), [...REASONS[code as keyof typeof REASONS]].sort(), code);
  }
  await withServer({}, async (server) => {
    const answer = await server.call("GET", "/v1/capabilities");
    for (const limit of Object.keys(answer.body.limits)) assert.ok(contract.includes(`            ${limit}: {`), limit);
  });
});

test("no file contains an email address or a real looking key", () => {
  const root = new URL("..", import.meta.url);
  const files = readdirSync(root, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile() && !entry.parentPath.includes("node_modules") && entry.name !== ".env" && !entry.name.endsWith(".jpg"))
    .map((entry) => `${entry.parentPath}/${entry.name}`);
  assert.ok(files.length > 30);
  for (const file of files) {
    const content = readFileSync(file, "utf8");
    assert.doesNotMatch(content, /[\w.+-]+@[\w-]+\.[a-z]{2,}/i, file);
    assert.doesNotMatch(content, /sk-(?!test-)[\w-]{16,}/, file);
  }
});
