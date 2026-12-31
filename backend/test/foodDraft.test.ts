import assert from "node:assert/strict";
import { test } from "node:test";
import { type Candidate, type FoodDraft, acceptDraft } from "../src/drafts/foodDraft.ts";
import type { DraftRequest } from "../src/drafts/request.ts";
import { ApiError } from "../src/errors.ts";
import { exampleDraft } from "./helpers.ts";

function request(changes: Partial<DraftRequest> = {}): DraftRequest {
  return {
    requestId: "request-1",
    mode: "label",
    locale: "uk",
    note: null,
    inputs: [{ id: "front", type: "text", text: "Ryba po grecku" }],
    fingerprint: "",
    ...changes,
  };
}

type Change = (candidate: Candidate, draft: FoodDraft) => void;

/** Applies a change to the kit's example and returns the broken rule, or "accepted". */
function check(change: Change, requestChanges: Partial<DraftRequest> = {}): string {
  const draftRequest = request(requestChanges);
  const draft = exampleDraft("request-1");
  draft.mode = draftRequest.mode;
  change(draft.candidates[0]!, draft);
  try {
    acceptDraft(draft, draftRequest);
    return "accepted";
  } catch (error) {
    assert.ok(error instanceof ApiError && error.code === "malformed_output");
    return error.reason;
  }
}

test("the kit's example is accepted", () => {
  assert.equal(check(() => {}), "accepted");
});

const REJECTED: [name: string, reason: string, change: Change, request?: Partial<DraftRequest>][] = [
  ["another request ID", "request_id_mismatch", (_, draft) => (draft.request_id = "request-2")],
  ["another mode", "mode_mismatch", (_, draft) => (draft.mode = "log")],
  ["out of scope with food", "out_of_scope_with_candidates", (_, draft) => (draft.mode = "out_of_scope")],
  ["a repeated candidate ID", "duplicate_candidate_id", (candidate, draft) => draft.candidates.push(candidate)],
  ["a candidate ID that is a sentence", "invalid_candidate_id", (candidate) => (candidate.candidate_id = "meal 1; drop")],
  ["no name", "unnamed_candidate", (candidate) => (candidate.name = " ")],
  ["evidence from a picture that was not sent", "unknown_evidence", (candidate) => (candidate.observations[0]!.input_id = "img-9")],
  ["evidence from a note that does not exist", "unknown_evidence", (candidate) => (candidate.observations[0]!.input_id = "note")],
  [
    "neither evidence nor assumption", "candidate_without_evidence",
    (candidate) => { candidate.observations = []; candidate.assumptions = []; },
  ],
  ["a negative amount", "negative_value", (candidate) => (candidate.portion.value = -200)],
  ["a negative nutrient", "negative_value", (candidate) => (candidate.facts[0]!.values[0]!.value = -1)],
  ["an absurd number", "value_out_of_range", (candidate) => (candidate.price = 1e12)],
  ["low above high", "range_not_ordered", (candidate) => Object.assign(candidate.portion, { low: 300, value: null, high: 200 })],
  ["central below low", "range_not_ordered", (candidate) => Object.assign(candidate.portion, { low: 300, value: 200, high: 400 })],
  ["more than the whole portion", "fraction_above_one", (candidate) => (candidate.consumed_fraction = 1.5)],
  [
    "more than the whole batch", "fraction_above_one",
    (candidate) => Object.assign(candidate.portion, { value: 1.25, unit: "fraction_of_batch" }),
  ],
  [
    "half of an amount that was already eaten", "fraction_applied_twice",
    (candidate) => { candidate.portion_meaning = "consumed"; candidate.consumed_fraction = 0.5; }, { note: "з'їв" },
  ],
  ["a full package eaten without anybody saying so", "consumed_without_statement", (candidate) => (candidate.portion_meaning = "consumed")],
  [
    "a dish on a menu marked as eaten", "consumed_without_statement",
    (candidate) => (candidate.portion_meaning = "consumed"), { mode: "menu", note: "обід" },
  ],
  ["a currency that is a weight unit", "currency_not_recognised", (candidate) => Object.assign(candidate, { price: 245, currency: "г" })],
  ["a currency with a number in it", "currency_not_recognised", (candidate) => Object.assign(candidate, { price: 245, currency: "245 g" })],
  ["zero as a basis", "inconsistent_basis", (candidate) => (candidate.facts[0]!.basis_value = 0)],
  ["values per 100 servings", "inconsistent_basis", (candidate) => (candidate.facts[0]!.basis_unit = "serving")],
  ["energy in grams", "unit_does_not_fit", (candidate) => (candidate.facts[0]!.values[0]!.unit = "g")],
  ["protein in kcal", "unit_does_not_fit", (candidate) => (candidate.facts[0]!.values[1]!.unit = "kcal")],
  ["an empty package", "empty_package", (candidate) => (candidate.package_net_g = 0)],
  ["control characters", "control_characters", (candidate) => (candidate.name = "Fish\u0000")],
  ["an essay instead of evidence", "output_text_too_long", (candidate) => (candidate.observations[0]!.evidence = "x".repeat(601))],
  [
    "too many candidates", "too_many_candidates",
    (candidate, draft) => (draft.candidates = Array.from({ length: 61 }, (_, i) => ({ ...candidate, candidate_id: `c${i}` }))),
  ],
  ["too many warnings", "too_many_items", (_, draft) => (draft.warnings = Array.from({ length: 61 }, () => "w"))],
  ["an extra field", "schema_violation", (candidate) => Object.assign(candidate, { heartRate: 60 })],
];

for (const [name, reason, change, requestChanges] of REJECTED) {
  test(`rejects ${name}`, () => assert.equal(check(change, requestChanges), reason));
}

const menuDish = (price: number, value: number, evidence: string): Change => (candidate) => {
  Object.assign(candidate, { price, currency: "UAH", package_net_g: null, portion_meaning: "served" });
  Object.assign(candidate.portion, { value, unit: "g", source: "menu" });
  candidate.observations = [{ input_id: "front", evidence }];
};

test("a price that came back as a weight is rejected", () => {
  for (const evidence of ["Скляна курка 245 ₴", "Скляна курка 245", "245 грн", "1245 г", "245 ₴, 350 г"]) {
    assert.equal(check(menuDish(245, 245, evidence), { mode: "menu" }), "price_read_as_weight", evidence);
  }
  const packagePrice: Change = (candidate) => {
    Object.assign(candidate, { price: 89, currency: "UAH", package_net_g: 89 });
    candidate.observations = [{ input_id: "front", evidence: "89 ₴" }];
  };
  assert.equal(check(packagePrice), "price_read_as_weight");
  const drinkPrice: Change = (candidate, draft) => {
    menuDish(95, 95, "Лимонад 95 ₴")(candidate, draft);
    candidate.portion.unit = "ml";
  };
  assert.equal(check(drinkPrice, { mode: "menu" }), "price_read_as_weight");
});

test("a dish that costs 250 and weighs 250 g is fine when the menu says so", () => {
  for (const evidence of ["Борщ 250 г 250 ₴", "Борщ 250г", "Barszcz 250 g, 250 zł"]) {
    assert.equal(check(menuDish(250, 250, evidence), { mode: "menu" }), "accepted", evidence);
  }
  assert.equal(check(menuDish(12.5, 12.5, "соус 12,5 г"), { mode: "menu" }), "accepted");
  assert.equal(check(menuDish(245, 350, "Скляна курка 350 г 245 ₴"), { mode: "menu" }), "accepted");
  const statedByUser: Change = (candidate, draft) => {
    menuDish(250, 250, "Борщ 250 ₴")(candidate, draft);
    candidate.portion.source = "user";
  };
  assert.equal(check(statedByUser, { mode: "log" }), "accepted");
});

test("accepts what a careful answer looks like", () => {
  const accepted: [Change, Partial<DraftRequest>?][] = [
    // Two thirds of a package, as the person stated.
    [(candidate) => (candidate.consumed_fraction = 2 / 3), { note: "2 з 3" }],
    [(candidate) => Object.assign(candidate, { portion_meaning: "consumed", consumed_fraction: null }), { note: "з'їв усе" }],
    [(candidate) => Object.assign(candidate, { portion_meaning: "consumed", consumed_fraction: 1 }), { note: "з'їв усе" }],
    // Hidden oil has no visible evidence, but it is stated as an assumption.
    [(candidate) => { candidate.observations = []; candidate.assumptions = ["10 г олії"]; }],
    [(candidate) => (candidate.observations[0]!.input_id = "note"), { note: "риба" }],
    [(candidate) => Object.assign(candidate.portion, { low: 200, value: 250, high: 320 }), { mode: "log" }],
    [(candidate) => (candidate.price = 0)],
    [(_, draft) => { draft.mode = "out_of_scope"; draft.candidates = []; }],
  ];
  for (const [change, requestChanges] of accepted) assert.equal(check(change, requestChanges), "accepted");
});
