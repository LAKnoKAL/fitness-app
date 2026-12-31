import { ApiError } from "../errors.ts";
import { isRecord, type JsonRecord } from "../input.ts";
import { ExpiringMap, RateLimiter } from "../limits.ts";
import {
  type NutrientFacts, type NutrientName, type NutrientUnit, type NutrientValue, parseNutrientUnit,
} from "../nutrients.ts";
import type { Fetch } from "../upstream.ts";
import { lookUp } from "./lookup.ts";

const BASE = "https://api.nal.usda.gov/fdc/v1";
/** Generic foods only. Branded records are US packages, and the package in the hand is a better source. */
const DATA_TYPES = ["Foundation", "SR Legacy", "Survey (FNDDS)"];
const RESULTS = 20;
/** A search answer carries over a hundred nutrients per food, about 40 KB each. */
const MAX_RESPONSE_BYTES = 8_000_000;
const CACHE_MS = 24 * 3_600_000;
/** Documented limit: 1,000 requests an hour per address, then the key is blocked for an hour. */
const REQUESTS_PER_HOUR = 1000;

export const USDA_ATTRIBUTION = {
  name: "USDA FoodData Central",
  text: "U.S. Department of Agriculture, Agricultural Research Service. FoodData Central. fdc.nal.usda.gov.",
  url: "https://fdc.nal.usda.gov/",
  licence: "CC0 1.0 Universal",
};

export interface UsdaFood {
  id: string;
  source: "usda_fdc";
  fdc_id: number;
  description: string;
  data_type: string;
  publication_date: string | null;
  food_category: string | null;
  /** "Carbohydrate, by difference" includes fibre. */
  carbohydrate_convention: "total";
  facts: NutrientFacts[];
  retrieved_at: string;
  attribution: typeof USDA_ATTRIBUTION;
}

export interface UsdaSearch {
  query: string;
  /** Set when nothing was found and the words were probably not English, the only language of the descriptions. */
  hint: "english_only" | null;
  foods: UsdaFood[];
}

export class UsdaClient {
  readonly #apiKey: string;
  readonly #fetch: Fetch;
  readonly #now: () => number;
  readonly #limiter: RateLimiter;
  readonly #searches: ExpiringMap<UsdaFood[]>;
  readonly #foods: ExpiringMap<UsdaFood>;

  constructor(apiKey: string, fetch: Fetch, now: () => number) {
    this.#apiKey = apiKey;
    this.#fetch = fetch;
    this.#now = now;
    this.#limiter = new RateLimiter(REQUESTS_PER_HOUR, 3_600_000, now);
    this.#searches = new ExpiringMap(200, now);
    this.#foods = new ExpiringMap(500, now);
  }

  async search(text: string, locale: string): Promise<UsdaSearch> {
    const query = searchWords(text);
    if (query.length < 2) throw new ApiError("invalid_request", "query_too_short", { field: "q" });
    // Without a Latin letter nothing can match, so the words stay here.
    const isEnglishPossible = /\p{Script=Latin}/u.test(query);
    const foods = isEnglishPossible ? await this.#find(query) : [];
    const isLikelyForeign = !isEnglishPossible || !locale.startsWith("en");
    return { query, hint: foods.length === 0 && isLikelyForeign ? "english_only" : null, foods };
  }

  async #find(query: string): Promise<UsdaFood[]> {
    const key = query.toLowerCase();
    const cached = this.#searches.get(key);
    if (cached) return cached;
    const answer = await this.#request("/foods/search", { query, dataType: DATA_TYPES, pageSize: RESULTS });
    if (!isRecord(answer) || !Array.isArray(answer.foods)) throw new ApiError("malformed_output", "unexpected_answer");
    const foods = answer.foods.map((food) => this.#readFood(food)).filter((food) => food !== null);
    this.#searches.set(key, foods, CACHE_MS);
    return foods;
  }

  async food(id: string): Promise<UsdaFood> {
    if (!/^\d{1,9}$/.test(id)) throw new ApiError("invalid_request", "invalid_value", { field: "id" });
    const cached = this.#foods.get(id);
    if (cached) return cached;
    const food = this.#readFood(await this.#request(`/food/${id}`));
    // Null also covers branded records, whose basis can be 100 g or 100 ml.
    if (!food || food.id !== id) throw new ApiError("not_found", "no_generic_food");
    this.#foods.set(id, food, CACHE_MS);
    return food;
  }

  removeExpired(): void {
    this.#searches.removeExpired();
    this.#foods.removeExpired();
  }

  async #request(path: string, body?: object): Promise<unknown> {
    const { status, json } = await lookUp({
      fetch: this.#fetch,
      // The documentation allows the key in the query string only.
      url: `${BASE}${path}?api_key=${encodeURIComponent(this.#apiKey)}`,
      init: body
        ? { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }
        : { method: "GET" },
      limiter: this.#limiter,
      maxBytes: MAX_RESPONSE_BYTES,
      now: this.#now,
    });
    if (status === 200) return json;
    if (status === 404) throw new ApiError("not_found", "no_generic_food");
    if (status === 400) throw new ApiError("invalid_request", "query_not_accepted", { field: "q" });
    if (status === 401 || status === 403) throw new ApiError("not_configured", "source_rejected_key");
    throw new ApiError("provider_unavailable", "source_error");
  }

  /** Null for anything that is not a generic food with a known identity. */
  #readFood(food: unknown): UsdaFood | null {
    if (!isRecord(food) || !Number.isSafeInteger(food.fdcId) || typeof food.description !== "string") return null;
    if (typeof food.dataType !== "string" || !DATA_TYPES.includes(food.dataType)) return null;
    const category = isRecord(food.foodCategory) ? food.foodCategory.description : food.foodCategory;
    return {
      id: String(food.fdcId),
      source: "usda_fdc",
      fdc_id: food.fdcId as number,
      description: food.description.slice(0, 300),
      data_type: food.dataType,
      publication_date: isoDate(food.publishedDate) ?? isoDate(food.publicationDate),
      food_category: typeof category === "string" && category ? category.slice(0, 100) : null,
      carbohydrate_convention: "total",
      facts: [{ basis_value: 100, basis_unit: "g", serving_g: null, values: readNutrients(food.foodNutrients) }],
      retrieved_at: new Date(this.#now()).toISOString(),
      attribution: USDA_ATTRIBUTION,
    };
  }
}

type Identity = [name: string, unit: NutrientUnit];

/**
 * How a published nutrient is recognised: by name and unit, both taken from the response. Where several published
 * fields describe one nutrient they are listed in order of preference. The first one present is used and the others
 * are ignored, so alternative measurements of the same thing are never added up.
 */
const IDENTITIES: Partial<Record<NutrientName, Identity[]>> = {
  energy: [
    ["Energy", "kcal"],
    ["Energy (Atwater Specific Factors)", "kcal"],
    ["Energy (Atwater General Factors)", "kcal"],
    ["Energy", "kJ"],
  ],
  protein: [["Protein", "g"]],
  fat: [["Total lipid (fat)", "g"]],
  saturated_fat: [["Fatty acids, total saturated", "g"]],
  carbohydrate: [["Carbohydrate, by difference", "g"]],
  sugars: [["Total Sugars", "g"], ["Sugars, total including NLEA", "g"], ["Sugars, total", "g"]],
  fiber: [["Fiber, total dietary", "g"]],
  sodium: [["Sodium, Na", "mg"]],
  alcohol: [["Alcohol, ethyl", "g"]],
  vitamin_a: [["Vitamin A, RAE", "ug"]],
  vitamin_c: [["Vitamin C, total ascorbic acid", "mg"]],
  vitamin_d: [["Vitamin D (D2 + D3)", "ug"], ["Vitamin D (D2 + D3), International Units", "IU"]],
  vitamin_e: [["Vitamin E (alpha-tocopherol)", "mg"]],
  vitamin_k: [["Vitamin K (phylloquinone)", "ug"]],
  vitamin_b1: [["Thiamin", "mg"]],
  vitamin_b2: [["Riboflavin", "mg"]],
  vitamin_b3: [["Niacin", "mg"]],
  vitamin_b5: [["Pantothenic acid", "mg"]],
  vitamin_b6: [["Vitamin B-6", "mg"]],
  vitamin_b7: [["Biotin", "ug"]],
  vitamin_b12: [["Vitamin B-12", "ug"]],
  // Folic acid is already inside the DFE figure, so it is not listed as a second amount.
  folate_dfe: [["Folate, DFE", "ug"]],
  calcium: [["Calcium, Ca", "mg"]],
  iron: [["Iron, Fe", "mg"]],
  magnesium: [["Magnesium, Mg", "mg"]],
  zinc: [["Zinc, Zn", "mg"]],
  potassium: [["Potassium, K", "mg"]],
  phosphorus: [["Phosphorus, P", "mg"]],
  iodine: [["Iodine, I", "ug"]],
  selenium: [["Selenium, Se", "ug"]],
  copper: [["Copper, Cu", "mg"]],
  manganese: [["Manganese, Mn", "mg"]],
  molybdenum: [["Molybdenum, Mo", "ug"]],
  epa: [["PUFA 20:5 n-3 (EPA)", "g"]],
  dha: [["PUFA 22:6 n-3 (DHA)", "g"]],
};

export function readNutrients(rows: unknown): NutrientValue[] {
  const published = (Array.isArray(rows) ? rows : []).map(readRow).filter((row) => row !== null);
  const values: NutrientValue[] = [];
  for (const [nutrient, identities] of Object.entries(IDENTITIES) as [NutrientName, Identity[]][]) {
    for (const [name, unit] of identities) {
      const matches = published.filter((row) => row.name === name.toLowerCase() && row.unit === unit);
      const first = matches[0];
      if (!first) continue;
      // Two different amounts under one name: there is no telling which is right, so the nutrient stays unknown.
      if (matches.every((row) => row.value === first.value)) {
        values.push({ nutrient, value: first.value, unit, qualifier: "equals", source_field: name });
      }
      break;
    }
  }
  return values;
}

/**
 * Reads the three layouts FoodData Central is known to use. Search answers are flat (`nutrientName`, `value`), which
 * saved responses confirm. Details nest the nutrient and call the number `amount`, and the abridged form has a plain
 * `name`. The last two have not been checked against the live API.
 */
function readRow(row: unknown): { name: string; unit: NutrientUnit; value: number } | null {
  if (!isRecord(row)) return null;
  const nutrient: JsonRecord = isRecord(row.nutrient) ? row.nutrient : {};
  const name = row.nutrientName ?? nutrient.name ?? row.name;
  const unit = parseNutrientUnit(row.unitName ?? nutrient.unitName);
  const value = row.value ?? row.amount;
  if (typeof name !== "string" || unit === null) return null;
  if (typeof value !== "number" || !Number.isFinite(value) || value < 0) return null;
  return { name: name.trim().toLowerCase(), unit, value };
}

/** Accepts 2019-04-01 and the US form 4/1/2019. */
export function isoDate(value: unknown): string | null {
  if (typeof value !== "string") return null;
  if (/^\d{4}-\d{2}-\d{2}/.test(value)) return value.slice(0, 10);
  const [, month, day, year] = /^(\d{1,2})\/(\d{1,2})\/(\d{4})$/.exec(value) ?? [];
  if (!month || !day || !year || Number(month) > 12) return null;
  return `${year}-${month.padStart(2, "0")}-${day.padStart(2, "0")}`;
}

/** Drops quotes, brackets and other search operators: the search endpoint answers some of them with a bare 400. */
function searchWords(text: string): string {
  return text
    .normalize("NFC")
    .replace(/[^\p{L}\p{M}\p{N}%.,'\- ]+/gu, " ")
    .replace(/(^| )-+/g, "$1")
    .replace(/ +/g, " ")
    .trim();
}
