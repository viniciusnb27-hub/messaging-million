#!/usr/bin/env node
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const migration = path.join(
  ROOT,
  "supabase/migrations/20260818191300_eva_eden_agent_context_snapshot.sql",
);
const test = path.join(ROOT, "supabase/tests/database/eva_eden_agent_financial_context.test.sql");
const identity = path.join(ROOT, "docs/eden/EDEN-EVA-PRODUCT-IDENTITY-20260818.md");

for (const file of [migration, test, identity]) {
  if (!existsSync(file)) {
    console.error(`NO_GO_EVA_AGENT_CONTEXT_FILE_MISSING:${path.relative(ROOT, file)}`);
    process.exit(2);
  }
}

const sql = readFileSync(migration, "utf8");
const pgTap = readFileSync(test, "utf8");

for (const required of [
  "eva_eden_agent_context_snapshot",
  "Authenticated EVA actor required",
  "NOT_AUTHORIZED",
  "actuals','null'::jsonb",
  "forecast','null'::jsonb",
  "IA proprietária da Yatta Tecnologia",
  "does not claim ownership of third-party foundation models",
  "Sensitive effects require Context, Capability, Policy and Command Bus authority.",
  "externalEffects',false",
]) {
  if (!sql.includes(required)) {
    console.error(`NO_GO_EVA_AGENT_CONTEXT_CONTRACT:${required}`);
    process.exit(3);
  }
}

if (!pgTap.includes("financial context has an explicit unauthorized redaction state")) {
  console.error("NO_GO_EVA_AGENT_CONTEXT_REDACTION_TEST_MISSING");
  process.exit(4);
}

console.log("EVA_AGENT_CONTEXT_CONTRACT_PASS");
console.log("FINANCIAL_CONTEXT:CAPABILITY_GATED_OR_REDACTED");
console.log("PRODUCT_IDENTITY:CANONICAL");
console.log("EXTERNAL_EFFECTS:false");
