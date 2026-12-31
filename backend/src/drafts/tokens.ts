import type { AiConfig, ImageDetail } from "../config.ts";
import { costOf } from "../cost.ts";
import { FOOD_DRAFT_SCHEMA } from "./foodDraft.ts";
import { type Prompt, buildPrompt } from "./prompt.ts";
import { type DraftRequest, REQUEST_MODES } from "./request.ts";

/**
 * Estimates input tokens so money can be set aside before a call. Reported usage replaces the estimate afterwards.
 *
 * OpenAI counts one patch per 32 x 32 px, up to a limit per detail level, times a model factor. The published table
 * has gpt-6-astra and gpt-5.6-luna (2,500 patches at "high", factor 1.2) but not gpt-6-luna, so for the default
 * model these numbers are an assumption.
 */
const PATCH_LIMIT: Record<ImageDetail, number> = { low: 2500, high: 2500, original: 10_000, auto: 10_000 };
const PATCH_FACTOR = 1.2;

export function imageTokens(width: number, height: number, detail: ImageDetail): number {
  const patches = Math.ceil(width / 32) * Math.ceil(height / 32);
  return Math.ceil(Math.min(patches, PATCH_LIMIT[detail]) * PATCH_FACTOR);
}

/** On the high side: Ukrainian needs about one token per 2 to 3 characters, English one per 4. */
export function textTokens(characters: number): number {
  return Math.ceil(characters / 2);
}

export function estimateInputTokens(request: DraftRequest, prompt: Prompt, detail: ImageDetail): number {
  let characters = prompt.instructions.length + JSON.stringify(FOOD_DRAFT_SCHEMA).length;
  for (const part of prompt.content) if (part.type === "input_text") characters += part.text.length;
  let tokens = textTokens(characters);
  for (const input of request.inputs) {
    if (input.type === "image_jpeg") tokens += imageTokens(input.width, input.height, detail);
  }
  return tokens;
}

/** The most a request can cost, in parts, so the app can add them up and say it before anything is sent. */
export interface CostCeiling {
  /** Instructions, schema and the longest answer. */
  request: number;
  /** Each picture or text on top of that. A picture counts at its largest. */
  picture: number;
  text: number;
  /** Each started 1,000 characters of the note and the texts. */
  thousandCharacters: number;
}

export function costCeiling(ai: AiConfig): CostCeiling {
  const cost = (tokens: number) => costOf({ input: tokens, output: 0 }, ai.price);
  const count = (inputs: DraftRequest["inputs"], mode: DraftRequest["mode"]) => {
    // Longest forms of everything the app chooses itself.
    const request = { requestId: "0".repeat(64), mode, locale: "xxx-xxxxxxxx", note: "", inputs, fingerprint: "" };
    return estimateInputTokens(request, buildPrompt(request, ai.imageDetail, "0".repeat(24)), ai.imageDetail);
  };
  const id = "x".repeat(32);
  const picture: DraftRequest["inputs"][number] = { id, type: "image_jpeg", base64: "", width: 1_000_000, height: 1_000_000 };
  const text: DraftRequest["inputs"][number] = { id, type: "text", text: "" };
  const most = (inputs: DraftRequest["inputs"]) => Math.max(...REQUEST_MODES.map((mode) => count(inputs, mode)));
  const base = most([]);
  return {
    request: costOf({ input: base, output: ai.maxOutputTokens }, ai.price),
    picture: cost(most([picture]) - base + 1),
    text: cost(most([text]) - base + 1),
    thousandCharacters: cost(textTokens(1000)),
  };
}
