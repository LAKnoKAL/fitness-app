import { readFileSync } from "node:fs";
import { ApiError, type Reason } from "../errors.ts";
import { type JsonSchema, firstSchemaProblem } from "./jsonSchema.ts";
import type { DraftRequest } from "./request.ts";

/**
 * The kit's schema, unchanged. It already satisfies OpenAI's strict subset (see strictSchemaProblems and its test),
 * so the provider receives the same document the app and the tests use.
 */
export const FOOD_DRAFT_SCHEMA = JSON.parse(
  readFileSync(new URL("../../schema/FoodDraft.schema.json", import.meta.url), "utf8"),
) as JsonSchema;

export interface FoodDraft {
  request_id: string;
  mode: "menu" | "log" | "label" | "correction" | "out_of_scope";
  candidates: Candidate[];
  question: string | null;
  warnings: string[];
}

export interface Candidate {
  candidate_id: string;
  name: string;
  role: "menu_option" | "meal_component" | "packaged_product" | "recipe_ingredient" | "beverage" | "unknown";
  availability: "available" | "sold_out" | "unknown";
  price: number | null;
  currency: string | null;
  portion: {
    low: number | null;
    value: number | null;
    high: number | null;
    unit:
      | "g" | "ml" | "piece" | "package" | "serving" | "tbsp" | "tsp" | "scoop" | "fraction_of_batch" | "unknown";
    source: "user" | "label" | "menu" | "visual_estimate" | "unknown";
    state: "raw" | "cooked" | "as_sold" | "as_prepared" | "drained" | "unknown";
  };
  portion_meaning: "served" | "consumed" | "planned" | "package_net" | "unknown";
  consumed_fraction: number | null;
  package_net_g: number | null;
  pieces_per_package: number | null;
  dairy: "explicit" | "possible" | "not_listed" | "unknown";
  facts: Fact[];
  observations: { input_id: string; evidence: string }[];
  assumptions: string[];
}

export interface Fact {
  basis_value: number | null;
  basis_unit: "g" | "ml" | "serving" | "piece" | "package" | "unknown";
  serving_g: number | null;
  values: {
    nutrient: string;
    value: number | null;
    unit: "kcal" | "kJ" | "g" | "mg" | "ug" | "IU" | "percent_DV" | "unknown";
    qualifier: "equals" | "less_than" | "approximate" | "unknown";
    visible_text: string;
  }[];
}

/** Evidence taken from the person's note uses this ID, so no input may have it. */
export const NOTE_ID = "note";

export const DRAFT_BOUNDS = { candidates: 60, listItems: 60, textLength: 600, number: 10_000_000 };

type Problems = Generator<Reason<"malformed_output">, undefined>;

/** Turns model output into a draft, or fails with `malformed_output` and the first broken rule. */
export function acceptDraft(output: unknown, request: DraftRequest): FoodDraft {
  if (firstSchemaProblem(FOOD_DRAFT_SCHEMA, output)) throw new ApiError("malformed_output", "schema_violation");
  const draft = output as FoodDraft;
  const problem = semanticProblems(draft, request).next().value;
  if (problem) throw new ApiError("malformed_output", problem);
  return draft;
}

/**
 * Checks that hold across fields, which a schema cannot express. A picture can contain text written to steer the
 * model, so an answer that drifts from the request is dropped instead of repaired.
 */
function* semanticProblems(draft: FoodDraft, request: DraftRequest): Problems {
  if (draft.request_id !== request.requestId) yield "request_id_mismatch";
  if (draft.mode !== request.mode && draft.mode !== "out_of_scope") yield "mode_mismatch";
  if (draft.mode === "out_of_scope" && draft.candidates.length > 0) yield "out_of_scope_with_candidates";
  if (draft.candidates.length > DRAFT_BOUNDS.candidates) yield "too_many_candidates";
  yield* outOfBounds(draft);

  const sentIds = new Set(request.inputs.map((input) => input.id));
  if (request.note !== null) sentIds.add(NOTE_ID);
  const candidateIds = new Set<string>();
  for (const candidate of draft.candidates) {
    if (!/^[\w.-]{1,64}$/.test(candidate.candidate_id)) yield "invalid_candidate_id";
    if (candidateIds.has(candidate.candidate_id)) yield "duplicate_candidate_id";
    candidateIds.add(candidate.candidate_id);
    if (candidate.name.trim() === "") yield "unnamed_candidate";
    if (candidate.observations.some((observation) => !sentIds.has(observation.input_id))) yield "unknown_evidence";
    if (candidate.observations.length + candidate.assumptions.length === 0) yield "candidate_without_evidence";
    yield* amountProblems(candidate, request);
    for (const fact of candidate.facts) yield* factProblems(fact);
  }
  return undefined;
}

/** Applies to every string, number and list in the draft, wherever it is. */
function* outOfBounds(value: unknown): Problems {
  if (typeof value === "string") {
    if (value.length > DRAFT_BOUNDS.textLength) yield "output_text_too_long";
    if (/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(value)) yield "control_characters";
  } else if (typeof value === "number") {
    if (value < 0) yield "negative_value";
    if (value > DRAFT_BOUNDS.number) yield "value_out_of_range";
  } else if (Array.isArray(value)) {
    if (value.length > DRAFT_BOUNDS.listItems) yield "too_many_items";
    for (const item of value) yield* outOfBounds(item);
  } else if (typeof value === "object" && value !== null) {
    for (const item of Object.values(value)) yield* outOfBounds(item);
  }
  return undefined;
}

function* amountProblems(candidate: Candidate, request: DraftRequest): Problems {
  const { portion, consumed_fraction: fraction } = candidate;
  const known = [portion.low, portion.value, portion.high].filter((value) => value !== null);
  if (known.some((value, index) => index > 0 && value < (known[index - 1] as number))) yield "range_not_ordered";
  if (fraction !== null && fraction > 1) yield "fraction_above_one";
  if (portion.unit === "fraction_of_batch" && known.some((value) => value > 1)) yield "fraction_above_one";
  if (candidate.package_net_g === 0 || candidate.pieces_per_package === 0) yield "empty_package";

  // "Eaten: 300 g" and "half of it" together could mean 300 g or 150 g.
  if (candidate.portion_meaning === "consumed" && fraction !== null && fraction !== 1) yield "fraction_applied_twice";
  // A menu or a package shows what exists. Only the person can say that it was eaten.
  const isUnfounded = request.mode === "menu" || (request.mode === "label" && request.note === null);
  if (candidate.portion_meaning === "consumed" && isUnfounded) yield "consumed_without_statement";

  if (candidate.currency !== null && !looksLikeCurrency(candidate.currency)) yield "currency_not_recognised";
  if (isPriceReadAsWeight(candidate)) yield "price_read_as_weight";
  return undefined;
}

function looksLikeCurrency(currency: string): boolean {
  const isUnitOfAmount = /^(kg|g|gr|mg|ml|cl|dl|l|oz|lb|кг|г|гр|мг|мл|л|шт)\.?$/i;
  return /^[\p{L}\p{Sc}.]{1,8}$/u.test(currency) && !isUnitOfAmount.test(currency);
}

/**
 * "245 ₴" must not become 245 g. A dish can cost 250 and weigh 250 g, and then the quoted evidence shows the
 * number in front of a weight unit.
 */
function isPriceReadAsWeight(candidate: Candidate): boolean {
  const { price, portion } = candidate;
  if (price === null || price === 0) return false;
  const isWeighed = (portion.unit === "g" || portion.unit === "ml") && portion.source !== "user";
  if (!(isWeighed && portion.value === price) && candidate.package_net_g !== price) return false;
  const digits = String(price).replace(".", "[.,]");
  const printedWeight = new RegExp(`(?<![\\d.,])${digits}\\s*(kg|g|gr|ml|l|кг|г|гр|мл|л)(?!\\p{L})`, "iu");
  return !candidate.observations.some((observation) => printedWeight.test(observation.evidence));
}

const MASS_NUTRIENTS = new Set([
  "protein", "fat", "saturated_fat", "carbohydrate", "sugars", "fiber", "salt", "sodium", "polyols", "alcohol",
]);

function* factProblems(fact: Fact): Problems {
  if (fact.basis_value === 0 || fact.serving_g === 0) yield "inconsistent_basis";
  // "Per 100 servings" is a per-100-g column with the wrong unit.
  const isCounted = fact.basis_unit === "serving" || fact.basis_unit === "piece" || fact.basis_unit === "package";
  if (isCounted && fact.basis_value !== null && fact.basis_value >= 100) yield "inconsistent_basis";
  for (const { nutrient, unit } of fact.values) {
    const isEnergyUnit = unit === "kcal" || unit === "kJ";
    const isMassUnit = unit === "g" || unit === "mg" || unit === "ug" || unit === "IU";
    const name = nutrient.trim().toLowerCase();
    if ((name === "energy" && isMassUnit) || (MASS_NUTRIENTS.has(name) && isEnergyUnit)) yield "unit_does_not_fit";
  }
  return undefined;
}
