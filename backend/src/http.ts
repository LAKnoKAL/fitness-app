import type { IncomingMessage, ServerResponse } from "node:http";
import { finished } from "node:stream";
import { ApiError } from "./errors.ts";

export interface Reply {
  status: number;
  body: object;
  headers?: Record<string, string>;
}

const SECURITY_HEADERS = {
  "cache-control": "no-store",
  "content-security-policy": "default-src 'none'; frame-ancestors 'none'",
  "cross-origin-resource-policy": "same-origin",
  "referrer-policy": "no-referrer",
  "x-content-type-options": "nosniff",
};

export function errorReply(error: ApiError): Reply {
  const headers: Record<string, string> = {};
  if (error.details.retryAfterSeconds !== undefined) headers["retry-after"] = String(error.details.retryAfterSeconds);
  if (error.code === "unauthorized") headers["www-authenticate"] = "Bearer";
  return { status: error.status, body: error.toJSON(), headers };
}

export function send(response: ServerResponse, reply: Reply, requestId: string): void {
  const body = Buffer.from(JSON.stringify(reply.body));
  response.writeHead(reply.status, {
    ...SECURITY_HEADERS,
    ...reply.headers,
    "content-type": "application/json; charset=utf-8",
    "content-length": body.length,
    "x-request-id": requestId,
  });
  response.end(body);
}

/** Reads a JSON body of at most `maxBytes`. */
export async function readJson(request: IncomingMessage, maxBytes: number): Promise<unknown> {
  if (!/^application\/json\s*(;|$)/i.test(request.headers["content-type"] ?? "")) {
    throw new ApiError("invalid_request", "expected_json");
  }
  if (request.headers["content-encoding"] !== undefined) {
    throw new ApiError("invalid_request", "compressed_body");
  }
  if (Number(request.headers["content-length"] ?? 0) > maxBytes) throw new ApiError("too_large", "body_bytes");
  const bytes = await readBytes(request, maxBytes);
  try {
    return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
  } catch {
    // The parser's message quotes the body, so it goes no further.
    throw new ApiError("invalid_request", "invalid_json");
  }
}

/**
 * An oversized upload is discarded as it arrives and never stored. The connection stays open meanwhile, because
 * closing it would make the phone report a network error instead of the reason.
 */
function readBytes(request: IncomingMessage, maxBytes: number): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0;
    request.on("data", (chunk: Buffer) => {
      size += chunk.length;
      if (size <= maxBytes) chunks.push(chunk);
      else reject(new ApiError("too_large", "body_bytes"));
    });
    finished(request, (error) => {
      if (error) reject(new ApiError("timeout", "upload_interrupted"));
      else resolve(Buffer.concat(chunks));
    });
  });
}
