import { ConfigError, loadConfig, readSettings } from "./config.ts";
import { runCheck } from "./operatorCheck.ts";

try {
  const config = loadConfig(readSettings(new URL("../.env", import.meta.url), process.env));
  const passed = await runCheck(config, { live: process.argv.includes("--live"), print: console.log });
  process.exitCode = passed ? 0 : 1;
} catch (error) {
  if (!(error instanceof ConfigError)) throw error;
  console.error("Fix these settings first:");
  for (const problem of error.problems) console.error(`- ${problem}`);
  process.exitCode = 1;
}
