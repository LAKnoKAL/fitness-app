/**
 * Everything a request may leave behind in the log. There is no free-text field on purpose: bodies, notes,
 * images, model output, search words, barcodes, tokens and addresses have nowhere to go.
 */
export interface RequestLog {
  /** Random ID of this HTTP exchange, also returned as X-Request-Id. Not the app's request_id. */
  id: string;
  /** Route template such as "GET /v1/products/{barcode}", never the requested path. */
  route: string;
  status: number;
  /** "ok", "replayed" or an error code. */
  outcome: string;
  reason?: string;
  ms: number;
  model?: string;
  attempts?: number;
  input_tokens?: number;
  output_tokens?: number;
  upstream_status?: number;
  upstream_code?: string;
}

export type LogWriter = (line: string) => void;

export class Log {
  readonly #write: LogWriter;
  readonly #now: () => number;

  constructor(write: LogWriter, now: () => number) {
    this.#write = write;
    this.#now = now;
  }

  request(entry: RequestLog): void {
    this.#line({ ...entry });
  }

  /** An exception message can quote its input (JSON.parse does), so only the type and the location are kept. */
  crash(id: string, error: unknown): void {
    this.#line({ id, crash: error instanceof Error ? error.name : typeof error, at: stackFrames(error) });
  }

  #line(fields: Record<string, unknown>): void {
    const clean = Object.entries(fields).map(([key, value]) => [key, typeof value === "string" ? token(value) : value]);
    this.#write(JSON.stringify({ time: new Date(this.#now()).toISOString(), ...Object.fromEntries(clean) }));
  }
}

/** Second line of defence: a value that does not look like an identifier is dropped. */
export function token(value: string): string {
  return /^[\w ./{}:-]{1,80}$/.test(value) ? value : "?";
}

const sourceRoot = new URL(".", import.meta.url).href;

function stackFrames(error: unknown): string[] {
  if (!(error instanceof Error) || !error.stack) return [];
  const header = `${error.name}: ${error.message}`;
  const frames = error.stack.startsWith(header) ? error.stack.slice(header.length) : error.stack;
  return frames
    .split("\n")
    .filter((line) => /^\s+at [^()]*\(?(file|node):[^\s()]+:\d+:\d+\)?$/.test(line))
    .slice(0, 6)
    .map((line) => line.trim().replace(sourceRoot, ""));
}
