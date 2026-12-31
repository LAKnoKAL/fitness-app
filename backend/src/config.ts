import { existsSync, readFileSync } from "node:fs";
import { parseEnv } from "node:util";
import { type Price, costOf, formatUsd, microToPico, parseMicroUsd } from "./cost.ts";

/** Every setting and its default. README.md and .env.example are tested against this list. */
export const SETTINGS = {
  HOST: "127.0.0.1",
  PORT: "8787",
  PAIRING_CODE: "",
  SESSION_SECRET: "",
  SESSION_TTL_SECONDS: "900",
  AI_PROVIDER: "none",
  OPENAI_API_KEY: "",
  OPENAI_MODEL: "gpt-6-luna",
  OPENAI_IMAGE_DETAIL: "high",
  OPENAI_SUPPORTS_IMAGES: "on",
  PRICE_INPUT_USD_PER_MILLION: "0.10",
  PRICE_OUTPUT_USD_PER_MILLION: "0.50",
  DAILY_SPEND_LIMIT_USD: "0.50",
  MAX_OUTPUT_TOKENS: "16000",
  PROVIDER_TIMEOUT_SECONDS: "90",
  MAX_BODY_BYTES: "16000000",
  MAX_IMAGES: "10",
  MAX_IMAGE_BYTES: "2000000",
  MAX_IMAGE_PIXELS: "12500000",
  MAX_TEXTS: "10",
  MAX_TEXT_CHARS: "8000",
  MAX_NOTE_CHARS: "1000",
  DRAFTS_PER_MINUTE: "10",
  LOOKUPS_PER_MINUTE: "60",
  FDC_API_KEY: "",
  OPEN_FOOD_FACTS: "on",
  HTTP_USER_AGENT: "TrackerDiaryBackend/1.0 (contact not configured)",
} as const;

export type SettingName = keyof typeof SETTINGS;
export type Settings = Partial<Record<SettingName, string | undefined>>;

/** The day the default model and its price were read on OpenAI's pricing page. */
const DEFAULT_PRICE_CHECKED_ON = "2026-12-27";

export const IMAGE_DETAILS = ["low", "high", "original", "auto"] as const;
export type ImageDetail = (typeof IMAGE_DETAILS)[number];

export interface AiConfig {
  provider: "mock" | "openai";
  apiKey: string;
  model: string;
  imageDetail: ImageDetail;
  supportsImages: boolean;
  price: Price;
  /** Price per million tokens as configured, for display. */
  priceText: { input: string; output: string; checkedOn: string | null };
  dailyLimit: number;
  maxOutputTokens: number;
  timeoutMs: number;
}

export interface Limits {
  bodyBytes: number;
  images: number;
  imageBytes: number;
  imagePixels: number;
  texts: number;
  textChars: number;
  noteChars: number;
  draftsPerMinute: number;
  lookupsPerMinute: number;
}

export interface Config {
  host: string;
  port: number;
  pairingCode: string;
  sessionSecret: string;
  sessionTtlSeconds: number;
  /** Null when food analysis is switched off. */
  ai: AiConfig | null;
  limits: Limits;
  /** Null when no FoodData Central key is configured. */
  fdcApiKey: string | null;
  openFoodFacts: boolean;
  userAgent: string;
  /** Things that are allowed but worth reading at start-up. */
  notices: string[];
}

export class ConfigError extends Error {
  readonly problems: string[];

  constructor(problems: string[]) {
    super(problems.join("\n"));
    this.name = "ConfigError";
    this.problems = problems;
  }
}

/** Reads .env if there is one. Real environment variables win over the file. */
export function readSettings(envFile: URL, environment: NodeJS.ProcessEnv): Settings {
  const fromFile = existsSync(envFile) ? parseEnv(readFileSync(envFile, "utf8")) : {};
  // A misspelt spending limit would otherwise be ignored and the default used.
  const unknown = Object.keys(fromFile).filter((name) => !Object.hasOwn(SETTINGS, name));
  if (unknown.length > 0) throw new ConfigError(unknown.map((name) => `${name} in .env is not a known setting.`));
  const settings: Record<string, string | undefined> = { ...fromFile };
  for (const name of Object.keys(SETTINGS)) {
    if (environment[name] !== undefined) settings[name] = environment[name];
  }
  return settings;
}

/** Checks that the settings make sense together. Reports every problem at once and never repeats a secret. */
export function loadConfig(settings: Settings): Config {
  const problems: string[] = [];
  const notices: string[] = [];
  const isSet = (name: SettingName) => Boolean(settings[name]?.trim());
  const text = (name: SettingName) => settings[name]?.trim() || SETTINGS[name];

  function integer(name: SettingName, min: number, max: number): number {
    const value = /^\d{1,12}$/.test(text(name)) ? Number(text(name)) : NaN;
    if (value >= min && value <= max) return value;
    problems.push(`${name} must be a whole number from ${min} to ${max}.`);
    return min;
  }
  function choice<const Option extends string>(name: SettingName, options: readonly Option[]): Option {
    const found = options.find((option) => option === text(name));
    if (found === undefined) problems.push(`${name} must be one of: ${options.join(", ")}.`);
    return found ?? (options[0] as Option);
  }
  function microUsd(name: SettingName): number {
    const value = parseMicroUsd(text(name));
    if (value === null) problems.push(`${name} must be an amount in dollars such as 0.10.`);
    return value ?? 0;
  }
  function secret(name: SettingName, minLength: number): string {
    const value = text(name);
    if (!value) problems.push(`${name} is missing. Run "npm run setup" to create a .env with random secrets.`);
    else if (isExample(value)) problems.push(`${name} still has the example value.`);
    else if (value.length < minLength) problems.push(`${name} must have at least ${minLength} characters.`);
    return value;
  }

  const host = text("HOST");
  if (!["127.0.0.1", "::1", "localhost"].includes(host)) {
    notices.push("HOST accepts connections from other machines over plain HTTP. Put an HTTPS reverse proxy in front.");
  }
  const pairingCode = secret("PAIRING_CODE", 16);
  const sessionSecret = secret("SESSION_SECRET", 32);
  if (pairingCode && pairingCode === sessionSecret) problems.push("PAIRING_CODE and SESSION_SECRET must differ.");

  const limits: Limits = {
    bodyBytes: integer("MAX_BODY_BYTES", 10_000, 100_000_000),
    images: integer("MAX_IMAGES", 1, 50),
    imageBytes: integer("MAX_IMAGE_BYTES", 10_000, 20_000_000),
    imagePixels: integer("MAX_IMAGE_PIXELS", 10_000, 50_000_000),
    texts: integer("MAX_TEXTS", 1, 50),
    textChars: integer("MAX_TEXT_CHARS", 100, 100_000),
    noteChars: integer("MAX_NOTE_CHARS", 50, 10_000),
    draftsPerMinute: integer("DRAFTS_PER_MINUTE", 1, 600),
    lookupsPerMinute: integer("LOOKUPS_PER_MINUTE", 1, 6000),
  };
  const largestImageInBase64 = Math.ceil(limits.imageBytes / 3) * 4;
  if (limits.bodyBytes < largestImageInBase64 + 10_000) {
    problems.push("MAX_BODY_BYTES is too small for one image of MAX_IMAGE_BYTES in base64.");
  }

  const provider = choice("AI_PROVIDER", ["none", "mock", "openai"]);
  const model = text("OPENAI_MODEL");
  const apiKey = text("OPENAI_API_KEY");
  if (provider === "openai") {
    if (!apiKey) problems.push("AI_PROVIDER is openai, so OPENAI_API_KEY is required.");
    else if (isExample(apiKey) || /\s/.test(apiKey)) problems.push("OPENAI_API_KEY does not look like a real key.");
    if (!/^[\w.:-]{1,100}$/.test(model)) problems.push("OPENAI_MODEL is not a model ID.");
    // Costs shown in the app would be wrong if a different model kept the default price.
    const pricesSet = isSet("PRICE_INPUT_USD_PER_MILLION") && isSet("PRICE_OUTPUT_USD_PER_MILLION");
    if (model !== SETTINGS.OPENAI_MODEL && !pricesSet) {
      problems.push(`OPENAI_MODEL is ${model}, so set both PRICE_ settings to the price of that model.`);
    }
  } else if (apiKey) {
    notices.push(`OPENAI_API_KEY is set but AI_PROVIDER is ${provider}, so nothing is sent to OpenAI.`);
  }

  const price: Price = {
    inputPerToken: microUsd("PRICE_INPUT_USD_PER_MILLION"),
    outputPerToken: microUsd("PRICE_OUTPUT_USD_PER_MILLION"),
  };
  const dailyLimit = microToPico(microUsd("DAILY_SPEND_LIMIT_USD"));
  const maxOutputTokens = integer("MAX_OUTPUT_TOKENS", 1000, 128_000);
  const fullAnswer = costOf({ input: 0, output: maxOutputTokens }, price);
  if (provider === "openai" && dailyLimit < fullAnswer) {
    problems.push(`DAILY_SPEND_LIMIT_USD is below ${formatUsd(fullAnswer)}, the price of one full answer.`);
  }
  const timeoutMs = integer("PROVIDER_TIMEOUT_SECONDS", 1, 600) * 1000;
  const imageDetail = choice("OPENAI_IMAGE_DETAIL", IMAGE_DETAILS);
  const supportsImages = choice("OPENAI_SUPPORTS_IMAGES", ["on", "off"]) === "on";
  const hasDefaultPrice =
    model === SETTINGS.OPENAI_MODEL &&
    price.inputPerToken === parseMicroUsd(SETTINGS.PRICE_INPUT_USD_PER_MILLION) &&
    price.outputPerToken === parseMicroUsd(SETTINGS.PRICE_OUTPUT_USD_PER_MILLION);

  const shared = { imageDetail, dailyLimit, maxOutputTokens, timeoutMs };
  const ai: AiConfig | null =
    provider === "openai"
      ? {
          ...shared,
          provider,
          apiKey,
          model,
          supportsImages,
          price,
          priceText: {
            input: text("PRICE_INPUT_USD_PER_MILLION"),
            output: text("PRICE_OUTPUT_USD_PER_MILLION"),
            checkedOn: hasDefaultPrice ? DEFAULT_PRICE_CHECKED_ON : null,
          },
        }
      : provider === "mock"
        ? {
            ...shared,
            provider,
            apiKey: "",
            model: "mock",
            supportsImages: true,
            price: { inputPerToken: 0, outputPerToken: 0 },
            priceText: { input: "0", output: "0", checkedOn: null },
          }
        : null;

  const fdcApiKey = text("FDC_API_KEY");
  if (fdcApiKey && !/^\w{4,100}$/.test(fdcApiKey)) problems.push("FDC_API_KEY does not look like a data.gov key.");
  const userAgent = text("HTTP_USER_AGENT");
  if (!/^[\x20-\x7e]{3,200}$/.test(userAgent)) problems.push("HTTP_USER_AGENT must be 3 to 200 plain ASCII characters.");

  const config: Config = {
    host,
    port: integer("PORT", 0, 65_535),
    pairingCode,
    sessionSecret,
    sessionTtlSeconds: integer("SESSION_TTL_SECONDS", 60, 3600),
    ai,
    limits,
    fdcApiKey: fdcApiKey || null,
    openFoodFacts: choice("OPEN_FOOD_FACTS", ["on", "off"]) === "on",
    userAgent,
    notices,
  };
  if (problems.length > 0) throw new ConfigError(problems);
  return config;
}

function isExample(value: string): boolean {
  return /^(replace[-_ ]?me|change[-_ ]?me|example|your[-_ ])/i.test(value);
}
