import { once } from "node:events";
import { readFileSync } from "node:fs";
import type { AddressInfo } from "node:net";
import { createBackend } from "../src/app.ts";
import { type Settings, loadConfig } from "../src/config.ts";
import type { FoodDraft } from "../src/drafts/foodDraft.ts";
import type { Fetch } from "../src/upstream.ts";

export const PAIRING_CODE = "TEST-PAIRING-CODE-1";
export const SESSION_SECRET = "test-session-secret-0123456789-abcdef";
export const OPENAI_KEY = "sk-test-not-a-real-key";
export const FDC_KEY = "testfdckey";

export const REQUIRED: Settings = { PAIRING_CODE, SESSION_SECRET };
export const WITH_OPENAI: Settings = { AI_PROVIDER: "openai", OPENAI_API_KEY: OPENAI_KEY };

/** 2026-12-27 12:00 UTC, and only moves when told to. */
export class FakeClock {
  time = Date.UTC(2026, 11, 27, 12);
  readonly now = () => this.time;
  advance(seconds: number): void {
    this.time += seconds * 1000;
  }
}

export interface RecordedCall {
  url: string;
  init: RequestInit;
  body: any;
}

/** Stands in for the internet. Every request is recorded, and one nobody expects fails the test. */
export class FakeInternet {
  readonly calls: RecordedCall[] = [];
  #answers: ((call: RecordedCall) => Response | Promise<Response>)[] = [];

  /** Queues answers in order. The last one is used for all further requests. */
  answer(...answers: ((call: RecordedCall) => Response | Promise<Response>)[]): this {
    this.#answers = answers;
    return this;
  }

  readonly fetch: Fetch = async (url, init) => {
    const call = { url, init, body: typeof init.body === "string" ? JSON.parse(init.body) : undefined };
    this.calls.push(call);
    const answer = this.#answers.length > 1 ? this.#answers.shift() : this.#answers[0];
    if (!answer) throw new Error("A test tried to reach the network without an answer prepared.");
    const response = await answer(call);
    if (init.signal?.aborted) throw init.signal.reason;
    return response;
  };
}

/** Answers only when the caller gives up, like a provider that hangs. */
export function neverAnswer(call: RecordedCall): Promise<Response> {
  return new Promise((_resolve, reject) => {
    call.init.signal?.addEventListener("abort", () => reject(call.init.signal?.reason));
  });
}

export function json(body: unknown, status = 200, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", ...headers } });
}

export function openAiError(status: number, code: string, headers: Record<string, string> = {}): Response {
  return json({ error: { message: "provider text that must stay here", type: "error", param: null, code } }, status, headers);
}

/** A finished answer in the shape of the Responses API. */
export function openAiAnswer(output: unknown, changes: Record<string, unknown> = {}): Response {
  const text = typeof output === "string" ? output : JSON.stringify(output);
  return json({
    id: "resp_test",
    object: "response",
    status: "completed",
    model: "gpt-6-luna-2026-05-18",
    output: [
      { type: "reasoning", id: "rs_test", summary: [] },
      { type: "message", role: "assistant", status: "completed", content: [{ type: "output_text", text }] },
    ],
    usage: { input_tokens: 3000, output_tokens: 500, total_tokens: 3500 },
    ...changes,
  });
}

export interface CallOptions {
  token?: string | null;
  body?: unknown;
  headers?: Record<string, string>;
}

export interface Answer {
  status: number;
  headers: Headers;
  body: any;
}

export class TestServer {
  readonly clock = new FakeClock();
  readonly internet = new FakeInternet();
  readonly logs: string[] = [];
  /** Waits requested before a retry. They do not take real time. */
  readonly waits: number[] = [];
  readonly server;
  closedConnections = 0;
  requests = 0;
  #url = "";
  #token = "";

  constructor(settings: Settings = {}) {
    this.server = createBackend(loadConfig({ ...REQUIRED, PORT: "0", ...settings }), {
      fetch: this.internet.fetch,
      now: this.clock.now,
      random: () => 0.5,
      sleep: async (ms) => {
        this.waits.push(ms);
        this.clock.advance(ms / 1000);
      },
      writeLog: (line) => this.logs.push(line),
    });
    this.server.on("connection", (socket) => socket.once("close", () => this.closedConnections++));
  }

  get token(): string {
    return this.#token;
  }

  get url(): string {
    return this.#url;
  }

  get lastLog(): Record<string, any> {
    return JSON.parse(this.logs.at(-1) ?? "{}");
  }

  async start(): Promise<this> {
    this.server.listen(0, "127.0.0.1");
    await once(this.server, "listening");
    this.#url = `http://127.0.0.1:${(this.server.address() as AddressInfo).port}`;
    await this.renewToken();
    this.logs.length = 0;
    this.requests = 0;
    return this;
  }

  /** Tokens end after fifteen minutes, so a test that jumps ahead needs a new one. */
  async renewToken(): Promise<void> {
    this.#token = await this.newToken();
  }

  async newToken(): Promise<string> {
    const answer = await this.call("POST", "/v1/sessions", { token: null, body: { pairing_code: PAIRING_CODE } });
    return answer.body.token;
  }

  async call(method: string, path: string, options: CallOptions = {}): Promise<Answer> {
    this.requests++;
    const headers: Record<string, string> = { ...options.headers };
    const token = options.token === undefined ? this.#token : options.token;
    if (token !== null) headers.authorization ??= `Bearer ${token}`;
    const init: RequestInit = { method, headers };
    if (options.body !== undefined) {
      headers["content-type"] ??= "application/json";
      init.body = typeof options.body === "string" ? options.body : JSON.stringify(options.body);
    }
    const response = await fetch(this.#url + path, init);
    return { status: response.status, headers: response.headers, body: await response.json() };
  }

  draft(body: unknown, options: CallOptions = {}): Promise<Answer> {
    return this.call("POST", "/v1/food-drafts", { ...options, body });
  }

  async stop(): Promise<void> {
    this.server.close();
    this.server.closeAllConnections();
    await once(this.server, "close");
  }
}

/** Runs a test against a server on a free local port and always stops it. */
export async function withServer(settings: Settings, run: (server: TestServer) => Promise<void>): Promise<void> {
  const server = await new TestServer(settings).start();
  try {
    await run(server);
  } finally {
    await server.stop();
  }
}

/** Waits for something the server does on its own time. Fails after two seconds instead of hanging. */
export async function until(condition: () => boolean): Promise<void> {
  const deadline = performance.now() + 2000;
  while (!condition()) {
    if (performance.now() > deadline) throw new Error(`Never became true: ${condition}`);
    await new Promise((resolve) => setTimeout(resolve, 2));
  }
}

const bigEndian = (value: number) => Buffer.from([value >> 8, value & 0xff]);

export function segment(marker: number, content: Buffer): Buffer {
  return Buffer.concat([Buffer.from([0xff, marker]), bigEndian(content.length + 2), content]);
}

export interface JpegOptions {
  width?: number;
  height?: number;
  /** Extra segments, placed before the frame header. */
  segments?: Buffer[];
  /** Bytes after the end of the picture. */
  trailing?: Buffer;
  frameMarker?: number;
  /** Pads the scan, to reach a certain file size. */
  scanBytes?: number;
}

/** The structure of a JPEG without a decodable picture, which is all the server looks at. */
export function makeJpeg(options: JpegOptions = {}): Buffer {
  const { width = 640, height = 480, segments = [], trailing = Buffer.alloc(0), frameMarker = 0xc0 } = options;
  const frame = Buffer.concat([Buffer.from([8]), bigEndian(height), bigEndian(width), Buffer.from([1, 1, 0x11, 0])]);
  return Buffer.concat([
    Buffer.from([0xff, 0xd8]),
    segment(0xe0, Buffer.from("JFIF\0\x01\x01\0\0\x01\0\x01\0\0", "latin1")),
    ...segments,
    segment(frameMarker, frame),
    segment(0xda, Buffer.from([1, 1, 0, 0, 63, 0])),
    // Data with a stuffed FF byte and a restart marker, which must not end the scan.
    Buffer.from([0x12, 0xff, 0x00, 0x34, 0xff, 0xd0, 0x56]),
    Buffer.alloc(options.scanBytes ?? 0, 0x55),
    Buffer.from([0xff, 0xd9]),
    trailing,
  ]);
}

export function image(id: string, options: JpegOptions = {}) {
  return { id, type: "image_jpeg", data: makeJpeg(options).toString("base64") };
}

let counter = 0;

/** A valid request with one picture. Every call gets a new request ID. */
export function draftBody(changes: Record<string, unknown> = {}) {
  counter += 1;
  return { request_id: `request-${counter}`, mode: "label", locale: "uk", inputs: [image("front")], ...changes };
}

const example = JSON.parse(readFileSync(new URL("fixtures/example-draft.json", import.meta.url), "utf8"));

/** The draft from the kit, fitted to a request made with `draftBody`. */
export function exampleDraft(requestId: string, evidenceId = "front"): FoodDraft {
  const draft = structuredClone(example) as FoodDraft;
  draft.request_id = requestId;
  for (const candidate of draft.candidates) {
    for (const observation of candidate.observations) observation.input_id = evidenceId;
  }
  return draft;
}
