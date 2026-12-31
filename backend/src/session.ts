import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import { ApiError } from "./errors.ts";
import { isRecord } from "./input.ts";

export interface IssuedSession {
  token: string;
  expiresAt: number;
}

/**
 * Short-lived tokens of the form payload.signature. They carry a random session ID and an expiry, nothing about
 * the person or the phone, and the server keeps no list of them.
 */
export class Sessions {
  readonly #secret: string;
  readonly #pairingCode: string;
  readonly #ttlMs: number;
  readonly #now: () => number;

  constructor(options: { secret: string; pairingCode: string; ttlSeconds: number; now: () => number }) {
    this.#secret = options.secret;
    this.#pairingCode = options.pairingCode;
    this.#ttlMs = options.ttlSeconds * 1000;
    this.#now = options.now;
  }

  open(pairingCode: string): IssuedSession {
    if (!this.#sameText(pairingCode.trim(), this.#pairingCode)) {
      throw new ApiError("unauthorized", "wrong_pairing_code");
    }
    const expiresAt = this.#now() + this.#ttlMs;
    const payload = Buffer.from(
      JSON.stringify({ sid: randomBytes(16).toString("base64url"), exp: expiresAt }),
    ).toString("base64url");
    return { token: `${payload}.${this.#sign(payload)}`, expiresAt };
  }

  /** Returns the session ID from an Authorization header. */
  verify(authorization: string | undefined): string {
    const [, payload, signature] = /^Bearer ([\w-]{1,300})\.([\w-]{43})$/i.exec(authorization ?? "") ?? [];
    if (!payload || !signature) throw new ApiError("unauthorized", "missing_token");
    if (!this.#sameText(signature, this.#sign(payload))) throw new ApiError("unauthorized", "invalid_token");
    // The signature is ours, so the payload is what `open` wrote.
    const claims: unknown = JSON.parse(Buffer.from(payload, "base64url").toString("utf8"));
    if (!isRecord(claims) || typeof claims.sid !== "string" || typeof claims.exp !== "number") {
      throw new ApiError("unauthorized", "invalid_token");
    }
    if (claims.exp <= this.#now()) throw new ApiError("unauthorized", "expired_token");
    return claims.sid;
  }

  #sign(payload: string): string {
    return createHmac("sha256", this.#secret).update(`tracker-session.${payload}`).digest("base64url");
  }

  /** Compares digests of equal length, so neither the content nor the length of the secret shows in the timing. */
  #sameText(given: string, expected: string): boolean {
    const digest = (text: string) => createHmac("sha256", this.#secret).update(text).digest();
    return timingSafeEqual(digest(given), digest(expected));
  }
}
