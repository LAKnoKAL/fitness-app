import type { AiConfig } from "../config.ts";
import type { TokenUsage } from "../cost.ts";
import { ApiError } from "../errors.ts";
import { isRecord } from "../input.ts";
import { type Fetch, type UpstreamResponse, UpstreamFailure, requestJson, retryAfterMs } from "../upstream.ts";
import { FOOD_DRAFT_SCHEMA } from "./foodDraft.ts";
import type { Prompt } from "./prompt.ts";
import type { FoodDraftProvider, ProviderReply } from "./provider.ts";
import type { DraftRequest } from "./request.ts";

const ENDPOINT = "https://api.openai.com/v1/responses";
const MAX_RESPONSE_BYTES = 4_000_000;
const NOTHING_BILLED: TokenUsage = { input: 0, output: 0 };

/** 429 codes documented as temporary. Only these are worth a second try. */
const TEMPORARY_LIMITS = ["rate_limit_exceeded", "slow_down"];
/** 429 codes that stay until somebody adds credit or raises a limit. The last one is an older name for the same. */
const SPEND_LIMITS = [
  "credit_balance_exhausted",
  "organization_spend_limit_exceeded",
  "project_spend_limit_exceeded",
  "api_key_spend_limit_exceeded",
  "organization_usage_limit_exceeded",
  "insufficient_quota",
];

const LONGEST_RETRY_WAIT_MS = 10_000;
/** A second try with less time than this would only be cut off. */
const SHORTEST_USEFUL_ATTEMPT_MS = 5000;

export interface OpenAiDependencies {
  fetch: Fetch;
  now: () => number;
  random: () => number;
  sleep: (ms: number, signal: AbortSignal) => Promise<void>;
}

interface Attempt {
  reply: ProviderReply;
  /** Set only when OpenAI documents the failure as retryable and nothing was generated. */
  retryInMs: number | null;
}

/** OpenAI Responses API: one stateless request with a strict JSON schema and without tools. */
export class OpenAiProvider implements FoodDraftProvider {
  readonly #ai: AiConfig;
  readonly #deps: OpenAiDependencies;

  constructor(ai: AiConfig, deps: OpenAiDependencies) {
    this.#ai = ai;
    this.#deps = deps;
  }

  async extract(_request: DraftRequest, prompt: Prompt, signal: AbortSignal): Promise<ProviderReply> {
    const deadline = this.#deps.now() + this.#ai.timeoutMs;
    const body = JSON.stringify(this.requestBody(prompt));
    const first = await this.#attempt(body, signal);
    const wait = first.retryInMs;
    if (wait === null || wait > LONGEST_RETRY_WAIT_MS) return first.reply;
    if (this.#deps.now() + wait + SHORTEST_USEFUL_ATTEMPT_MS > deadline) return first.reply;
    try {
      await this.#deps.sleep(wait, signal);
    } catch {
      return first.reply; // The time ran out while waiting.
    }
    const second = await this.#attempt(body, signal);
    return { ...second.reply, attempts: 2 };
  }

  requestBody(prompt: Prompt) {
    return {
      model: this.#ai.model,
      instructions: prompt.instructions,
      input: [{ role: "user", content: prompt.content }],
      text: { format: { type: "json_schema", name: "food_draft", strict: true, schema: FOOD_DRAFT_SCHEMA } },
      max_output_tokens: this.#ai.maxOutputTokens,
      store: false,
    };
  }

  async #attempt(body: string, signal: AbortSignal): Promise<Attempt> {
    const headers = { authorization: `Bearer ${this.#ai.apiKey}`, "content-type": "application/json" };
    let response: UpstreamResponse;
    try {
      response = await requestJson(
        this.#deps.fetch, ENDPOINT, { method: "POST", headers, body, signal }, MAX_RESPONSE_BYTES,
      );
    } catch (failure) {
      if (!(failure instanceof UpstreamFailure)) throw failure;
      const error =
        failure.kind === "timeout"
          ? new ApiError("timeout", "provider_too_slow")
          : new ApiError("provider_unavailable", "provider_unreachable");
      // The request may still be running over there, so it is neither repeated nor assumed to be free.
      return this.#failed(error, null, failure.maybeReceived ? null : NOTHING_BILLED);
    }
    return response.status === 200 ? this.#readAnswer(response) : this.#readFailure(response);
  }

  /** A 200 can still carry a refusal, a cut-off answer or a failure, so the text is read last. */
  #readAnswer(response: UpstreamResponse): Attempt {
    const answer = response.json;
    if (!isRecord(answer)) {
      return this.#failed(new ApiError("malformed_output", "unreadable_response"), response, null);
    }
    const usage = readUsage(answer.usage);
    const fail = (error: ApiError) => this.#failed(error, response, usage);

    if (answer.status === "incomplete") {
      const cause = isRecord(answer.incomplete_details) ? answer.incomplete_details.reason : null;
      const isFiltered = cause === "content_filter";
      return fail(isFiltered ? new ApiError("refused", "content_filter") : new ApiError("malformed_output", "cut_off"));
    }
    if (answer.status !== "completed") return fail(new ApiError("provider_unavailable", "provider_did_not_finish"));

    const items = Array.isArray(answer.output) ? answer.output.filter(isRecord) : [];
    // No tools are offered. Anything besides reasoning and a message means the contract was not followed.
    if (items.some((item) => item.type !== "message" && item.type !== "reasoning")) {
      return fail(new ApiError("malformed_output", "unexpected_output_item"));
    }
    const parts = items.flatMap((item) => (item.type === "message" && Array.isArray(item.content) ? item.content : []));
    if (parts.some((part) => isRecord(part) && part.type === "refusal")) {
      return fail(new ApiError("refused", "model_refusal"));
    }
    const text = parts
      .map((part) => (isRecord(part) && part.type === "output_text" && typeof part.text === "string" ? part.text : ""))
      .join("");
    try {
      const output: unknown = JSON.parse(text);
      const model = identifier(answer.model) ?? this.#ai.model;
      const reply = { error: null, output, model, usage, attempts: 1, upstreamStatus: 200, upstreamCode: null };
      return { reply, retryInMs: null };
    } catch {
      return fail(new ApiError("malformed_output", "not_json"));
    }
  }

  #readFailure(response: UpstreamResponse): Attempt {
    const { status, headers } = response;
    const details = isRecord(response.json) && isRecord(response.json.error) ? response.json.error : {};
    const code = identifier(details.code) ?? "";
    const requestedWait = retryAfterMs(headers, this.#deps.now());
    const mayRetry = headers.get("x-should-retry") !== "false";
    const wait = requestedWait ?? 500 + Math.round(this.#deps.random() * 500);
    const fail = (error: ApiError, retryInMs: number | null = null): Attempt => ({
      ...this.#failed(error, response, NOTHING_BILLED, code),
      retryInMs: mayRetry ? retryInMs : null,
    });

    if (status === 429) {
      if (SPEND_LIMITS.includes(code)) return fail(new ApiError("spend_limit", "provider_spend_limit"));
      const seconds = Math.max(1, Math.ceil(wait / 1000));
      const error = new ApiError("rate_limited", "provider_rate_limit", { retryAfterSeconds: seconds });
      return fail(error, TEMPORARY_LIMITS.includes(code) ? wait : null);
    }
    if (status === 500 || status === 503) {
      return fail(new ApiError("provider_unavailable", "provider_overloaded"), wait);
    }
    if (status === 401) return fail(new ApiError("not_configured", "provider_rejected_key"));
    if (status === 403) return fail(new ApiError("not_configured", "provider_refused_access"));
    if (status === 404) return fail(new ApiError("not_configured", "provider_model_not_found"));
    if (status === 413) return fail(new ApiError("too_large", "provider_payload_limit"));
    if (status === 400 && code === "invalid_prompt") return fail(new ApiError("refused", "provider_policy"));
    return fail(new ApiError("provider_unavailable", "provider_rejected_request"));
  }

  #failed(error: ApiError, response: UpstreamResponse | null, usage: TokenUsage | null, code = ""): Attempt {
    const reply = {
      error,
      output: undefined,
      model: this.#ai.model,
      usage,
      attempts: 1,
      upstreamStatus: response?.status ?? null,
      upstreamCode: code || null,
    };
    return { reply, retryInMs: null };
  }
}

/** These two values reach the log and the app, so anything that could be a sentence is ignored. */
function identifier(value: unknown): string | null {
  return typeof value === "string" && /^[\w.:-]{1,100}$/.test(value) ? value : null;
}

function readUsage(usage: unknown): TokenUsage | null {
  if (!isRecord(usage)) return null;
  const { input_tokens: input, output_tokens: output } = usage;
  const isCount = (value: unknown): value is number => Number.isSafeInteger(value) && (value as number) >= 0;
  return isCount(input) && isCount(output) ? { input, output } : null;
}
