/**
 * Money is counted in whole picodollars. A price in microdollars per million tokens is the same number of
 * picodollars per token, so every cost is an exact integer.
 */
export interface Price {
  inputPerToken: number;
  outputPerToken: number;
}

export interface TokenUsage {
  input: number;
  output: number;
}

const PICO_PER_MICRO = 1_000_000;

export function costOf(usage: TokenUsage, price: Price): number {
  return usage.input * price.inputPerToken + usage.output * price.outputPerToken;
}

/** "0.10" becomes 100000 microdollars. Null when the text is not a plain amount with up to six decimals. */
export function parseMicroUsd(text: string): number | null {
  const [, whole, fraction = ""] = /^(\d{1,3})(?:\.(\d{1,6}))?$/.exec(text) ?? [];
  return whole === undefined ? null : Number(whole) * 1_000_000 + Number(fraction.padEnd(6, "0"));
}

export function microToPico(micro: number): number {
  return micro * PICO_PER_MICRO;
}

/** Dollars with six decimals, rounded up so a cost never looks smaller than it is. */
export function formatUsd(pico: number): string {
  const micro = Math.ceil(pico / PICO_PER_MICRO);
  return `${Math.floor(micro / 1_000_000)}.${String(micro % 1_000_000).padStart(6, "0")}`;
}

const DAY_MS = 86_400_000;

/** An amount set aside before a paid call. Settle it once with what the call really cost. */
export type Hold = { settle(actual: number): void };

/** Daily ceiling, counted per UTC day in memory. A restart forgets it, so also set a hard limit at the provider. */
export class SpendLedger {
  readonly limit: number;
  readonly #now: () => number;
  #day = -1;
  #total = 0;

  constructor(limit: number, now: () => number) {
    this.limit = limit;
    this.#now = now;
  }

  /** Spent today, including what running calls could still cost. */
  get total(): number {
    this.#startNewDayIfNeeded();
    return this.#total;
  }

  get resetsAt(): number {
    return (Math.floor(this.#now() / DAY_MS) + 1) * DAY_MS;
  }

  /** Returns null when the worst case would not fit under today's ceiling. */
  hold(worstCase: number): Hold | null {
    if (this.total + worstCase > this.limit) return null;
    this.#total += worstCase;
    const day = this.#day;
    return {
      settle: (actual) => {
        this.#startNewDayIfNeeded();
        // A call that started before midnight was held against yesterday, which is gone.
        if (day === this.#day) this.#total += actual - worstCase;
      },
    };
  }

  #startNewDayIfNeeded(): void {
    const day = Math.floor(this.#now() / DAY_MS);
    if (day === this.#day) return;
    this.#day = day;
    this.#total = 0;
  }
}
