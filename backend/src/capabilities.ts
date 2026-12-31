import type { Config } from "./config.ts";
import { formatUsd } from "./cost.ts";
import { DRAFT_BOUNDS } from "./drafts/foodDraft.ts";
import { EXTRACTION_VERSION } from "./drafts/prompt.ts";
import { REQUEST_MODES } from "./drafts/request.ts";
import { type DraftService, REPLAY_MINUTES } from "./drafts/service.ts";
import { costCeiling } from "./drafts/tokens.ts";
import { USDA_ATTRIBUTION } from "./foods/usda.ts";

/** Read on https://developers.openai.com/api/docs/guides/your-data on 2026-12-27. */
const OPENAI_RETENTION = {
  days: 30,
  used_for_training: false,
  note:
    "OpenAI keeps abuse monitoring logs for up to 30 days by default. They can contain the pictures, the note and " +
    "the answer. This server asks OpenAI not to store the response (store: false), which does not remove those " +
    "logs. Pictures are scanned for child abuse material, and a flagged picture can be kept for review. API data is " +
    "not used for training unless the owner of the API account opted in.",
  source: "https://developers.openai.com/api/docs/guides/your-data",
  checked_on: "2026-12-27",
};
const MOCK_RETENTION = {
  days: 0,
  used_for_training: false,
  note: "Sample data. Nothing leaves this server.",
  source: null,
  checked_on: null,
};

/** What the app shows before anybody agrees to send a picture: who gets it, what it costs, what is kept. */
export function describeCapabilities(config: Config, drafts: DraftService | null) {
  const { ai, limits } = config;
  const ceiling = ai && costCeiling(ai);
  return {
    food_drafts:
      ai && drafts
        ? {
            available: true,
            provider: ai.provider,
            recipient: ai.provider === "openai" ? "OpenAI (api.openai.com)" : null,
            is_sample_data: ai.provider === "mock",
            model: ai.model,
            supports_images: ai.supportsImages,
            image_detail: ai.imageDetail,
            modes: REQUEST_MODES,
            extraction_version: EXTRACTION_VERSION,
            price: {
              currency: "USD",
              input_per_million_tokens: ai.priceText.input,
              output_per_million_tokens: ai.priceText.output,
              checked_on: ai.priceText.checkedOn,
              at_most: ceiling && {
                request_usd: formatUsd(ceiling.request),
                picture_usd: formatUsd(ceiling.picture),
                text_usd: formatUsd(ceiling.text),
                thousand_characters_usd: formatUsd(ceiling.thousandCharacters),
              },
            },
            spending: {
              daily_limit_usd: formatUsd(ai.dailyLimit),
              used_today_usd: formatUsd(drafts.ledger.total),
              resets_at: new Date(drafts.ledger.resetsAt).toISOString(),
            },
            retention: ai.provider === "openai" ? OPENAI_RETENTION : MOCK_RETENTION,
          }
        : { available: false },
    foods: config.fdcApiKey ? { available: true, attribution: USDA_ATTRIBUTION } : { available: false },
    products: { available: config.openFoodFacts },
    limits: {
      body_bytes: limits.bodyBytes,
      images: limits.images,
      image_bytes: limits.imageBytes,
      image_pixels: limits.imagePixels,
      texts: limits.texts,
      text_characters: limits.textChars,
      note_characters: limits.noteChars,
      drafts_per_minute: limits.draftsPerMinute,
      lookups_per_minute: limits.lookupsPerMinute,
      candidates: DRAFT_BOUNDS.candidates,
      answer_timeout_seconds: ai ? ai.timeoutMs / 1000 : null,
    },
    server_storage: {
      on_disk: false,
      draft_replay_minutes: REPLAY_MINUTES,
    },
  };
}
