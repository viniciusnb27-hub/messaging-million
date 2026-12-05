#!/usr/bin/env node
import { readFile } from "node:fs/promises";
import { evaluateFinanceProductionReadiness } from "./lib/finance-production-readiness.mjs";

const path = process.argv[2];
const raw = path
  ? await readFile(path, "utf8")
  : await new Promise((resolve) => {
      let value = "";
      process.stdin.setEncoding("utf8");
      process.stdin.on("data", (chunk) => (value += chunk));
      process.stdin.on("end", () => resolve(value));
    });

let input;
try {
  input = JSON.parse(raw);
} catch {
  console.error("finance_readiness_invalid_fact_pack");
  process.exitCode = 2;
}

if (input !== undefined) {
  // CLI JSON is never a verified adapter. It is deliberately assessment-only,
  // even when a caller forges signatureVerified inside the input document.
  const result = evaluateFinanceProductionReadiness(input);
  process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
  process.exitCode = result.status === "READY" ? 0 : 1;
}
