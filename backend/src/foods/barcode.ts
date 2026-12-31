/** A GTIN with a correct check digit: EAN-8, UPC-A, EAN-13 or GTIN-14. */
export function isValidBarcode(code: string): boolean {
  if (!/^(\d{8}|\d{12}|\d{13}|\d{14})$/.test(code)) return false;
  const digits = [...code].map(Number);
  const check = digits.pop() as number;
  // Weights 3, 1, 3, ... run from the digit next to the check digit, so every length works the same way.
  const sum = digits.reverse().reduce((total, digit, index) => total + digit * (index % 2 === 0 ? 3 : 1), 0);
  return (10 - (sum % 10)) % 10 === check;
}

/**
 * Codes a shop prints itself, for example on weighed cheese. The same number means something else in the next shop,
 * so a database match would be a coincidence. GS1 reserves the prefixes 02, 04 and 20 to 29 for this.
 */
export function isStoreInternal(code: string): boolean {
  if (code.length === 8) return code.startsWith("0") || code.startsWith("2");
  return /^(02|04|2)/.test(code.padStart(13, "0").slice(-13));
}
