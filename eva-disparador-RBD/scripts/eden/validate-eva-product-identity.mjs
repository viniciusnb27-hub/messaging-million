#!/usr/bin/env node
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const DOC = "docs/eden/EDEN-EVA-PRODUCT-IDENTITY-20260818.md";
const CODE = "src/lib/eva/product-identity.ts";

const fail = (message, code = 1) => {
  console.error(message);
  process.exit(code);
};
const text = (relative) => {
  const file = path.join(ROOT, relative);
  if (!existsSync(file)) fail(`NO_GO_EVA_PRODUCT_IDENTITY_FILE_MISSING:${relative}`, 2);
  return readFileSync(file, "utf8");
};

const doc = text(DOC);
const code = text(CODE);

for (const required of [
  "EVA é a IA proprietária da Yatta Tecnologia",
  "Business Operating System + AI Operating Layer",
  "não afirma propriedade sobre modelos fundacionais",
  "Controlar” nunca significa bypassar autorização",
  "C-LEVEL DEFINE E APROVA",
  "FINANCE V11 É A VERDADE FINANCEIRA",
  "simulação é autorização",
]) {
  if (!doc.includes(required)) fail(`NO_GO_EVA_PRODUCT_IDENTITY_DOC_CONTRACT:${required}`, 3);
}

for (const required of [
  'name: "EVA"',
  'company: "Yatta Tecnologia"',
  'clientPositioning: "IA proprietária da Yatta Tecnologia"',
  'internalCategory: "Business Operating System + AI Operating Layer"',
  'cLevel: "DEFINE_AND_APPROVE"',
  'policy: "AUTHORIZE_OR_DENY"',
  'finance: "FINANCE_V11_SINGLE_ACTUALS_AUTHORITY"',
  "foundation models ou serviços de terceiros",
]) {
  if (!code.includes(required)) fail(`NO_GO_EVA_PRODUCT_IDENTITY_CODE_CONTRACT:${required}`, 4);
}

const prohibited = [
  /Yatta (?:possui|é dona d[oa]) (?:GPT|OpenAI|Claude|Gemini|foundation model)/i,
  /EVA pode ignorar (?:policy|aprovação|C-Level)/i,
  /forecast\s+(?:é|=)\s+realizado/i,
  /saldo bancário\s+(?:é|=)\s+lucro/i,
];
for (const [name, content] of Object.entries({ doc, code })) {
  for (const pattern of prohibited) {
    if (pattern.test(content))
      fail(`NO_GO_EVA_PRODUCT_IDENTITY_PROHIBITED_CLAIM:${name}:${pattern}`, 5);
  }
}

if (!doc.includes("- simulação é autorização;")) {
  fail("NO_GO_EVA_PRODUCT_IDENTITY_SIMULATION_AUTHORIZATION_DENIAL_MISSING", 5);
}

console.log("EVA_PRODUCT_IDENTITY_CONTRACT_PASS");
console.log("CLIENT_POSITIONING:EVA_IA_PROPRIETARIA_YATTA");
console.log("CONTROL_BOUNDARY:POLICY_AND_CLEVEL_PRESERVED");
console.log("SIMULATION_AUTHORITY:DENIED");
