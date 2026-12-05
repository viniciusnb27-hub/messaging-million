// Éden v2: reads the one-page sheets in eden/ and builds the text the WhatsApp
// seller receives. Only `status: vigente` + `publico: vendedora-ia` sheets go out.
import { createHash } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

export const FICHA_FIELDS = [
  "id",
  "produto",
  "tipo",
  "status",
  "publico",
  "aprovado_por",
  "vigente_desde",
  "substitui",
];
export const APPROVERS = ["Ederson", "Daniel", "Michael"];
export const GENERATED_PATH = "supabase/functions/_shared/eden-vendedora.generated.ts";

export function parseFicha(file, raw) {
  const match = /^---\r?\n([\s\S]*?)\r?\n---\r?\n([\s\S]*)$/.exec(raw);
  if (!match) throw new Error(`${file}: cabeçalho --- ausente`);
  const meta = {};
  for (const line of match[1].split(/\r?\n/)) {
    const kv = /^([a-z_]+):\s*(.*)$/.exec(line.trim());
    if (kv) meta[kv[1]] = kv[2].trim();
  }
  for (const field of FICHA_FIELDS) {
    if (!meta[field]) throw new Error(`${file}: campo "${field}" ausente`);
  }
  return { file, meta, body: match[2].replace(/\r\n/g, "\n").trim() };
}

export function readFichas(rootDir) {
  const dir = join(rootDir, "eden");
  return readdirSync(dir)
    .filter((name) => /^\d{2}-.+\.md$/.test(name))
    .sort()
    .map((name) => parseFicha(name, readFileSync(join(dir, name), "utf8")));
}

export function validateFichas(fichas) {
  const errors = [];
  const ids = new Set();
  for (const { file, meta } of fichas) {
    if (ids.has(meta.id)) errors.push(`${file}: id repetido ${meta.id}`);
    ids.add(meta.id);
    if (!["rascunho", "vigente", "substituida"].includes(meta.status))
      errors.push(`${file}: status inválido ${meta.status}`);
    if (!["vendedora-ia", "humano", "interno"].includes(meta.publico))
      errors.push(`${file}: publico inválido ${meta.publico}`);
    if (meta.status === "vigente") {
      if (!APPROVERS.includes(meta.aprovado_por))
        errors.push(`${file}: ficha vigente sem aprovador C-Level`);
      if (!/^\d{4}-\d{2}-\d{2}$/.test(meta.vigente_desde))
        errors.push(`${file}: vigente_desde inválido`);
    }
  }
  return errors;
}

export function sellerFichas(fichas) {
  return fichas.filter((f) => f.meta.status === "vigente" && f.meta.publico === "vendedora-ia");
}

export function buildSellerText(fichas) {
  return sellerFichas(fichas)
    .map((f) => f.body)
    .join("\n\n");
}

export function renderGeneratedModule(fichas) {
  const text = buildSellerText(fichas);
  const version = createHash("sha256").update(text).digest("hex").slice(0, 12);
  const ids = sellerFichas(fichas).map((f) => f.meta.id);
  return [
    "// GERADO por scripts/eden-v2/build-vendedora.mjs a partir de eden/*.md. Não edite à mão.",
    `export const EDEN_VENDEDORA_VERSION = ${JSON.stringify(version)};`,
    `export const EDEN_VENDEDORA_FICHAS = ${JSON.stringify(ids)} as const;`,
    `export const EDEN_VENDEDORA_TEXT = ${JSON.stringify(text)};`,
    "",
  ].join("\n");
}
