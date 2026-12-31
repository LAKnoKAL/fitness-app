import { readFileSync } from "node:fs";
import { REAL_DEPENDENCIES } from "./app.ts";
import type { Config } from "./config.ts";
import { formatUsd } from "./cost.ts";
import { type Candidate, FOOD_DRAFT_SCHEMA } from "./drafts/foodDraft.ts";
import { strictSchemaProblems } from "./drafts/jsonSchema.ts";
import { OpenAiProvider } from "./drafts/openaiProvider.ts";
import { EXTRACTION_VERSION, buildPrompt } from "./drafts/prompt.ts";
import { parseDraftRequest } from "./drafts/request.ts";
import { DraftService } from "./drafts/service.ts";
import { estimateInputTokens } from "./drafts/tokens.ts";
import { ApiError } from "./errors.ts";
import type { Fetch } from "./upstream.ts";

/** What is printed on assets/synthetic-label.jpg, per 100 g. */
const PRINTED = [
  { nutrient: "energy", unit: "kcal", value: 130 },
  { nutrient: "fat", unit: "g", value: 8.1 },
  { nutrient: "carbohydrate", unit: "g", value: 8.3 },
  { nutrient: "protein", unit: "g", value: 5.2 },
  { nutrient: "salt", unit: "g", value: 0.9 },
];

/**
 * Checks the configuration and the schema. With `live` it also sends the synthetic label once, through the same
 * code the server uses, and compares the answer with what is printed on it. Returns whether everything passed.
 */
export async function runCheck(
  config: Config,
  options: { live: boolean; print: (line: string) => void; fetch?: Fetch },
): Promise<boolean> {
  const { print } = options;
  const { ai } = config;
  print("Settings: consistent.");
  for (const notice of config.notices) print(`Note: ${notice}`);
  const schemaProblems = strictSchemaProblems(FOOD_DRAFT_SCHEMA);
  for (const problem of schemaProblems) print(`Schema: ${problem}`);
  if (schemaProblems.length > 0) return false;
  print(`Schema: fits the documented strict subset. Extraction version ${EXTRACTION_VERSION}.`);
  if (!ai) {
    print("Food analysis is off, so there is nothing else to check.");
    return true;
  }
  print(
    `Food analysis: ${ai.provider}, model ${ai.model}, $${ai.priceText.input} in and $${ai.priceText.output} out ` +
      `per million tokens, at most $${formatUsd(ai.dailyLimit)} a day.`,
  );

  const request = parseDraftRequest(
    {
      request_id: "operator-check",
      mode: "label",
      locale: "en",
      inputs: [
        {
          id: "label",
          type: "image_jpeg",
          data: readFileSync(new URL("../assets/synthetic-label.jpg", import.meta.url)).toString("base64"),
        },
      ],
    },
    config.limits,
    true,
  );
  const estimate = estimateInputTokens(request, buildPrompt(request, ai.imageDetail, ""), ai.imageDetail);
  if (ai.provider === "mock") {
    print("The mock provider never looks at a picture, so there is no model to try.");
    return true;
  }
  if (!options.live) {
    print(`Nothing was sent. "npm run check -- --live" sends one synthetic label (about ${estimate} input tokens).`);
    return true;
  }

  const dependencies = { ...REAL_DEPENDENCIES, ...(options.fetch ? { fetch: options.fetch } : {}) };
  const service = new DraftService(ai, new OpenAiProvider(ai, dependencies), dependencies.now);
  const log: { upstream_status?: number; upstream_code?: string } = {};
  try {
    const { reply } = await service.create("check", request, log);
    print(`Answer from ${reply.extraction.model}: accepted by the schema and all checks.`);
    print(`Input tokens: ${estimate} estimated, ${reply.usage.input_tokens ?? "not"} reported.`);
    print(`Output tokens: ${reply.usage.output_tokens ?? "not reported"}. Cost: $${reply.usage.cost_usd}.`);
    const misread = PRINTED.filter((fact) => !isRead(fact, reply.draft.candidates));
    for (const fact of misread) print(`Not read correctly: ${fact.nutrient} ${fact.value} ${fact.unit} per 100 g.`);
    if (misread.length === 0) print("Every printed value was read correctly, so the model accepts pictures.");
    return misread.length === 0;
  } catch (error) {
    if (!(error instanceof ApiError)) throw error;
    print(`Failed: ${error.code}, ${error.reason}.`);
    if (log.upstream_status) print(`The provider answered ${log.upstream_status} ${log.upstream_code ?? ""}`.trim());
    return false;
  }
}

function isRead(printed: (typeof PRINTED)[number], candidates: Candidate[]): boolean {
  return candidates
    .flatMap((candidate) => candidate.facts)
    .filter((fact) => fact.basis_value === 100 && fact.basis_unit === "g")
    .flatMap((fact) => fact.values)
    .some((row) => row.nutrient === printed.nutrient && row.unit === printed.unit && row.value === printed.value);
}
