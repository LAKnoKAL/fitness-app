import { ApiError } from "./errors.ts";

export type JsonRecord = Record<string, unknown>;

export function isRecord(value: unknown): value is JsonRecord {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/**
 * Accepts an object only if every field is expected. This is the rule that keeps health, dose, profile and
 * diary data out: the app cannot send them by accident, because the request fails.
 */
export function objectWithOnly(value: unknown, allowed: readonly string[], path = ""): JsonRecord {
  if (!isRecord(value)) throw new ApiError("invalid_request", "expected_object", { field: path || "body" });
  for (const name of Object.keys(value)) {
    if (!allowed.includes(name)) {
      throw new ApiError("invalid_request", "unknown_field", { field: joinPath(path, printable(name)) });
    }
  }
  return value;
}

export function requiredText(object: JsonRecord, name: string, path = ""): string {
  const value = object[name];
  if (typeof value !== "string") {
    throw new ApiError("invalid_request", value === undefined ? "missing_field" : "expected_text", {
      field: joinPath(path, name),
    });
  }
  return value;
}

export function matching(value: string, pattern: RegExp, field: string): string {
  if (!pattern.test(value)) throw new ApiError("invalid_request", "invalid_value", { field });
  return value;
}

/** Same rule for query strings: a parameter nobody reads must not end up in a proxy log unnoticed. */
export function onlyParameters(url: URL, allowed: readonly string[]): void {
  for (const name of url.searchParams.keys()) {
    if (!allowed.includes(name)) {
      throw new ApiError("invalid_request", "unknown_parameter", { field: printable(name) });
    }
  }
}

export function joinPath(path: string, name: string): string {
  return path ? `${path}.${name}` : name;
}

function printable(name: string): string {
  return name.replace(/[^\w.-]/g, "?").slice(0, 40);
}
