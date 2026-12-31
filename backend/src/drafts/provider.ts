import type { TokenUsage } from "../cost.ts";
import type { ApiError } from "../errors.ts";
import type { Prompt } from "./prompt.ts";
import type { DraftRequest } from "./request.ts";

/**
 * Something that can turn a request into FoodDraft JSON. A provider returns raw output: the caller checks it, counts
 * the cost and answers the app. A failure stays a failure, there is no second provider to fall back to.
 */
export interface FoodDraftProvider {
  extract(request: DraftRequest, prompt: Prompt, signal: AbortSignal): Promise<ProviderReply>;
}

export interface ProviderReply {
  /** Set when there is no output to check. */
  error: ApiError | null;
  output: unknown;
  /** The model the provider says it used. */
  model: string;
  /** Zero when nothing can have been billed. Null when that is unknown, and then the worst case is assumed. */
  usage: TokenUsage | null;
  attempts: number;
  upstreamStatus: number | null;
  upstreamCode: string | null;
}
