import { createHash } from "node:crypto";
import type { Limits } from "../config.ts";
import { ApiError } from "../errors.ts";
import { joinPath, matching, objectWithOnly, requiredText } from "../input.ts";
import { NOTE_ID } from "./foodDraft.ts";
import { JpegError, inspectJpeg } from "./jpeg.ts";

export const REQUEST_MODES = ["menu", "log", "label", "correction"] as const;
export type RequestMode = (typeof REQUEST_MODES)[number];

export interface ImageInput {
  id: string;
  type: "image_jpeg";
  base64: string;
  width: number;
  height: number;
}

export interface TextInput {
  id: string;
  type: "text";
  text: string;
}

export interface DraftRequest {
  requestId: string;
  mode: RequestMode;
  locale: string;
  note: string | null;
  inputs: (ImageInput | TextInput)[];
  /** Same content, same fingerprint, whatever the order of fields or whitespace in the JSON. */
  fingerprint: string;
}

const FIELDS = ["request_id", "mode", "locale", "note", "inputs"];
const INPUT_FIELDS = { image_jpeg: ["id", "type", "data"], text: ["id", "type", "text"] };

export function parseDraftRequest(body: unknown, limits: Limits, supportsImages: boolean): DraftRequest {
  const fields = objectWithOnly(body, FIELDS);
  const requestId = matching(requiredText(fields, "request_id"), /^[\w-]{8,64}$/, "request_id");
  const mode = REQUEST_MODES.find((known) => known === requiredText(fields, "mode"));
  if (!mode) throw new ApiError("invalid_request", "invalid_value", { field: "mode" });
  const locale = matching(requiredText(fields, "locale"), /^[a-z]{2,3}(-[A-Za-z0-9]{2,8}){0,3}$/, "locale");

  const note = fields.note == null ? null : requiredText(fields, "note").trim() || null;
  if (note && note.length > limits.noteChars) throw new ApiError("too_large", "note_too_long", { field: "note" });

  if (!Array.isArray(fields.inputs)) throw new ApiError("invalid_request", "expected_list", { field: "inputs" });
  // Counted before anything is decoded, so an oversized request costs next to nothing.
  const images = fields.inputs.filter((input) => (input as { type?: unknown } | null)?.type === "image_jpeg").length;
  if (images > limits.images) throw new ApiError("too_large", "too_many_images", { field: "inputs" });
  if (fields.inputs.length - images > limits.texts) {
    throw new ApiError("too_large", "too_many_texts", { field: "inputs" });
  }
  if (images > 0 && !supportsImages) throw new ApiError("invalid_request", "images_not_supported", { field: "inputs" });

  const inputs = fields.inputs.map((input: unknown, index) => parseInput(input, `inputs[${index}]`, limits));
  if (new Set(inputs.map((input) => input.id)).size !== inputs.length) {
    throw new ApiError("invalid_request", "duplicate_input_id", { field: "inputs" });
  }
  if (inputs.length === 0 && note === null) throw new ApiError("invalid_request", "nothing_to_analyse");

  const content = inputs.map((input) => [input.id, input.type, input.type === "text" ? input.text : input.base64]);
  const fingerprint = createHash("sha256")
    .update(JSON.stringify([mode, locale, note, content]))
    .digest("base64url");
  return { requestId, mode, locale, note, inputs, fingerprint };
}

function parseInput(value: unknown, path: string, limits: Limits): ImageInput | TextInput {
  const type = (value as { type?: unknown } | null)?.type;
  if (type !== "image_jpeg" && type !== "text") {
    throw new ApiError("invalid_request", "invalid_value", { field: joinPath(path, "type") });
  }
  const fields = objectWithOnly(value, INPUT_FIELDS[type], path);
  const id = matching(requiredText(fields, "id", path), /^[\w-]{1,64}$/, joinPath(path, "id"));
  if (id === NOTE_ID) throw new ApiError("invalid_request", "reserved_input_id", { field: joinPath(path, "id") });

  if (type === "text") {
    const field = joinPath(path, "text");
    const text = requiredText(fields, "text", path).trim();
    if (text === "") throw new ApiError("invalid_request", "empty_text", { field });
    if (text.length > limits.textChars) throw new ApiError("too_large", "text_too_long", { field });
    return { id, type, text };
  }
  return { id, type, ...parseImage(requiredText(fields, "data", path), joinPath(path, "data"), limits) };
}

function parseImage(base64: string, field: string, limits: Limits): Pick<ImageInput, "base64" | "width" | "height"> {
  // Buffer.from skips characters it does not know, which would hide a data URL prefix or line breaks.
  if (base64.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(base64)) {
    throw new ApiError("invalid_request", "not_base64", { field });
  }
  const bytes = Buffer.from(base64, "base64");
  if (bytes.length > limits.imageBytes) throw new ApiError("too_large", "image_bytes", { field });
  try {
    const { width, height, hasLocation } = inspectJpeg(bytes);
    if (hasLocation) throw new ApiError("invalid_request", "image_has_location", { field });
    if (width * height > limits.imagePixels) throw new ApiError("too_large", "image_pixels", { field });
    return { base64, width, height };
  } catch (error) {
    if (error instanceof JpegError) throw new ApiError("invalid_request", error.reason, { field });
    throw error;
  }
}
