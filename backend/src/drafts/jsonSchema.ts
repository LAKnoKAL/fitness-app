import { isRecord } from "../input.ts";

/** The part of JSON Schema that FoodDraft.schema.json uses. */
export interface JsonSchema {
  type?: string | string[];
  enum?: (string | number | boolean | null)[];
  properties?: Record<string, JsonSchema>;
  required?: string[];
  additionalProperties?: boolean;
  items?: JsonSchema;
  description?: string;
}

const CHECKED_KEYWORDS = ["type", "enum", "properties", "required", "additionalProperties", "items", "description"];

/** Returns where the value breaks the schema, or null. The text names places, never the offending value. */
export function firstSchemaProblem(schema: JsonSchema, value: unknown, path = "$"): string | null {
  const types = schema.type === undefined ? null : [schema.type].flat();
  if (types && !types.some((type) => hasType(value, type))) return `${path}: wrong type`;
  if (schema.enum && !schema.enum.some((option) => option === value)) return `${path}: not an allowed value`;
  if (isRecord(value)) {
    const properties = schema.properties ?? {};
    const missing = schema.required?.find((name) => !Object.hasOwn(value, name));
    if (missing !== undefined) return `${path}.${missing}: missing`;
    for (const [name, child] of Object.entries(value)) {
      if (Object.hasOwn(properties, name)) {
        const problem = firstSchemaProblem(properties[name] as JsonSchema, child, `${path}.${name}`);
        if (problem) return problem;
      } else if (schema.additionalProperties === false) {
        return `${path}: unexpected field`;
      }
    }
  }
  if (Array.isArray(value) && schema.items) {
    for (const [index, child] of value.entries()) {
      const problem = firstSchemaProblem(schema.items, child, `${path}[${index}]`);
      if (problem) return problem;
    }
  }
  return null;
}

function hasType(value: unknown, type: string): boolean {
  switch (type) {
    case "object":
      return isRecord(value);
    case "array":
      return Array.isArray(value);
    case "null":
      return value === null;
    case "integer":
      return Number.isInteger(value);
    case "number":
      return Number.isFinite(value);
    default:
      return typeof value === type;
  }
}

/**
 * Checks a schema against OpenAI's documented rules for strict structured outputs, as read on 2026-12-27:
 * object at the root, every property required, no additional properties, at most 10 levels, 5,000 properties,
 * 1,000 enum values and 120,000 characters of names and enum text.
 *
 * It also rejects keywords the validator above does not implement, so a schema can never be half checked.
 */
export function strictSchemaProblems(schema: JsonSchema): string[] {
  const problems: string[] = [];
  const count = { properties: 0, enumValues: 0, characters: 0 };
  if (schema.type !== "object") problems.push("$: the root must be an object");

  const visit = (node: JsonSchema, path: string, depth: number): void => {
    for (const keyword of Object.keys(node)) {
      if (!CHECKED_KEYWORDS.includes(keyword)) problems.push(`${path}: keyword ${keyword} is not handled`);
    }
    if (depth > 10) problems.push(`${path}: more than 10 levels`);
    if (node.type === undefined) problems.push(`${path}: no type`);
    for (const option of node.enum ?? []) {
      count.enumValues++;
      count.characters += String(option).length;
    }
    if ([node.type].flat().includes("object")) {
      const names = Object.keys(node.properties ?? {});
      count.properties += names.length;
      count.characters += names.join("").length;
      if (node.additionalProperties !== false) problems.push(`${path}: additionalProperties must be false`);
      const required = [...(node.required ?? [])].sort().join();
      if (required !== [...names].sort().join()) problems.push(`${path}: every property must be required`);
    }
    for (const [name, child] of Object.entries(node.properties ?? {})) visit(child, `${path}.${name}`, depth + 1);
    if (node.items) visit(node.items, `${path}[]`, depth + 1);
  };
  visit(schema, "$", 1);

  if (count.properties > 5000) problems.push("more than 5,000 properties");
  if (count.enumValues > 1000) problems.push("more than 1,000 enum values");
  if (count.characters > 120_000) problems.push("more than 120,000 characters of names and enum values");
  return problems;
}
