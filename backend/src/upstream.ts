export type Fetch = (url: string, init: RequestInit) => Promise<Response>;

export interface UpstreamResponse {
  status: number;
  headers: Headers;
  /** Undefined when the body is not JSON or is larger than allowed. */
  json: unknown;
}

export class UpstreamFailure extends Error {
  readonly kind: "timeout" | "unreachable";
  /** False only when no connection was made, so the other side cannot have acted on the request. */
  readonly maybeReceived: boolean;

  constructor(kind: UpstreamFailure["kind"], maybeReceived: boolean) {
    super(kind);
    this.name = "UpstreamFailure";
    this.kind = kind;
    this.maybeReceived = maybeReceived;
  }
}

/** One request, one answer. Redirects are refused so a key can never travel to another host. */
export async function requestJson(
  fetch: Fetch,
  url: string,
  init: RequestInit & { signal: AbortSignal },
  maxBytes: number,
): Promise<UpstreamResponse> {
  try {
    const response = await fetch(url, { ...init, redirect: "error" });
    return { status: response.status, headers: response.headers, json: parse(await readText(response, maxBytes)) };
  } catch (error) {
    if (init.signal.aborted) throw new UpstreamFailure("timeout", true);
    throw new UpstreamFailure("unreachable", !failedToConnect(error));
  }
}

async function readText(response: Response, maxBytes: number): Promise<string | null> {
  if (!response.body) return null;
  const chunks: Uint8Array[] = [];
  let size = 0;
  for await (const chunk of response.body as unknown as AsyncIterable<Uint8Array>) {
    size += chunk.length;
    if (size > maxBytes) return null; // Leaving the loop cancels the download.
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString("utf8");
}

function parse(text: string | null): unknown {
  if (text === null) return undefined;
  try {
    return JSON.parse(text);
  } catch {
    return undefined;
  }
}

function failedToConnect(error: unknown): boolean {
  const code = (error as { cause?: { code?: unknown } } | null)?.cause?.code;
  return ["ENOTFOUND", "EAI_AGAIN", "ECONNREFUSED", "EHOSTUNREACH", "ENETUNREACH", "UND_ERR_CONNECT_TIMEOUT"].includes(
    String(code),
  );
}

/** Reads Retry-After-Ms, then Retry-After as seconds or a date. Null when neither is usable. */
export function retryAfterMs(headers: Headers, now: number): number | null {
  const milliseconds = headers.get("retry-after-ms");
  if (milliseconds !== null && /^\d{1,9}$/.test(milliseconds)) return Number(milliseconds);
  const value = headers.get("retry-after");
  if (value === null) return null;
  if (/^\d{1,6}$/.test(value)) return Number(value) * 1000;
  const date = Date.parse(value);
  return Number.isNaN(date) ? null : Math.max(0, date - now);
}
