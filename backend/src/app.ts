import { randomBytes } from "node:crypto";
import { type IncomingMessage, type Server, type ServerResponse, createServer } from "node:http";
import { setTimeout as delay } from "node:timers/promises";
import { describeCapabilities } from "./capabilities.ts";
import type { AiConfig, Config } from "./config.ts";
import { MockProvider } from "./drafts/mockProvider.ts";
import { OpenAiProvider } from "./drafts/openaiProvider.ts";
import type { FoodDraftProvider } from "./drafts/provider.ts";
import { parseDraftRequest } from "./drafts/request.ts";
import { DraftService } from "./drafts/service.ts";
import { ApiError } from "./errors.ts";
import { OpenFoodFactsClient } from "./foods/openFoodFacts.ts";
import { UsdaClient } from "./foods/usda.ts";
import { type Reply, errorReply, readJson, send } from "./http.ts";
import { matching, objectWithOnly, onlyParameters, requiredText } from "./input.ts";
import { RateLimiter } from "./limits.ts";
import { Log, type LogWriter, type RequestLog } from "./log.ts";
import { Sessions } from "./session.ts";
import type { Fetch } from "./upstream.ts";

/** Everything the server needs from the outside. Tests replace all of it. */
export interface Dependencies {
  fetch: Fetch;
  now: () => number;
  random: () => number;
  sleep: (ms: number, signal: AbortSignal) => Promise<void>;
  writeLog: LogWriter;
}

export const REAL_DEPENDENCIES: Dependencies = {
  fetch: (url, init) => fetch(url, init),
  now: Date.now,
  random: Math.random,
  sleep: (ms, signal) => delay(ms, undefined, { signal }),
  writeLog: (line) => process.stdout.write(`${line}\n`),
};

const PAIRINGS_PER_MINUTE = 10;
const PAIRING_BODY_BYTES = 1000;
const MINUTE_MS = 60_000;

interface Call {
  request: IncomingMessage;
  url: URL;
  parameter: string;
  sessionId: string;
  log: RequestLog;
}

interface Route {
  method: "GET" | "POST" | "DELETE";
  /** At most one {parameter}, always the last segment. */
  path: string;
  /** "open" needs no token. Everything else does. */
  access: "open" | "session";
  limiter: RateLimiter | null;
  handle(call: Call): Reply | Promise<Reply>;
}

export function createBackend(config: Config, overrides: Partial<Dependencies> = {}): Server {
  const deps = { ...REAL_DEPENDENCIES, ...overrides };
  const log = new Log(deps.writeLog, deps.now);
  const sessions = new Sessions({
    secret: config.sessionSecret,
    pairingCode: config.pairingCode,
    ttlSeconds: config.sessionTtlSeconds,
    now: deps.now,
  });
  const drafts = config.ai && new DraftService(config.ai, createProvider(config.ai, deps), deps.now);
  const usda = config.fdcApiKey === null ? null : new UsdaClient(config.fdcApiKey, deps.fetch, deps.now);
  const products = config.openFoodFacts ? new OpenFoodFactsClient(config.userAgent, deps.fetch, deps.now) : null;

  const perMinute = (limit: number) => new RateLimiter(limit, MINUTE_MS, deps.now);
  const lookups = perMinute(config.limits.lookupsPerMinute);

  const routes: Route[] = [
    {
      method: "GET",
      path: "/v1/health",
      access: "open",
      limiter: null,
      handle: () => ({ status: 200, body: { status: "ok" } }),
    },
    {
      method: "POST",
      path: "/v1/sessions",
      access: "open",
      limiter: perMinute(PAIRINGS_PER_MINUTE),
      async handle({ request }) {
        const body = objectWithOnly(await readJson(request, PAIRING_BODY_BYTES), ["pairing_code"]);
        const { token, expiresAt } = sessions.open(requiredText(body, "pairing_code"));
        return {
          status: 200,
          body: {
            token,
            token_type: "Bearer",
            expires_in: config.sessionTtlSeconds,
            expires_at: new Date(expiresAt).toISOString(),
          },
        };
      },
    },
    {
      method: "GET",
      path: "/v1/capabilities",
      access: "session",
      limiter: lookups,
      handle: () => ({ status: 200, body: describeCapabilities(config, drafts) }),
    },
    {
      method: "POST",
      path: "/v1/food-drafts",
      access: "session",
      limiter: perMinute(config.limits.draftsPerMinute),
      async handle({ request, sessionId, log: entry }) {
        if (!config.ai || !drafts) throw new ApiError("not_configured", "food_analysis_off");
        const body = await readJson(request, config.limits.bodyBytes);
        const draftRequest = parseDraftRequest(body, config.limits, config.ai.supportsImages);
        const { reply, replayed } = await drafts.create(sessionId, draftRequest, entry);
        if (!replayed) return { status: 200, body: reply };
        entry.outcome = "replayed";
        return { status: 200, body: reply, headers: { "idempotency-replayed": "true" } };
      },
    },
    {
      method: "DELETE",
      path: "/v1/food-drafts/{request_id}",
      access: "session",
      limiter: lookups,
      handle: ({ parameter, sessionId }) => ({
        status: 200, body: { cancelled: drafts?.cancel(sessionId, parameter.toLowerCase()) ?? false },
      }),
    },
    {
      method: "GET",
      path: "/v1/foods/search",
      access: "session",
      limiter: lookups,
      async handle({ url }) {
        if (!usda) throw new ApiError("not_configured", "food_search_off");
        onlyParameters(url, ["q", "locale"]);
        const query = url.searchParams.get("q") ?? "";
        if (query.length > 200) throw new ApiError("too_large", "query_too_long", { field: "q" });
        const locale = matching(url.searchParams.get("locale") ?? "en", /^[a-z]{2,3}(-[A-Za-z0-9]{2,8}){0,3}$/, "locale");
        return { status: 200, body: await usda.search(query, locale) };
      },
    },
    {
      method: "GET",
      path: "/v1/foods/{id}",
      access: "session",
      limiter: lookups,
      async handle({ url, parameter }) {
        if (!usda) throw new ApiError("not_configured", "food_search_off");
        onlyParameters(url, []);
        return { status: 200, body: await usda.food(parameter) };
      },
    },
    {
      method: "GET",
      path: "/v1/products/{barcode}",
      access: "session",
      limiter: lookups,
      async handle({ url, parameter }) {
        if (!products) throw new ApiError("not_configured", "product_lookup_off");
        onlyParameters(url, ["market"]);
        const market = url.searchParams.get("market")?.toUpperCase() ?? null;
        if (market !== null) matching(market, /^[A-Z]{2}$/, "market");
        return { status: 200, body: await products.product(parameter, market) };
      },
    },
  ];

  async function answer(request: IncomingMessage, entry: RequestLog): Promise<Reply> {
    const url = parseUrl(request.url);
    for (const route of routes) {
      const parameter = url && request.method === route.method ? matchPath(route.path, url.pathname) : null;
      if (!url || parameter === null) continue;
      entry.route = `${route.method} ${route.path}`;
      const sessionId = route.access === "session" ? sessions.verify(request.headers.authorization) : "";
      const wait = route.limiter?.take() ?? 0;
      if (wait > 0) throw new ApiError("rate_limited", "too_many_requests", { retryAfterSeconds: wait });
      return route.handle({ request, url, parameter, sessionId, log: entry });
    }
    throw new ApiError("not_found", "no_such_route");
  }

  async function serve(request: IncomingMessage, response: ServerResponse): Promise<void> {
    const startedAt = performance.now();
    const id = randomBytes(9).toString("base64url");
    const entry: RequestLog = { id, route: "unmatched", status: 0, outcome: "ok", ms: 0 };
    let reply: Reply;
    try {
      reply = await answer(request, entry);
    } catch (error) {
      const known = error instanceof ApiError ? error : new ApiError("internal_error", "unexpected");
      if (known !== error) log.crash(id, error);
      entry.outcome = known.code;
      entry.reason = known.reason;
      reply = errorReply(known);
    }
    entry.status = reply.status;
    entry.ms = Math.round(performance.now() - startedAt);
    if (response.destroyed) entry.outcome = "client_gone";
    else send(response, reply, id);
    log.request(entry);
  }

  const server = createServer(
    {
      maxHeaderSize: 8192,
      headersTimeout: 10_000,
      // Time to receive a whole request. A 16 MB upload on a slow mobile connection needs this long.
      requestTimeout: 180_000,
      // Longer than reverse proxies keep idle connections (Caddy: 2 minutes), so they never reuse a closed one.
      keepAliveTimeout: 130_000,
    },
    (request, response) => {
      serve(request, response).catch((error: unknown) => {
        log.crash("unhandled", error);
        response.destroy();
      });
    },
  );
  server.maxHeadersCount = 50;
  server.maxConnections = 100;

  const cleaner = setInterval(() => {
    drafts?.removeExpired();
    usda?.removeExpired();
    products?.removeExpired();
  }, MINUTE_MS).unref();
  server.once("close", () => clearInterval(cleaner));
  return server;
}

function createProvider(ai: AiConfig, deps: Dependencies): FoodDraftProvider {
  return ai.provider === "openai" ? new OpenAiProvider(ai, deps) : new MockProvider();
}

function parseUrl(target: string | undefined): URL | null {
  return target?.startsWith("/") ? URL.parse(target, "http://localhost") : null;
}

/** Returns the value of the {parameter}, an empty string for a path without one, or null when it does not match. */
function matchPath(template: string, path: string): string | null {
  const start = template.indexOf("{");
  if (start === -1) return path === template ? "" : null;
  const value = path.startsWith(template.slice(0, start)) ? path.slice(start) : "";
  return /^[\w-]{1,100}$/.test(value) ? value : null;
}
