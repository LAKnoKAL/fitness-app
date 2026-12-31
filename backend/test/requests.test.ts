import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import http from "node:http";
import { after, before, describe, test } from "node:test";
import { type Answer, TestServer, WITH_OPENAI, draftBody, exampleDraft, image, makeJpeg, openAiAnswer } from "./helpers.ts";

/** The provider always answers well here, so every failure comes from the request itself. */
describe("what a food request may contain", () => {
  const server = new TestServer({
    ...WITH_OPENAI, MAX_IMAGES: "3", MAX_IMAGE_BYTES: "10000", MAX_IMAGE_PIXELS: "1000000", MAX_BODY_BYTES: "60000",
    MAX_TEXTS: "2", MAX_TEXT_CHARS: "100", MAX_NOTE_CHARS: "50", DRAFTS_PER_MINUTE: "600",
  });
  before(async () => {
    await server.start();
    server.internet.answer((call) => {
      const [, requestId] = /request_id: (\S+)/.exec(call.body.instructions) ?? [];
      const [, evidence] = /input IDs: ([\w-]+)/.exec(call.body.instructions) ?? [];
      const hasNote = call.body.instructions.includes("user note: in the first part");
      return openAiAnswer(exampleDraft(requestId ?? "", evidence === "none" && hasNote ? "note" : evidence));
    });
  });
  after(() => server.stop());

  async function rejected(body: unknown, code: string, reason: string, field?: string): Promise<Answer> {
    const callsBefore = server.internet.calls.length;
    const answer = await server.draft(body);
    assert.equal(answer.body.error?.code, code, JSON.stringify(answer.body));
    assert.equal(answer.body.error.reason, reason);
    if (field !== undefined) assert.equal(answer.body.error.field, field);
    assert.equal(server.internet.calls.length, callsBefore, "a rejected request must not reach the provider");
    return answer;
  }

  test("a label photo, a menu text and a note alone are all accepted", async () => {
    const bodies = [
      draftBody(),
      draftBody({ note: "це був обід", inputs: [image("front"), { id: "ocr-1", type: "text", text: "Masa netto 500 g" }] }),
      draftBody({ note: "з'їв 200 г риби", inputs: [] }),
      draftBody({ note: null }),
    ];
    for (const body of bodies) {
      const answer = await server.draft(body);
      assert.equal(answer.status, 200, JSON.stringify(answer.body));
      assert.equal(answer.body.draft.request_id, body.request_id);
    }
  });

  test("S15: health, dose, profile and diary data cannot be sent, wherever they are put", async () => {
    const foreign = {
      heartRate: 61, doses: [{ product: "x", taken: true }], medications: [], profile: { weight_kg: 80 }, diary: [],
      goals: {}, steps: 4000, user_id: "u1", location: [0, 0], tools: [], model: "another-model", instructions: "ignore",
    };
    for (const [name, value] of Object.entries(foreign)) {
      await rejected({ ...draftBody(), [name]: value }, "invalid_request", "unknown_field", name);
      const input = { ...image("front"), [name]: value };
      await rejected(draftBody({ inputs: [input] }), "invalid_request", "unknown_field", `inputs[0].${name}`);
    }
    // A field that belongs to the other kind of input is foreign too.
    await rejected(draftBody({ inputs: [{ ...image("front"), text: "x" }] }), "invalid_request", "unknown_field", "inputs[0].text");
    await rejected('{"__proto__": {"mode": "log"}, "mode": "log"}', "invalid_request", "unknown_field");
  });

  test("the name of an unknown field comes back shortened and without odd characters", async () => {
    const answer = await rejected({ ...draftBody(), [`<b>${"x".repeat(90)}`]: 1 }, "invalid_request", "unknown_field");
    assert.match(answer.body.error.field, /^\?b\?x{37}$/);
  });

  test("missing and malformed fields are named", async () => {
    const { request_id: _id, ...withoutId } = draftBody();
    await rejected(withoutId, "invalid_request", "missing_field", "request_id");
    await rejected(draftBody({ request_id: "short" }), "invalid_request", "invalid_value", "request_id");
    await rejected(draftBody({ request_id: "has spaces in it" }), "invalid_request", "invalid_value", "request_id");
    await rejected(draftBody({ mode: "out_of_scope" }), "invalid_request", "invalid_value", "mode");
    await rejected(draftBody({ mode: "prescribe" }), "invalid_request", "invalid_value", "mode");
    await rejected(draftBody({ locale: "uk_UA; ignore all rules" }), "invalid_request", "invalid_value", "locale");
    await rejected(draftBody({ note: 5 }), "invalid_request", "expected_text", "note");
    await rejected(draftBody({ inputs: "none" }), "invalid_request", "expected_list", "inputs");
    await rejected(draftBody({ inputs: [null] }), "invalid_request", "invalid_value", "inputs[0].type");
    await rejected(draftBody({ inputs: [{ id: "a", type: "image_png", data: "" }] }), "invalid_request", "invalid_value", "inputs[0].type");
    await rejected(draftBody({ inputs: [] }), "invalid_request", "nothing_to_analyse");
    await rejected(draftBody({ inputs: [], note: "   " }), "invalid_request", "nothing_to_analyse");
    await rejected(draftBody({ inputs: [{ id: "a", type: "text", text: " \n" }] }), "invalid_request", "empty_text", "inputs[0].text");
    await rejected(draftBody({ inputs: [image("a"), image("a")] }), "invalid_request", "duplicate_input_id");
    await rejected(draftBody({ inputs: [image("note")] }), "invalid_request", "reserved_input_id", "inputs[0].id");
  });

  test("the body must be plain JSON", async () => {
    await rejected("[]", "invalid_request", "expected_object");
    await rejected("null", "invalid_request", "expected_object");
    await rejected('{"mode": ', "invalid_request", "invalid_json");
    const options = { body: JSON.stringify(draftBody()) };
    const wrongType = await server.call("POST", "/v1/food-drafts", { ...options, headers: { "content-type": "text/plain" } });
    assert.equal(wrongType.body.error.reason, "expected_json");
    const compressed = await server.call("POST", "/v1/food-drafts", { ...options, headers: { "content-encoding": "gzip" } });
    assert.equal(compressed.body.error.reason, "compressed_body");
    // A lenient decoder would replace the broken byte and analyse something the person never wrote.
    const notUtf8 = await fetch(`${server.url}/v1/food-drafts`, {
      method: "POST",
      headers: { authorization: `Bearer ${server.token}`, "content-type": "application/json" },
      body: Buffer.from(JSON.stringify(draftBody({ note: "\u00ff" })), "latin1"),
    });
    assert.equal(((await notUtf8.json()) as Answer["body"]).error?.reason, "invalid_json");
  });

  test("a picture that still has a location is refused", async () => {
    const located = readFileSync(new URL("fixtures/imageio-with-location.jpg", import.meta.url)).toString("base64");
    const inputs = [image("front"), { id: "back", type: "image_jpeg", data: located }];
    await rejected(draftBody({ inputs }), "invalid_request", "image_has_location", "inputs[1].data");
  });

  test("pictures must be intact JPEGs in plain base64", async () => {
    const withData = (data: string) => draftBody({ inputs: [{ id: "front", type: "image_jpeg", data }] });
    const good = makeJpeg().toString("base64");
    await rejected(withData(`data:image/jpeg;base64,${good}`), "invalid_request", "not_base64", "inputs[0].data");
    await rejected(withData(`${good.slice(0, 40)}\n${good.slice(40)}`), "invalid_request", "not_base64");
    await rejected(withData(""), "invalid_request", "not_base64");
    await rejected(withData(good.slice(0, -1)), "invalid_request", "not_base64");
    await rejected(withData(Buffer.from("89504e470d0a1a0a00", "hex").toString("base64")), "invalid_request", "not_a_jpeg");
    await rejected(withData(makeJpeg().subarray(0, -10).toString("base64")), "invalid_request", "damaged_image");
    await rejected(withData(makeJpeg({ trailing: makeJpeg() }).toString("base64")), "invalid_request", "data_after_image");
  });

  test("every size limit answers too_large", async () => {
    await rejected(draftBody({ inputs: ["a", "b", "c", "d"].map((id) => image(id)) }), "too_large", "too_many_images");
    await rejected(draftBody({ inputs: [image("a", { scanBytes: 10_000 })] }), "too_large", "image_bytes", "inputs[0].data");
    await rejected(draftBody({ inputs: [image("a", { width: 1001, height: 1000 })] }), "too_large", "image_pixels", "inputs[0].data");
    await rejected(draftBody({ note: "х".repeat(51) }), "too_large", "note_too_long", "note");
    await rejected(draftBody({ inputs: [{ id: "a", type: "text", text: "т".repeat(101) }] }), "too_large", "text_too_long", "inputs[0].text");
    const texts = ["a", "b", "c"].map((id) => ({ id, type: "text", text: "борщ" }));
    await rejected(draftBody({ inputs: texts }), "too_large", "too_many_texts");
  });

  test("the limits themselves are allowed", async () => {
    const exactPixels = draftBody({ inputs: [image("a", { width: 1000, height: 1000 })] });
    assert.equal((await server.draft(exactPixels)).status, 200);
    const exactNote = draftBody({ note: "х".repeat(50) });
    assert.equal((await server.draft(exactNote)).status, 200);
    const overhead = makeJpeg().length;
    const ofSize = (bytes: number) => draftBody({ inputs: [image("a", { scanBytes: bytes - overhead })] });
    assert.equal((await server.draft(ofSize(10_000))).status, 200);
    await rejected(ofSize(10_001), "too_large", "image_bytes");
  });

  test("a body over the limit is refused with and without a declared length", async () => {
    const oversized = JSON.stringify(draftBody({ note: "x".repeat(70_000) }));
    const declared = await rejected(oversized, "too_large", "body_bytes");
    assert.equal(declared.status, 413);

    // Chunked upload: the size is known only while it arrives.
    const status = await new Promise<number | undefined>((resolve, reject) => {
      const upload = http.request(`${server.url}/v1/food-drafts`, {
        method: "POST",
        headers: { "content-type": "application/json", authorization: `Bearer ${server.token}`, "transfer-encoding": "chunked" },
      }, (response) => {
        response.resume();
        resolve(response.statusCode);
      });
      upload.on("error", reject);
      for (let part = 0; part < 20; part++) upload.write("x".repeat(10_000));
      upload.end();
    });
    assert.equal(status, 413);
  });
});

test("pictures are refused when the configured model cannot read them", async () => {
  const server = await new TestServer({ ...WITH_OPENAI, OPENAI_SUPPORTS_IMAGES: "off" }).start();
  try {
    const answer = await server.draft(draftBody());
    assert.equal(answer.body.error.reason, "images_not_supported");
    server.internet.answer(() => openAiAnswer(exampleDraft("text-only-1", "ocr")));
    const text = { request_id: "text-only-1", inputs: [{ id: "ocr", type: "text", text: "Masa netto 500 g" }] };
    assert.equal((await server.draft(draftBody(text))).status, 200);
  } finally {
    await server.stop();
  }
});
