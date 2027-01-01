import { randomBytes } from "node:crypto";
import type { AiConfig } from "../config.ts";
import { type Hold, SpendLedger, costOf, formatUsd } from "../cost.ts";
import { ApiError } from "../errors.ts";
import { ExpiringMap } from "../limits.ts";
import type { RequestLog } from "../log.ts";
import { type FoodDraft, acceptDraft } from "./foodDraft.ts";
import { EXTRACTION_VERSION, buildPrompt } from "./prompt.ts";
import type { FoodDraftProvider } from "./provider.ts";
import type { DraftRequest } from "./request.ts";
import { estimateInputTokens } from "./tokens.ts";

export interface DraftReply {
  draft: FoodDraft;
  extraction: { provider: string; model: string; version: string };
  usage: { input_tokens: number | null; output_tokens: number | null; cost_usd: string };
}

/** How long a finished draft can be fetched again with the same request ID. */
export const REPLAY_MINUTES = 10;
/** Each running call holds its pictures in memory. */
const MAX_RUNNING_CALLS = 4;

interface Slot {
  fingerprint: string;
  /** Null after a temporary failure: the ID stays bound to its content, but the call may be made again. */
  outcome: Promise<DraftReply | ApiError> | null;
}

type CallLog = Pick<
  RequestLog,
  "model" | "attempts" | "input_tokens" | "output_tokens" | "upstream_status" | "upstream_code"
>;

/** Makes sure one request ID costs one call, one day costs no more than its ceiling, and only checked drafts leave. */
export class DraftService {
  readonly #ai: AiConfig;
  readonly #provider: FoodDraftProvider;
  readonly #slots: ExpiringMap<Slot>;
  /** One for each call that is on its way to the provider. */
  readonly #calls = new Map<string, AbortController>();
  readonly ledger: SpendLedger;
  readonly #now: () => number;
  #running = 0;

  constructor(ai: AiConfig, provider: FoodDraftProvider, now: () => number) {
    this.#ai = ai;
    this.#provider = provider;
    this.#now = now;
    this.#slots = new ExpiringMap(300, now);
    this.ledger = new SpendLedger(ai.dailyLimit, now);
  }

  /**
   * Repeats with the same ID and content share one call, whether it is still running or already finished. The ID alone
   * counts and not the session: the app opens a new one every few minutes, and a repeat would be paid twice. Nobody can
   * guess an ID, so two phones do not meet.
   */
  async create(request: DraftRequest, log: CallLog): Promise<{ reply: DraftReply; replayed: boolean }> {
    const slot = this.#slots.get(request.requestId);
    if (slot && slot.fingerprint !== request.fingerprint) throw new ApiError("conflict", "request_id_reused");
    const replayed = Boolean(slot?.outcome);
    const outcome = await (slot?.outcome ?? this.#start(request, log));
    if (outcome instanceof ApiError) throw outcome;
    return { reply: outcome, replayed };
  }

  /**
   * The person does not want the answer any more. The provider stops as soon as it notices. How much it charges for
   * what it did until then is not known, so the day's budget counts the call in full.
   */
  cancel(requestId: string): boolean {
    const call = this.#calls.get(requestId);
    call?.abort();
    return call !== undefined;
  }

  removeExpired(): void {
    this.#slots.removeExpired();
  }

  #start(request: DraftRequest, log: CallLog): Promise<DraftReply | ApiError> {
    const key = request.requestId;
    const remember = (outcome: Slot["outcome"], extraMs = 0) =>
      this.#slots.set(key, { fingerprint: request.fingerprint, outcome }, REPLAY_MINUTES * 60_000 + extraMs);

    const call = new AbortController();
    this.#calls.set(key, call);
    const running: Promise<DraftReply | ApiError> = this.#extract(request, log, call.signal).finally(
      () => this.#calls.delete(key),
    ).then(
      (reply) => {
        remember(running);
        return reply;
      },
      (error: unknown) => {
        const isFinal = error instanceof ApiError && error.code === "refused";
        remember(isFinal ? running : null);
        if (error instanceof ApiError) return error;
        throw error;
      },
    );
    remember(running, this.#ai.timeoutMs);
    return running;
  }

  async #extract(request: DraftRequest, log: CallLog, cancelled: AbortSignal): Promise<DraftReply> {
    if (this.#running >= MAX_RUNNING_CALLS) {
      throw new ApiError("rate_limited", "too_many_running", { retryAfterSeconds: 10 });
    }
    const prompt = buildPrompt(request, this.#ai.imageDetail, randomBytes(12).toString("hex"));
    const worstCase = costOf(
      { input: estimateInputTokens(request, prompt, this.#ai.imageDetail), output: this.#ai.maxOutputTokens },
      this.#ai.price,
    );
    const hold: Hold | null = this.ledger.hold(worstCase);
    if (!hold) {
      const seconds = Math.ceil((this.ledger.resetsAt - this.#now()) / 1000);
      throw new ApiError("spend_limit", "daily_limit", { retryAfterSeconds: seconds });
    }

    this.#running++;
    try {
      const reply = await this.#provider.extract(
        request, prompt, AbortSignal.any([AbortSignal.timeout(this.#ai.timeoutMs), cancelled]),
      );
      const cost = reply.usage ? costOf(reply.usage, this.#ai.price) : worstCase;
      hold.settle(cost);
      log.model = reply.model;
      log.attempts = reply.attempts;
      if (reply.usage) {
        log.input_tokens = reply.usage.input;
        log.output_tokens = reply.usage.output;
      }
      if (reply.upstreamStatus !== null) log.upstream_status = reply.upstreamStatus;
      if (reply.upstreamCode !== null) log.upstream_code = reply.upstreamCode;
      if (cancelled.aborted) throw new ApiError("timeout", "cancelled");
      if (reply.error) throw reply.error;
      return {
        draft: acceptDraft(reply.output, request),
        extraction: { provider: this.#ai.provider, model: reply.model, version: EXTRACTION_VERSION },
        usage: {
          input_tokens: reply.usage?.input ?? null,
          output_tokens: reply.usage?.output ?? null,
          cost_usd: formatUsd(cost),
        },
      };
    } finally {
      this.#running--;
    }
  }
}
