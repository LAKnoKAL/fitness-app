/** Sliding window over the whole server. It serves one household, so there is no counting per device or address. */
export class RateLimiter {
  readonly #limit: number;
  readonly #windowMs: number;
  readonly #now: () => number;
  #hits: number[] = [];

  constructor(limit: number, windowMs: number, now: () => number) {
    this.#limit = limit;
    this.#windowMs = windowMs;
    this.#now = now;
  }

  /** Takes a slot and returns 0, or returns the number of seconds until one is free. */
  take(): number {
    const now = this.#now();
    this.#hits = this.#hits.filter((hit) => hit > now - this.#windowMs);
    const oldest = this.#hits[0];
    if (oldest !== undefined && this.#hits.length >= this.#limit) {
      return Math.max(1, Math.ceil((oldest + this.#windowMs - now) / 1000));
    }
    this.#hits.push(now);
    return 0;
  }
}

/** Map with an expiry per entry and a size cap. This is the only storage the server has. */
export class ExpiringMap<Value> {
  readonly #maxEntries: number;
  readonly #now: () => number;
  readonly #entries = new Map<string, { value: Value; expiresAt: number }>();

  constructor(maxEntries: number, now: () => number) {
    this.#maxEntries = maxEntries;
    this.#now = now;
  }

  get(key: string): Value | undefined {
    const entry = this.#entries.get(key);
    return entry && entry.expiresAt > this.#now() ? entry.value : undefined;
  }

  set(key: string, value: Value, ttlMs: number): void {
    this.#entries.delete(key);
    this.#entries.set(key, { value, expiresAt: this.#now() + ttlMs });
    const oldest = this.#entries.keys().next().value;
    if (this.#entries.size > this.#maxEntries && oldest !== undefined) this.#entries.delete(oldest);
  }

  /** Called on a timer, so expired content really leaves memory even when no further request arrives. */
  removeExpired(): void {
    for (const [key, entry] of this.#entries) {
      if (entry.expiresAt <= this.#now()) this.#entries.delete(key);
    }
  }

  get size(): number {
    return this.#entries.size;
  }
}
