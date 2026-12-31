/** Raw values of `NutrientID` in the app. "sodium" is `NutrientID.sodiumOnLabel`, which the app folds into salt. */
export const NUTRIENT_NAMES = [
  "energy", "protein", "fat", "saturated_fat", "carbohydrate", "sugars", "fiber", "salt", "sodium", "polyols",
  "erythritol", "alcohol", "vitamin_a", "vitamin_c", "vitamin_d", "vitamin_e", "vitamin_k", "vitamin_b1",
  "vitamin_b2", "vitamin_b3", "vitamin_b5", "vitamin_b6", "vitamin_b7", "vitamin_b12", "folate_dfe", "folic_acid",
  "calcium", "iron", "magnesium", "zinc", "potassium", "phosphorus", "iodine", "selenium", "copper", "manganese",
  "chromium", "molybdenum", "chloride", "fish_oil", "omega_3", "epa", "dha",
] as const;

export type NutrientName = (typeof NUTRIENT_NAMES)[number];

/** Raw values of `NutrientUnit` in the app. */
export type NutrientUnit = "kcal" | "kJ" | "g" | "mg" | "ug" | "IU";

/** One spelling per unit. Both micro signs (U+00B5 and U+03BC) are in use. Unknown units give null. */
export function parseNutrientUnit(text: unknown): NutrientUnit | null {
  if (typeof text !== "string") return null;
  switch (text.trim().toLowerCase()) {
    case "kcal":
      return "kcal";
    case "kj":
      return "kJ";
    case "g":
      return "g";
    case "mg":
      return "mg";
    case "ug":
    case "mcg":
    case "\u00b5g":
    case "\u03bcg":
      return "ug";
    case "iu":
      return "IU";
    default:
      return null;
  }
}

/** A database value in the unit the database uses. The server never converts: the app does that exactly. */
export interface NutrientValue {
  nutrient: NutrientName;
  value: number;
  unit: NutrientUnit;
  qualifier: "equals" | "less_than" | "approximate";
  /** Name of the field in the source record, so every number can be traced. */
  source_field: string;
}

/** Same meaning as an entry of `facts` in FoodDraft: values, and the amount of food they belong to. */
export interface NutrientFacts {
  basis_value: number;
  basis_unit: "g" | "ml" | "serving" | "unknown";
  serving_g: number | null;
  values: NutrientValue[];
}
