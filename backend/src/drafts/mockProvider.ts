import { ApiError } from "../errors.ts";
import { type Candidate, type FoodDraft, NOTE_ID } from "./foodDraft.ts";
import type { FoodDraftProvider, ProviderReply } from "./provider.ts";
import type { DraftRequest, RequestMode } from "./request.ts";

/** Write one of these in the note to see how the app handles the failure. */
const FAILURES: [trigger: string, error: ApiError][] = [
  ["mock:refused", new ApiError("refused", "model_refusal")],
  ["mock:timeout", new ApiError("timeout", "provider_too_slow")],
  ["mock:unavailable", new ApiError("provider_unavailable", "provider_overloaded")],
  ["mock:rate-limit", new ApiError("rate_limited", "provider_rate_limit", { retryAfterSeconds: 20 })],
  ["mock:spend-limit", new ApiError("spend_limit", "provider_spend_limit")],
];

/**
 * Fixed answers for development. It never looks at a picture: the same request always gives the same draft, and
 * every draft says that it is sample data.
 */
export class MockProvider implements FoodDraftProvider {
  async extract(request: DraftRequest): Promise<ProviderReply> {
    const reply = { model: "mock", usage: { input: 0, output: 0 }, attempts: 1, upstreamStatus: null, upstreamCode: null };
    const failure = FAILURES.find(([trigger]) => request.note?.includes(trigger));
    if (failure) return { ...reply, error: failure[1], output: undefined };
    const isMalformed = request.note?.includes("mock:malformed");
    return { ...reply, error: null, output: isMalformed ? { candidates: "not a list" } : sampleDraft(request) };
  }
}

function sampleDraft(request: DraftRequest): FoodDraft {
  const isUkrainian = request.locale.startsWith("uk");
  const evidenceId = request.inputs[0]?.id ?? NOTE_ID;
  const candidates = SAMPLES[request.mode].map((sample, index) => ({
    ...sample,
    candidate_id: `c${index + 1}`,
    name: isUkrainian ? sample.name.uk : sample.name.en,
    observations: [{ input_id: evidenceId, evidence: sample.evidence }],
    assumptions: [],
  }));
  return {
    request_id: request.requestId,
    mode: request.mode,
    candidates: candidates.map(({ evidence: _evidence, ...candidate }) => candidate),
    question: request.mode === "menu" ? null : isUkrainian ? "Скільки грамів було в порції?" : "How many grams was the portion?",
    warnings: [isUkrainian ? "Тестові дані. Фото не аналізувалося." : "Sample data. The picture was not analysed."],
  };
}

type Sample = Omit<Candidate, "candidate_id" | "name" | "observations" | "assumptions"> & {
  name: { uk: string; en: string };
  evidence: string;
};

function dish(uk: string, en: string, price: number, availability: Candidate["availability"], evidence: string): Sample {
  return {
    name: { uk, en },
    evidence,
    role: "menu_option",
    availability,
    price,
    currency: "UAH",
    portion: { low: null, value: null, high: null, unit: "g", source: "unknown", state: "as_prepared" },
    portion_meaning: "served",
    consumed_fraction: null,
    package_net_g: null,
    pieces_per_package: null,
    dairy: "unknown",
    facts: [],
  };
}

const SAMPLES: Record<RequestMode, Sample[]> = {
  menu: [
    dish("Скляна курка", "Glass chicken", 239, "available", "Скляна курка 239 ₴"),
    dish("Рис з овочами", "Rice with vegetables", 145, "available", "Рис з овочами 145 ₴"),
    dish("Подвійна курка", "Double chicken", 389, "sold_out", "Подвійна курка 389 ₴, немає в наявності"),
  ],
  log: [
    {
      ...dish("Вівсянка з бананом", "Oatmeal with banana", 0, "unknown", "bowl"),
      role: "meal_component",
      price: null,
      currency: null,
      portion: { low: 200, value: 250, high: 320, unit: "g", source: "visual_estimate", state: "cooked" },
      dairy: "possible",
    },
  ],
  label: [
    {
      ...dish("Риба в томатному соусі", "Fish in tomato sauce", 0, "unknown", "Masa netto 500 g, w 100 g"),
      role: "packaged_product",
      price: null,
      currency: null,
      portion: { low: null, value: 500, high: null, unit: "g", source: "label", state: "as_sold" },
      portion_meaning: "package_net",
      package_net_g: 500,
      facts: [
        {
          basis_value: 100,
          basis_unit: "g",
          serving_g: null,
          values: [
            { nutrient: "energy", value: 130, unit: "kcal", qualifier: "equals", visible_text: "130 kcal" },
            { nutrient: "protein", value: 5.2, unit: "g", qualifier: "equals", visible_text: "Białko 5,2 g" },
            { nutrient: "fat", value: 8.1, unit: "g", qualifier: "equals", visible_text: "Tłuszcz 8,1 g" },
            { nutrient: "carbohydrate", value: 8.3, unit: "g", qualifier: "equals", visible_text: "Węglowodany 8,3 g" },
          ],
        },
      ],
    },
  ],
  correction: [
    {
      ...dish("Молоко 0,2%", "Milk 0.2%", 0, "unknown", "0,2%, 500 мл"),
      role: "beverage",
      price: null,
      currency: null,
      portion: { low: null, value: 500, high: null, unit: "ml", source: "user", state: "as_sold" },
      dairy: "explicit",
    },
  ],
};
