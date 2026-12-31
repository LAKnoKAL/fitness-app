import { createBackend } from "./app.ts";
import { type Config, ConfigError, loadConfig, readSettings } from "./config.ts";
import { Log } from "./log.ts";

const SHUTDOWN_MS = 10_000;

// Node would print the message of a crash, and a message can quote what somebody ate.
process.on("uncaughtException", (error) => {
  new Log((line) => process.stderr.write(`${line}\n`), Date.now).crash("process", error);
  process.exit(1);
});

try {
  start(loadConfig(readSettings(new URL("../.env", import.meta.url), process.env)));
} catch (error) {
  if (!(error instanceof ConfigError)) throw error;
  console.error("The server did not start. Fix these settings first:");
  for (const problem of error.problems) console.error(`- ${problem}`);
  process.exitCode = 1;
}

function start(config: Config): void {
  const server = createBackend(config);
  server.once("error", (error: NodeJS.ErrnoException) => {
    console.error(`Could not listen on ${config.host} port ${config.port} (${error.code ?? "unknown error"}).`);
    process.exitCode = 1;
  });
  server.listen(config.port, config.host, () => {
    const address = server.address();
    const port = typeof address === "object" && address ? address.port : config.port;
    console.log(`Tracker backend is listening on http://${config.host}:${port}`);
    for (const line of describe(config)) console.log(line);
  });

  const stop = () => {
    server.close();
    server.closeIdleConnections();
    setTimeout(() => server.closeAllConnections(), SHUTDOWN_MS).unref();
  };
  process.once("SIGINT", stop);
  process.once("SIGTERM", stop);
}

function describe(config: Config): string[] {
  const analysis = !config.ai
    ? "off"
    : config.ai.provider === "mock"
      ? "sample data, no picture is analysed"
      : `OpenAI, ${config.ai.model}`;
  return [
    `Food analysis: ${analysis}`,
    `Food search (USDA): ${config.fdcApiKey ? "on" : "off, FDC_API_KEY is not set"}`,
    `Barcode lookup (Open Food Facts): ${config.openFoodFacts ? "on" : "off"}`,
    ...config.notices.map((notice) => `Note: ${notice}`),
  ];
}
