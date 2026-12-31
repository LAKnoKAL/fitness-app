import { randomBytes, randomInt } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

/** Writes .env from .env.example with fresh secrets. An existing file is left alone. */
const target = process.argv[2] ?? fileURLToPath(new URL("../.env", import.meta.url));

/** 20 symbols without 0/O and 1/I/L look-alikes, because this one may be typed on a phone. */
function pairingCode(): string {
  const alphabet = "23456789ABCDEFGHJKMNPQRSTVWXYZ";
  const group = () => Array.from({ length: 5 }, () => alphabet[randomInt(alphabet.length)]).join("");
  return [group(), group(), group(), group()].join("-");
}

const example = readFileSync(new URL("../.env.example", import.meta.url), "utf8");
const content = example
  .replace("replace-me-pairing-code", pairingCode())
  .replace("replace-me-session-secret", randomBytes(32).toString("base64url"));

try {
  writeFileSync(target, content, { flag: "wx", mode: 0o600 });
  console.log(`Created ${target} with a random pairing code and session secret.`);
  console.log("Food analysis is set to sample data. Next: npm start");
} catch (error) {
  if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error;
  console.error(`${target} already exists. Nothing was changed.`);
  process.exitCode = 1;
}
