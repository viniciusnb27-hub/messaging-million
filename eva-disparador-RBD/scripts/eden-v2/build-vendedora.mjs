#!/usr/bin/env node
import { writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { GENERATED_PATH, readFichas, renderGeneratedModule, validateFichas } from "./fichas.mjs";

const root = resolve(fileURLToPath(new URL("../..", import.meta.url)));
const fichas = readFichas(root);
const errors = validateFichas(fichas);
if (errors.length) {
  console.error(errors.join("\n"));
  process.exit(1);
}
writeFileSync(join(root, GENERATED_PATH), renderGeneratedModule(fichas));
console.log(`eden-v2: ${fichas.length} fichas lidas, ${GENERATED_PATH} atualizado`);
