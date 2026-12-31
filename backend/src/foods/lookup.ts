import { ApiError } from "../errors.ts";
import type { RateLimiter } from "../limits.ts";
import { type Fetch, type UpstreamResponse, UpstreamFailure, requestJson, retryAfterMs } from "../upstream.ts";

const TIMEOUT_MS = 10_000;

/** One database request that stays inside the published limit and turns network trouble into codes the app knows. */
export async function lookUp(options: {
  fetch: Fetch;
  url: string;
  init: RequestInit;
  limiter: RateLimiter;
  maxBytes: number;
  now: () => number;
}): Promise<UpstreamResponse> {
  const wait = options.limiter.take();
  if (wait > 0) throw new ApiError("rate_limited", "source_limit", { retryAfterSeconds: wait });
  const init = { ...options.init, signal: AbortSignal.timeout(TIMEOUT_MS) };
  try {
    const response = await requestJson(options.fetch, options.url, init, options.maxBytes);
    if (response.status === 429) {
      const seconds = Math.ceil((retryAfterMs(response.headers, options.now()) ?? 60_000) / 1000);
      throw new ApiError("rate_limited", "source_limit", { retryAfterSeconds: seconds });
    }
    return response;
  } catch (error) {
    if (!(error instanceof UpstreamFailure)) throw error;
    throw error.kind === "timeout"
      ? new ApiError("timeout", "source_too_slow")
      : new ApiError("provider_unavailable", "source_unreachable");
  }
}
