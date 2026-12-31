import { ApiError } from "../errors.ts";
import { type JsonRecord, isRecord } from "../input.ts";
import { ExpiringMap, RateLimiter } from "../limits.ts";
import {
  type NutrientFacts, type NutrientName, type NutrientUnit, type NutrientValue, parseNutrientUnit,
} from "../nutrients.ts";
import type { Fetch } from "../upstream.ts";
import { isStoreInternal, isValidBarcode } from "./barcode.ts";
import { lookUp } from "./lookup.ts";

const SITE = "https://world.openfoodfacts.org";
/**
 * Version 3 is the current one, but the documentation describes the flat `nutriments` fields read below with version
 * 2, which is deprecated and still served. Moving on needs a live look at the version 3 answer first.
 */
const API = `${SITE}/api/v2/product`;
const FIELDS = [
  "code", "product_name", "product_name_uk", "product_name_en", "product_name_pl", "brands", "quantity",
  "serving_size", "serving_quantity", "nutrition_data_per", "nutriments", "countries_tags", "last_modified_t",
];
const MAX_RESPONSE_BYTES = 2_000_000;
/** Documented limit for product reads per address. Going over it can get the address banned. */
const REQUESTS_PER_MINUTE = 15;
const CACHE_FOUND_MS = 24 * 3_600_000;
const CACHE_MISSING_MS = 3_600_000;

export interface Product {
  barcode: string;
  source: "open_food_facts";
  /** Entered by volunteers and maybe for another market. The package in the hand always wins. */
  is_lead_only: true;
  name: string | null;
  names: Record<string, string>;
  brand: string | null;
  quantity_text: string | null;
  serving_size_text: string | null;
  carbohydrate_convention: "unknown";
  facts: NutrientFacts[];
  countries: string[];
  market: { requested: string | null; match: "yes" | "no" | "unknown" };
  last_modified: string | null;
  retrieved_at: string;
  attribution: { name: string; text: string; url: string; database_licence: string; contents_licence: string };
}

type StoredProduct = Omit<Product, "market">;

export class OpenFoodFactsClient {
  readonly #userAgent: string;
  readonly #fetch: Fetch;
  readonly #now: () => number;
  readonly #limiter: RateLimiter;
  readonly #cache: ExpiringMap<StoredProduct | "missing">;

  constructor(userAgent: string, fetch: Fetch, now: () => number) {
    this.#userAgent = userAgent;
    this.#fetch = fetch;
    this.#now = now;
    this.#limiter = new RateLimiter(REQUESTS_PER_MINUTE, 60_000, now);
    this.#cache = new ExpiringMap(500, now);
  }

  async product(barcode: string, market: string | null): Promise<Product> {
    if (!isValidBarcode(barcode)) throw new ApiError("invalid_request", "invalid_barcode", { field: "barcode" });
    if (isStoreInternal(barcode)) throw new ApiError("not_found", "store_internal_barcode");
    let product = this.#cache.get(barcode);
    if (!product) {
      product = await this.#load(barcode);
      this.#cache.set(barcode, product, product === "missing" ? CACHE_MISSING_MS : CACHE_FOUND_MS);
    }
    if (product === "missing") throw new ApiError("not_found", "no_product");
    return { ...product, market: { requested: market, match: marketMatch(market, product.countries) } };
  }

  removeExpired(): void {
    this.#cache.removeExpired();
  }

  async #load(barcode: string): Promise<StoredProduct | "missing"> {
    const { status, json } = await lookUp({
      fetch: this.#fetch,
      url: `${API}/${barcode}?fields=${FIELDS.join(",")}`,
      init: { method: "GET", headers: { accept: "application/json", "user-agent": this.#userAgent } },
      limiter: this.#limiter,
      maxBytes: MAX_RESPONSE_BYTES,
      now: this.#now,
    });
    // How a missing product is reported is not documented on the pages read, so every plausible form counts:
    // a 404, status 0, or an answer without a product.
    if (status === 404) return "missing";
    if (status !== 200) throw new ApiError("provider_unavailable", "source_error");
    if (!isRecord(json)) throw new ApiError("malformed_output", "unexpected_answer");
    if (json.status === 0 || !isRecord(json.product)) return "missing";
    const code = json.product.code ?? json.code;
    if (!isSameCode(code, barcode)) throw new ApiError("malformed_output", "different_product");
    return this.#readProduct(barcode, json.product);
  }

  #readProduct(barcode: string, product: JsonRecord): StoredProduct {
    const names: Record<string, string> = {};
    for (const language of ["uk", "en", "pl"]) {
      const name = shortText(product[`product_name_${language}`]);
      if (name) names[language] = name;
    }
    const countries = Array.isArray(product.countries_tags) ? product.countries_tags : [];
    const modified = toNumber(product.last_modified_t) ?? 0;
    return {
      barcode,
      source: "open_food_facts",
      is_lead_only: true,
      name: shortText(product.product_name) ?? Object.values(names)[0] ?? null,
      names,
      brand: shortText(product.brands),
      quantity_text: shortText(product.quantity),
      serving_size_text: shortText(product.serving_size),
      carbohydrate_convention: "unknown",
      facts: readFacts(product),
      countries: countries.filter((tag) => typeof tag === "string" && /^[a-z]{2}:[\w-]{2,60}$/.test(tag)).slice(0, 50),
      last_modified: modified > 0 && modified < 1e10 ? new Date(modified * 1000).toISOString() : null,
      retrieved_at: new Date(this.#now()).toISOString(),
      attribution: {
        name: "Open Food Facts",
        text: "Data from Open Food Facts contributors",
        url: `${SITE}/product/${barcode}`,
        database_licence: "Open Database License (ODbL) 1.0",
        contents_licence: "Database Contents License (DbCL) 1.0",
      },
    };
  }
}

/** Field names in Open Food Facts and the unit its computed values use. kcal and kJ stay two separate values. */
const NUTRIMENTS: [field: string, nutrient: NutrientName, unit: NutrientUnit][] = [
  ["energy-kcal", "energy", "kcal"],
  ["energy-kj", "energy", "kJ"],
  ["fat", "fat", "g"],
  ["saturated-fat", "saturated_fat", "g"],
  ["carbohydrates", "carbohydrate", "g"],
  ["sugars", "sugars", "g"],
  ["fiber", "fiber", "g"],
  ["proteins", "protein", "g"],
  ["salt", "salt", "g"],
  ["sodium", "sodium", "g"],
];

/**
 * Returns one column: the one the contributor copied from the package, per 100 g, per 100 ml or per serving.
 * Open Food Facts also computes the other column, which adds no information and would invite mixing the two.
 */
function readFacts(product: JsonRecord): NutrientFacts[] {
  const nutriments = isRecord(product.nutriments) ? product.nutriments : {};
  const isPerServing = product.nutrition_data_per === "serving";
  const suffix = isPerServing ? "serving" : "100g";
  const isBasisStated = isPerServing || product.nutrition_data_per === "100g" || product.nutrition_data_per === "100ml";
  const values: NutrientValue[] = [];
  const read = (field: string, nutrient: NutrientName, computedUnit: NutrientUnit) => {
    const statedUnit = parseNutrientUnit(nutriments[`${field}_unit`]);
    const unit = statedUnit ?? (field.startsWith("energy-") ? computedUnit : null);
    if (unit === null) return;
    // `_value` is what was typed, in `_unit`. The computed fields use grams, kcal or kJ whatever `_unit` says,
    // so they are safe only where both units are the same.
    const typed = isBasisStated ? toNumber(nutriments[`${field}_value`]) : null;
    const value = typed ?? (unit === computedUnit ? toNumber(nutriments[`${field}_${suffix}`]) : null);
    if (value === null) return;
    values.push({ nutrient, value, unit, qualifier: qualifier(nutriments[`${field}_modifier`]), source_field: field });
  };
  for (const [field, nutrient, unit] of NUTRIMENTS) read(field, nutrient, unit);
  // Older records have only a generic energy field. Its computed form is in kJ.
  if (!values.some((value) => value.nutrient === "energy")) read("energy", "energy", "kJ");
  // One is computed from the other. Salt is what European labels print.
  const kept = values.some((value) => value.nutrient === "salt")
    ? values.filter((value) => value.nutrient !== "sodium")
    : values;
  if (kept.length === 0) return [];

  if (isPerServing) {
    const isWeighed = measureKind(product.serving_size) === "g";
    const grams = isWeighed ? toNumber(product.serving_quantity) : null;
    return [{ basis_value: 1, basis_unit: "serving", serving_g: grams || null, values: kept }];
  }
  return [{ basis_value: 100, basis_unit: hundredOf(product), serving_g: null, values: kept }];
}

/** The `_100g` fields also hold values per 100 ml. Only the printed quantities tell which one it is. */
function hundredOf(product: JsonRecord): "g" | "ml" | "unknown" {
  if (product.nutrition_data_per === "100ml") return "ml";
  const kinds = new Set([measureKind(product.quantity), measureKind(product.serving_size)]);
  kinds.delete(null);
  const [kind] = kinds;
  return kinds.size === 1 && kind ? kind : "unknown";
}

function measureKind(text: unknown): "g" | "ml" | null {
  if (typeof text !== "string") return null;
  const hasUnit = (units: string) => new RegExp(`\\d\\s*(${units})(?!\\p{L})`, "iu").test(text);
  const isVolume = hasUnit("ml|cl|dl|l|litres?|liters?|fl\\.? ?oz|мл|л");
  const isMass = hasUnit("mg|g|gr|grams?|kg|oz|lbs?|г|гр|кг");
  return isVolume === isMass ? null : isVolume ? "ml" : "g";
}

function qualifier(modifier: unknown): NutrientValue["qualifier"] {
  if (modifier === "<" || modifier === "≤") return "less_than";
  return modifier === "~" ? "approximate" : "equals";
}

function toNumber(value: unknown): number | null {
  const number = typeof value === "string" && /^\d+(\.\d+)?$/.test(value) ? Number(value) : value;
  return typeof number === "number" && Number.isFinite(number) && number >= 0 ? number : null;
}

function shortText(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const text = value.replace(/[\p{Cc}\s]+/gu, " ").trim().slice(0, 200);
  return text || null;
}

/** Leading zeros differ between UPC-A and EAN-13 for the same product. */
function isSameCode(code: unknown, barcode: string): boolean {
  const digits = (text: string) => text.replace(/^0+/, "");
  return typeof code === "string" && digits(code) === digits(barcode);
}

/** Country names that differ between the Unicode data in Node and the tags of Open Food Facts. */
const OTHER_COUNTRY_NAMES: Record<string, string> = {
  BA: "bosnia-and-herzegovina",
  CZ: "czech-republic",
  TR: "turkey",
};

/** Compares an ISO country code with tags such as "en:ukraine". Unknown when the record lists no country. */
function marketMatch(market: string | null, countries: string[]): Product["market"]["match"] {
  if (market === null || countries.length === 0) return "unknown";
  const name = new Intl.DisplayNames(["en"], { type: "region" }).of(market) ?? market;
  if (name === market) return "unknown";
  const accepted = ["world", name.toLowerCase().replace(/[^a-z]+/g, "-"), OTHER_COUNTRY_NAMES[market]];
  return countries.some((tag) => accepted.includes(tag.slice(3))) ? "yes" : "no";
}
