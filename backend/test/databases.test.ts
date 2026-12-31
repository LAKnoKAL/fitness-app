import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { describe, test } from "node:test";
import { isStoreInternal, isValidBarcode } from "../src/foods/barcode.ts";
import { isoDate, readNutrients } from "../src/foods/usda.ts";
import { NUTRIENT_NAMES, parseNutrientUnit } from "../src/nutrients.ts";
import { FDC_KEY, type TestServer, json, withServer } from "./helpers.ts";

const fixture = (name: string) => JSON.parse(readFileSync(new URL(`fixtures/${name}`, import.meta.url), "utf8"));
const values = (facts: { values: { nutrient: string; value: number; unit: string }[] } | undefined) =>
  Object.fromEntries((facts?.values ?? []).map((row) => [`${row.nutrient} ${row.unit}`, row.value]));

describe("USDA FoodData Central", () => {
  const withUsda = (run: (server: TestServer) => Promise<void>) => withServer({ FDC_API_KEY: FDC_KEY, LOOKUPS_PER_MINUTE: "6000" }, run);

  test("search asks for generic foods only and keeps the key on the server", () =>
    withUsda(async (server) => {
      server.internet.answer(() => json(fixture("fdc-search.json")));
      const { status, body } = await server.call("GET", "/v1/foods/search?q=chicken%20breast&locale=en");
      assert.equal(status, 200);
      const [call] = server.internet.calls;
      assert.equal(call?.url, `https://api.nal.usda.gov/fdc/v1/foods/search?api_key=${FDC_KEY}`);
      assert.deepEqual(call.body, { query: "chicken breast", dataType: ["Foundation", "SR Legacy", "Survey (FNDDS)"], pageSize: 20 });
      assert.ok(!JSON.stringify(body).includes(FDC_KEY));
      assert.deepEqual(body.foods.map((food: { id: string }) => food.id), ["900001", "900002"], "the branded record is left out");
    }));

  test("a food keeps its ID, data type, date and per-100-g values in the database's own units", () =>
    withUsda(async (server) => {
      server.internet.answer(() => json(fixture("fdc-search.json")));
      const { body } = await server.call("GET", "/v1/foods/search?q=chicken&locale=en");
      const { facts, attribution, ...food } = body.foods[0];
      assert.deepEqual(food, {
        id: "900001", source: "usda_fdc", fdc_id: 900001, description: "Synthetic chicken, breast, cooked, roasted", data_type: "SR Legacy",
        publication_date: "2019-04-01", food_category: "Poultry Products", carbohydrate_convention: "total",
        retrieved_at: "2026-12-27T12:00:00.000Z",
      });
      assert.equal(attribution.licence, "CC0 1.0 Universal");
      assert.equal(facts.length, 1);
      assert.deepEqual([facts[0].basis_value, facts[0].basis_unit, facts[0].serving_g], [100, "g", null]);
      assert.deepEqual(values(facts[0]), {
        "energy kcal": 165, "protein g": 31.02, "fat g": 3.57, "carbohydrate g": 0, "sodium mg": 74, "vitamin_a ug": 6, "vitamin_d ug": 0.1,
        "folate_dfe ug": 4, "dha g": 0.02,
      });
      assert.deepEqual(facts[0].values[0], { nutrient: "energy", value: 165, unit: "kcal", qualifier: "equals", source_field: "Energy" });
    }));

  test("exactly one energy value is used, in a fixed order of preference", () => {
    const row = (nutrientName: string, unitName: string, value: number) => ({ nutrientName, unitName, value });
    const published = row("Energy", "KCAL", 100);
    const specific = row("Energy (Atwater Specific Factors)", "KCAL", 101);
    const general = row("Energy (Atwater General Factors)", "KCAL", 102);
    const kilojoules = row("Energy", "kJ", 418);
    const energy = (rows: object[]) => readNutrients(rows).map(({ value, unit, source_field }) => [value, unit, source_field]);
    assert.deepEqual(energy([kilojoules, general, specific, published]), [[100, "kcal", "Energy"]]);
    assert.deepEqual(energy([kilojoules, general, specific]), [[101, "kcal", "Energy (Atwater Specific Factors)"]]);
    assert.deepEqual(energy([kilojoules, general]), [[102, "kcal", "Energy (Atwater General Factors)"]]);
    // The app converts kJ exactly, so the number travels as published.
    assert.deepEqual(energy([kilojoules]), [[418, "kJ", "Energy"]]);
    assert.deepEqual(energy([]), []);
  });

  test("a nutrient counts only if both its name and its unit are the expected ones", () => {
    const rows = [
      { nutrientId: 1003, nutrientName: "Something new", unitName: "G", value: 9 },
      { nutrientId: 1087, nutrientName: "Calcium, Ca", unitName: "G", value: 9 },
      { nutrientId: 1089, nutrientName: "Iron, Fe", unitName: "furlong", value: 9 },
      { nutrientId: 1090, nutrientName: "Magnesium, Mg", unitName: "MG" },
      { nutrientId: 1091, nutrientName: "Phosphorus, P", unitName: "MG", value: null },
      { nutrientId: 1092, nutrientName: "Potassium, K", unitName: "MG", value: "9" },
      { nutrientId: 1095, nutrientName: "Zinc, Zn", unitName: "MG", value: -1 },
      { nutrientId: 1098, nutrientName: "Copper, Cu", unitName: "MG", value: 1 },
      { nutrientId: 1098, nutrientName: "Copper, Cu", unitName: "MG", value: 2 },
      null, 5, {},
    ];
    assert.deepEqual(readNutrients(rows), []);
    assert.deepEqual(readNutrients("nonsense"), []);
  });

  test("details are read from the nested layout and from the abridged one", () =>
    withUsda(async (server) => {
      const nested = fixture("fdc-food.json");
      const abridged = {
        ...nested, foodCategory: undefined,
        foodNutrients: nested.foodNutrients.map(({ nutrient, amount }: any) => ({ ...nutrient, amount, unitName: nutrient.unitName.toUpperCase() })),
      };
      const expected = { "energy kcal": 371, "protein g": 13.2, "selenium ug": 24.9, "vitamin_b7 ug": 19.4, "magnesium mg": 126 };
      for (const layout of [nested, abridged]) {
        server.internet.answer(() => json(layout));
        const { status, body } = await server.call("GET", "/v1/foods/900002");
        assert.equal(status, 200);
        assert.deepEqual(values(body.facts[0]), expected);
        assert.equal(body.publication_date, "2024-10-31");
        server.clock.advance(25 * 3600);
        await server.renewToken();
      }
      assert.equal(server.internet.calls[0]?.url, `https://api.nal.usda.gov/fdc/v1/food/900002?api_key=${FDC_KEY}`);
    }));

  test("answers are cached for a day", () =>
    withUsda(async (server) => {
      server.internet.answer(() => json(fixture("fdc-search.json")));
      const first = await server.call("GET", "/v1/foods/search?q=Chicken&locale=uk");
      const second = await server.call("GET", "/v1/foods/search?q=%20chicken%20&locale=uk");
      assert.deepEqual(first.body.foods, second.body.foods);
      assert.equal(server.internet.calls.length, 1);
    }));

  test("words that cannot match English descriptions get a hint", () =>
    withUsda(async (server) => {
      const cyrillic = await server.call("GET", `/v1/foods/search?q=${encodeURIComponent("куряче філе")}&locale=uk`);
      assert.deepEqual(cyrillic.body, { query: "куряче філе", hint: "english_only", foods: [] });
      assert.equal(server.internet.calls.length, 0);
      server.internet.answer(() => json({ foods: [] }));
      const polish = await server.call("GET", `/v1/foods/search?q=${encodeURIComponent("pierś z kurczaka")}&locale=pl`);
      assert.equal(polish.body.hint, "english_only");
      const english = await server.call("GET", "/v1/foods/search?q=unobtainium&locale=en-GB");
      assert.equal(english.body.hint, null);
      const mixed = await server.call("GET", `/v1/foods/search?q=${encodeURIComponent("філе")}&locale=en`);
      assert.equal(mixed.body.hint, "english_only");
    }));

  test("search operators are removed, too short words are refused", () =>
    withUsda(async (server) => {
      server.internet.answer(() => json({ foods: [] }));
      await server.call("GET", `/v1/foods/search?q=${encodeURIComponent('+"milk 3.25%" -fat (raw) low-fat*')}`);
      assert.equal(server.internet.calls[0]?.body.query, "milk 3.25% fat raw low-fat");
      for (const query of ["", "a", '"+"']) {
        const { body } = await server.call("GET", `/v1/foods/search?q=${encodeURIComponent(query)}`);
        assert.equal(body.error.reason, "query_too_short");
      }
      assert.equal((await server.call("GET", `/v1/foods/search?q=${"a".repeat(201)}`)).body.error.code, "too_large");
      assert.equal((await server.call("GET", "/v1/foods/search?q=egg&locale=!")).body.error.field, "locale");
    }));

  test("failures of the source become stable codes", () =>
    withUsda(async (server) => {
      const cases: [() => Response, string, string][] = [
        [() => json({ error: { code: "API_KEY_INVALID" } }, 403), "not_configured", "source_rejected_key"],
        [() => new Response("<html>400 Bad Request</html>", { status: 400 }), "invalid_request", "query_not_accepted"],
        [() => json({}, 503), "provider_unavailable", "source_error"],
        [() => new Response("<html>", { status: 200 }), "malformed_output", "unexpected_answer"],
        [() => json({}, 429, { "retry-after": "120" }), "rate_limited", "source_limit"],
        [() => { throw new TypeError("fetch failed"); }, "provider_unavailable", "source_unreachable"],
      ];
      for (const [index, [answer, code, reason]] of cases.entries()) {
        server.internet.answer(answer);
        const { body } = await server.call("GET", `/v1/foods/search?q=food${index}`);
        assert.deepEqual([body.error.code, body.error.reason], [code, reason]);
        if (code === "rate_limited") assert.equal(body.error.retry_after_seconds, 120);
      }
    }));

  test("a missing, branded or mismatched record is not found", () =>
    withUsda(async (server) => {
      const food = fixture("fdc-food.json");
      const answers = [() => json({}, 404), () => json({ ...food, dataType: "Branded" }), () => json({ ...food, fdcId: 5 }), () => json([])];
      for (const answer of answers) {
        server.internet.answer(answer);
        const { status, body } = await server.call("GET", "/v1/foods/900002");
        assert.equal(status, 404);
        assert.deepEqual(body, { error: { code: "not_found", reason: "no_generic_food" } });
      }
      assert.equal((await server.call("GET", "/v1/foods/abc")).status, 400);
    }));

  test("the hourly limit of the source is respected here, before the source has to block the key", () =>
    withUsda(async (server) => {
      server.internet.answer(() => json({ foods: [] }));
      for (let count = 0; count < 1000; count++) await server.call("GET", `/v1/foods/search?q=food${count}`);
      const limited = await server.call("GET", "/v1/foods/search?q=one%20more");
      assert.deepEqual(limited.body.error, { code: "rate_limited", reason: "source_limit", retry_after_seconds: 3600 });
      assert.equal(server.internet.calls.length, 1000);
    }));

  test("dates are read in both published forms", () => {
    assert.equal(isoDate("2019-04-01"), "2019-04-01");
    assert.equal(isoDate("4/1/2019"), "2019-04-01");
    assert.equal(isoDate("31/12/2019"), null);
    assert.equal(isoDate("April 2019"), null);
    assert.equal(isoDate(20190401), null);
  });
});

describe("Open Food Facts", () => {
  const BARCODE = "4006381333931";
  const withProducts = (run: (server: TestServer) => Promise<void>) => withServer({ LOOKUPS_PER_MINUTE: "6000" }, run);
  const lookUp = (server: TestServer, market = "UA") => server.call("GET", `/v1/products/${BARCODE}?market=${market}`);
  /** The fixture with other product fields and nutriments. */
  const product = (changes: object = {}, nutriments?: object) => {
    const record = fixture("off-product.json");
    Object.assign(record.product, changes);
    if (nutriments) record.product.nutriments = nutriments;
    return record;
  };

  test("a product is a lead with its source, licence and market, and only the asked fields are requested", () =>
    withServer({ HTTP_USER_AGENT: "TrackerTest/9.9 (contact not configured)" }, async (server) => {
      server.internet.answer(() => json(product()));
      const { status, body } = await lookUp(server);
      assert.equal(status, 200);
      const [call] = server.internet.calls;
      const url = new URL(call?.url ?? "");
      assert.equal(url.origin + url.pathname, `https://world.openfoodfacts.org/api/v2/product/${BARCODE}`);
      assert.match(url.searchParams.get("fields") ?? "", /^code,product_name,.*nutriments/);
      assert.equal((call?.init.headers as Record<string, string>)["user-agent"], "TrackerTest/9.9 (contact not configured)");
      const { facts: _facts, attribution, ...rest } = body;
      assert.deepEqual(rest, {
        barcode: BARCODE, source: "open_food_facts", is_lead_only: true, name: "Synthetic fish in tomato sauce",
        names: { uk: "Синтетична риба в томатному соусі" }, brand: "Testowa", quantity_text: "500 g", serving_size_text: "125 g",
        carbohydrate_convention: "unknown", countries: ["en:poland", "en:ukraine"], market: { requested: "UA", match: "yes" },
        last_modified: "2026-09-21T14:13:20.000Z", retrieved_at: "2026-12-27T12:00:00.000Z",
      });
      assert.deepEqual(attribution, {
        name: "Open Food Facts", text: "Data from Open Food Facts contributors", url: `https://world.openfoodfacts.org/product/${BARCODE}`,
        database_licence: "Open Database License (ODbL) 1.0", contents_licence: "Database Contents License (DbCL) 1.0",
      });
    }));

  test("kcal and kJ stay two values, and salt is not repeated as sodium", () =>
    withProducts(async (server) => {
      server.internet.answer(() => json(product()));
      const { facts } = (await lookUp(server)).body;
      assert.equal(facts.length, 1);
      assert.deepEqual([facts[0].basis_value, facts[0].basis_unit, facts[0].serving_g], [100, "g", null]);
      assert.deepEqual(values(facts[0]), {
        "energy kcal": 130, "energy kJ": 544, "fat g": 8.1, "saturated_fat g": 1.2, "carbohydrate g": 8.3, "sugars g": 0.5, "protein g": 5.2,
        "salt g": 0.9,
      });
      assert.equal(facts[0].values.length, 8, "the generic energy field repeats kJ and is left out");
      const sugars = facts[0].values.find((row: { nutrient: string }) => row.nutrient === "sugars");
      assert.deepEqual(sugars, { nutrient: "sugars", value: 0.5, unit: "g", qualifier: "less_than", source_field: "sugars" });
    }));

  test("per 100 g, per 100 ml and per serving are never mixed up", () =>
    withProducts(async (server) => {
      const cases: [object, object][] = [
        [{ quantity: "500 g", serving_size: "" }, { basis_value: 100, basis_unit: "g", serving_g: null }],
        [{ quantity: "1 l", serving_size: "250 ml" }, { basis_value: 100, basis_unit: "ml", serving_g: null }],
        [{ quantity: "0,5 л", serving_size: undefined }, { basis_value: 100, basis_unit: "ml", serving_g: null }],
        [{ quantity: "12 fl oz (355 ml)", serving_size: null }, { basis_value: 100, basis_unit: "ml", serving_g: null }],
        [{ quantity: "400 г", serving_size: "" }, { basis_value: 100, basis_unit: "g", serving_g: null }],
        // The record does not say what it is, or contradicts itself: the app has to ask.
        [{ quantity: "", serving_size: "" }, { basis_value: 100, basis_unit: "unknown", serving_g: null }],
        [{ quantity: "500 g", serving_size: "250 ml" }, { basis_value: 100, basis_unit: "unknown", serving_g: null }],
        [{ quantity: "6 eggs", serving_size: "1 piece" }, { basis_value: 100, basis_unit: "unknown", serving_g: null }],
        [{ nutrition_data_per: "100ml", quantity: "500 g" }, { basis_value: 100, basis_unit: "ml", serving_g: null }],
        [{ nutrition_data_per: "serving", serving_size: "125 g" }, { basis_value: 1, basis_unit: "serving", serving_g: 125 }],
        [{ nutrition_data_per: "serving", serving_size: "250 ml", serving_quantity: 250 }, { basis_value: 1, basis_unit: "serving", serving_g: null }],
        [{ nutrition_data_per: "serving", serving_size: "1 cup" }, { basis_value: 1, basis_unit: "serving", serving_g: null }],
      ];
      for (const [changes, expected] of cases) {
        server.internet.answer(() => json(product(changes)));
        const [facts, ...more] = (await lookUp(server)).body.facts;
        const { values: _values, ...basis } = facts;
        assert.deepEqual(basis, expected, JSON.stringify(changes));
        assert.equal(more.length, 0);
        server.clock.advance(25 * 3600);
        await server.renewToken();
      }
    }));

  test("the value the contributor typed wins, and a computed one is used only when its unit is certain", () =>
    withProducts(async (server) => {
      const cases: [object, object, object][] = [
        // Typed in mg. The computed field would be in grams.
        [{}, { fat_value: 8100, fat_unit: "mg", fat_100g: 8.1 }, { "fat mg": 8100 }],
        [{}, { fat_unit: "mg", fat_100g: 8.1 }, {}],
        [{}, { fat_100g: 8.1 }, {}],
        [{}, { fat_unit: "g", fat_100g: 8.1 }, { "fat g": 8.1 }],
        [{ nutrition_data_per: "serving" }, { fat_unit: "g", fat_100g: 8.1, fat_serving: 2.4 }, { "fat g": 2.4 }],
        // Nobody says what the typed value refers to, so only the computed one is safe.
        [{ nutrition_data_per: undefined }, { fat_unit: "g", fat_value: 2.4, fat_100g: 8.1 }, { "fat g": 8.1 }],
        [{}, { "energy-kcal_100g": 130 }, { "energy kcal": 130 }],
        [{}, { energy_unit: "kcal", energy_value: 130, energy_100g: 544 }, { "energy kcal": 130 }],
        [{}, { energy_unit: "kcal", energy_100g: 544 }, {}],
        [{}, { energy_unit: "kJ", energy_100g: 544 }, { "energy kJ": 544 }],
        [{}, { sodium_unit: "g", sodium_100g: 0.36 }, { "sodium g": 0.36 }],
        [{}, { fat_unit: "g", fat_100g: "8.1", proteins_unit: "g", proteins_100g: "about 5" }, { "fat g": 8.1 }],
        [{}, { fat_unit: "g", fat_value: -1, fat_100g: null }, {}],
      ];
      for (const [changes, nutriments, expected] of cases) {
        server.internet.answer(() => json(product(changes, nutriments)));
        const { body } = await lookUp(server);
        assert.deepEqual(values(body.facts[0]), expected, JSON.stringify(nutriments));
        server.clock.advance(25 * 3600);
        await server.renewToken();
      }
    }));

  test("no match is a plain 404 in every form the source may use", () =>
    withProducts(async (server) => {
      const answers = [
        () => json({ status: "failure", result: { id: "product_not_found" } }, 404),
        () => new Response("Not found", { status: 404 }),
        () => json({ code: BARCODE, status: 0, status_verbose: "product not found" }),
        () => json({ code: BARCODE, status: 0, product: { code: BARCODE } }),
        () => json({ code: BARCODE, status: "failure", errors: [] }),
      ];
      for (const answer of answers) {
        server.internet.answer(answer);
        const { status, body } = await lookUp(server);
        assert.equal(status, 404);
        assert.deepEqual(body, { error: { code: "not_found", reason: "no_product" } });
        server.clock.advance(3601);
        await server.renewToken();
      }
    }));

  test("found products are cached for a day, missing ones for an hour", () =>
    withProducts(async (server) => {
      server.internet.answer(() => json(product()));
      const first = await lookUp(server);
      server.clock.advance(23 * 3600);
      await server.renewToken();
      const second = await lookUp(server, "DE");
      assert.equal(server.internet.calls.length, 1);
      assert.equal(second.body.retrieved_at, first.body.retrieved_at, "the date says when the source was really asked");
      assert.deepEqual(second.body.market, { requested: "DE", match: "no" });
      server.clock.advance(3601);
      await server.renewToken();
      server.internet.answer(() => json({}, 404));
      assert.equal((await lookUp(server)).status, 404);
      assert.equal((await lookUp(server)).status, 404);
      assert.equal(server.internet.calls.length, 2);
      server.clock.advance(3601);
      await server.renewToken();
      await lookUp(server);
      assert.equal(server.internet.calls.length, 3);
    }));

  test("no more than 15 lookups a minute leave this server, cached answers still work", () =>
    withProducts(async (server) => {
      server.internet.answer((call) => {
        const [, code] = /product\/(\d+)/.exec(call.url) ?? [];
        return json({ ...product(), code, product: { ...product().product, code } });
      });
      const codes = Array.from({ length: 16 }, (_, index) => withCheckDigit(`4${String(index).padStart(11, "0")}`));
      for (const code of codes.slice(0, 15)) assert.equal((await server.call("GET", `/v1/products/${code}`)).status, 200, code);
      const limited = await server.call("GET", `/v1/products/${codes[15]}`);
      assert.deepEqual(limited.body.error, { code: "rate_limited", reason: "source_limit", retry_after_seconds: 60 });
      assert.equal((await server.call("GET", `/v1/products/${codes[0]}`)).status, 200);
      assert.equal(server.internet.calls.length, 15);
      server.clock.advance(60);
      assert.equal((await server.call("GET", `/v1/products/${codes[15]}`)).status, 200);
    }));

  test("a wrong check digit and codes printed by a shop never leave this server", () =>
    withProducts(async (server) => {
      const wrong = await server.call("GET", "/v1/products/4006381333930");
      assert.deepEqual(wrong.body, { error: { code: "invalid_request", reason: "invalid_barcode", field: "barcode" } });
      const weighedCheese = await server.call("GET", `/v1/products/${withCheckDigit("210012300456")}`);
      assert.deepEqual(weighedCheese.body, { error: { code: "not_found", reason: "store_internal_barcode" } });
      assert.equal(server.internet.calls.length, 0);
    }));

  test("an answer about another product or in another format is not passed on", () =>
    withProducts(async (server) => {
      const cases: [() => Response, string][] = [
        [() => json({ ...product(), code: "1", product: { ...product().product, code: "5901234123457" } }), "malformed_output"],
        [() => new Response("<html>", { status: 200 }), "malformed_output"],
        [() => json({}, 500), "provider_unavailable"],
        [() => json({}, 429), "rate_limited"],
      ];
      for (const [answer, code] of cases) {
        server.internet.answer(answer);
        assert.equal((await lookUp(server)).body.error.code, code);
      }
    }));

  test("the market is compared by country, and an empty list means unknown", () =>
    withProducts(async (server) => {
      const cases: [string, string[], string][] = [
        ["PL", ["en:poland"], "yes"], ["GB", ["en:united-kingdom"], "yes"], ["CZ", ["en:czech-republic"], "yes"], ["UA", ["en:world"], "yes"],
        ["UA", ["en:poland"], "no"], ["UA", [], "unknown"], ["XX", ["en:poland"], "unknown"],
      ];
      for (const [market, countries_tags, match] of cases) {
        server.internet.answer(() => json(product({ countries_tags })));
        assert.deepEqual((await lookUp(server, market)).body.market, { requested: market, match });
        server.clock.advance(25 * 3600);
        await server.renewToken();
      }
      server.internet.answer(() => json(product()));
      const { body } = await server.call("GET", `/v1/products/${BARCODE}`);
      assert.deepEqual(body.market, { requested: null, match: "unknown" });
    }));

  test("odd values in a record are dropped instead of breaking the answer", () =>
    withProducts(async (server) => {
      const odd = {
        product_name: 5, brands: "a\u0000b\n c".padEnd(400, "x"), quantity: ["500 g"], countries_tags: ["en:poland", 7, "<script>"],
        last_modified_t: 1e300, serving_quantity: "many", nutriments: "none",
      };
      server.internet.answer(() => json(product(odd)));
      const { status, body } = await lookUp(server);
      assert.equal(status, 200);
      assert.equal(body.name, "Синтетична риба в томатному соусі");
      assert.ok(body.brand.startsWith("a b c") && body.brand.length === 200);
      assert.deepEqual([body.quantity_text, body.countries, body.last_modified, body.facts], [null, ["en:poland"], null, []]);
    }));
});

function withCheckDigit(digits: string): string {
  const candidates = Array.from({ length: 10 }, (_, check) => digits + check);
  return candidates.find(isValidBarcode) ?? "";
}

test("barcode check digits are verified for every supported length", () => {
  for (const good of ["4006381333931", "5901234123457", "96385074", "036000291452", "10012345678902"]) assert.ok(isValidBarcode(good), good);
  for (const bad of ["4006381333932", "96385075", "036000291453", "400638133393", "", "4006381333931 ", "４００６３８１３３３９３１", "40063813339310"]) {
    assert.ok(!isValidBarcode(bad), bad);
  }
  for (const internal of ["2100123004562", "0212345678901", "0401234567890", "212345678901", "412345678901", "20123451", "01234565"]) {
    assert.ok(isStoreInternal(internal), internal);
  }
  for (const global of ["4006381333931", "5901234123457", "036000291452", "4820000000000", "96385074"]) assert.ok(!isStoreInternal(global), global);
});

test("units have one spelling", () => {
  const spellings = { G: "g", mg: "mg", UG: "ug", "µg": "ug", "μg": "ug", mcg: "ug", KCAL: "kcal", kJ: "kJ", IU: "IU" };
  for (const [text, unit] of Object.entries(spellings)) assert.equal(parseNutrientUnit(text), unit);
  for (const other of ["% vol", "", "tsp", null, 5]) assert.equal(parseNutrientUnit(other), null);
});

test("nutrient names are the ones the app stores", { skip: !appNames() }, () => {
  const missing = NUTRIENT_NAMES.filter((name) => !appNames()?.includes(`rawValue: "${name}"`));
  assert.deepEqual(missing, []);
});

/** Swift sources that define the names, when this folder still sits inside the app's repository. */
function appNames(): string | null {
  const folder = new URL("../../Packages/TrackerKit/Sources/TrackerDomain/Nutrition/", import.meta.url);
  try {
    return ["NutrientID.swift", "EnergyResolver.swift"].map((name) => readFileSync(new URL(name, folder), "utf8")).join("\n");
  } catch {
    return null;
  }
}
