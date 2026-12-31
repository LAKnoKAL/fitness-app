import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { test } from "node:test";
import { FOOD_DRAFT_SCHEMA } from "../src/drafts/foodDraft.ts";
import { type JsonSchema, firstSchemaProblem, strictSchemaProblems } from "../src/drafts/jsonSchema.ts";
import { exampleDraft } from "./helpers.ts";

const kitSchema = new URL("../../Tracker-Claude-Kit/FoodDraft.schema.json", import.meta.url);
const problem = (value: unknown) => firstSchemaProblem(FOOD_DRAFT_SCHEMA, value);

test("the schema is the one from the kit", { skip: !existsSync(kitSchema) }, () => {
  assert.deepEqual(FOOD_DRAFT_SCHEMA, JSON.parse(readFileSync(kitSchema, "utf8")));
});

test("the schema fits the documented strict subset without any change", () => {
  assert.deepEqual(strictSchemaProblems(FOOD_DRAFT_SCHEMA), []);
});

test("the strict check notices every rule it stands for", () => {
  const field = (schema: JsonSchema): JsonSchema => ({
    type: "object", properties: { a: schema }, required: ["a"], additionalProperties: false,
  });
  const deep = Array.from({ length: 11 }).reduce<JsonSchema>((inner) => field(inner), { type: "string" });
  const many = Object.fromEntries(Array.from({ length: 5001 }, (_, index) => [`p${index}`, { type: "string" }]));
  const broken: [JsonSchema, RegExp][] = [
    [{ type: "array", items: { type: "string" } }, /root must be an object/],
    [{ type: "object", properties: {}, required: [] }, /additionalProperties must be false/],
    [{ ...field({ type: "string" }), required: [] }, /every property must be required/],
    [field({}), /no type/],
    [field({ type: "string", minLength: 2 } as JsonSchema), /minLength is not handled/],
    [deep, /more than 10 levels/],
    [{ type: "object", properties: many, required: Object.keys(many), additionalProperties: false }, /5,000/],
    [field({ type: "string", enum: Array.from({ length: 1001 }, (_, index) => `e${index}`) }), /1,000/],
    [field({ type: "string", enum: ["x".repeat(120_001)] }), /120,000/],
  ];
  for (const [schema, expected] of broken) assert.match(strictSchemaProblems(schema).join("\n"), expected);
});

test("the kit's example passes, with extra fields or an unknown mode it does not", () => {
  const example = exampleDraft("test-pair");
  assert.equal(problem(example), null);
  assert.equal(problem({ ...example, write_to_diary: true }), "$: unexpected field");
  assert.equal(problem({ ...example, mode: "prescribe" }), "$.mode: not an allowed value");
});

/** Walks schema and value together and calls back with every place that can be broken. */
function visit(
  schema: JsonSchema, value: any, replace: (value: unknown) => unknown, report: (place: string, broken: unknown) => void, path = "$",
): void {
  const wrongType = [schema.type].flat().includes("string") ? 12 : "text";
  report(`${path}: wrong type`, replace(wrongType));
  if (![schema.type].flat().includes("null")) report(`${path}: null`, replace(null));
  if (schema.enum) report(`${path}: unknown option`, replace("nonsense"));
  if (schema.type === "object") {
    report(`${path}: extra field`, replace({ ...value, heartRate: 60 }));
    for (const [name, child] of Object.entries(schema.properties ?? {})) {
      const { [name]: removed, ...rest } = value;
      report(`${path}.${name}: missing`, replace(rest));
      visit(child, removed, (inner) => replace({ ...value, [name]: inner }), report, `${path}.${name}`);
    }
  }
  if (schema.type === "array" && schema.items && value.length > 0) {
    const [first, ...rest] = value;
    visit(schema.items, first, (inner) => replace([inner, ...rest]), report, `${path}[0]`);
  }
}

test("breaking any single field of the example is noticed", () => {
  const broken: string[] = [];
  visit(FOOD_DRAFT_SCHEMA, exampleDraft("test-pair"), (value) => value, (place, value) => {
    assert.notEqual(problem(value), null, place);
    broken.push(place);
  });
  // Fields of the draft, a candidate, its portion, a fact, a value and an observation, several ways each.
  assert.ok(broken.length > 100, `only ${broken.length} places were tried`);
});

test("numbers must be finite and whole where the schema says so", () => {
  const draft = exampleDraft("test-pair");
  const candidate = draft.candidates[0]!;
  assert.equal(problem({ ...draft, candidates: [{ ...candidate, price: Infinity }] }), "$.candidates[0].price: wrong type");
  assert.equal(
    problem({ ...draft, candidates: [{ ...candidate, pieces_per_package: 2.5 }] }),
    "$.candidates[0].pieces_per_package: wrong type",
  );
});
