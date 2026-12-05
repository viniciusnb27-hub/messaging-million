import { readFile, readdir } from "node:fs/promises";
import path from "node:path";

const root = process.cwd();
const failures = [];
const warnings = [];
const readJson = async (relative) => JSON.parse(await readFile(path.join(root, relative), "utf8"));

const factory = await readJson("config/product-factory/catalog.json");
if (
  factory.schemaVersion !== 1 ||
  !Array.isArray(factory.verticals) ||
  factory.verticals.length < 2
) {
  failures.push("Catálogo da fábrica de produtos inválido.");
}
const moduleCatalog = await import(
  path.join(root, "packages/tenant-config/src/modules.ts").replaceAll("\\", "/")
).catch(() => null);
if (!moduleCatalog)
  warnings.push("Validação semântica TypeScript dos módulos ficará para pnpm typecheck.");

const tenantFiles = (await readdir(path.join(root, "tenants"))).filter(
  (name) => name.endsWith(".json") && !name.startsWith("_"),
);
for (const file of tenantFiles) {
  const tenant = await readJson(`tenants/${file}`);
  const rulesPath = `config/tenants/${tenant.slug}/business-rules.json`;
  let rules;
  try {
    rules = await readJson(rulesPath);
  } catch {
    failures.push(`${tenant.slug}: regras ausentes em ${rulesPath}.`);
    continue;
  }
  if (rules.tenantSlug !== tenant.slug || rules.schemaVersion !== 2)
    failures.push(`${tenant.slug}: regras não correspondem ao tenant.`);
  if (!factory.verticals.some((vertical) => vertical.code === tenant.product?.verticalTemplateCode))
    failures.push(`${tenant.slug}: vertical não registrada na fábrica.`);
  if (!Array.isArray(tenant.modules) || tenant.modules.length === 0)
    failures.push(`${tenant.slug}: sem módulos.`);
  if (tenant.businessConfig?.productionSalesBlocked !== true && rules.productionBlocked === true)
    warnings.push(`${tenant.slug}: bloqueios divergentes entre tenant e regras.`);
}

const workflow = await readJson("config/workflows/catalog.json");
for (const item of workflow.templates ?? []) {
  const states = new Set(item.states ?? []);
  if (!states.has(item.initialState))
    failures.push(`Workflow ${item.code}: estado inicial inexistente.`);
  for (const transition of item.transitions ?? []) {
    if (!states.has(transition.from) || !states.has(transition.to))
      failures.push(`Workflow ${item.code}: transição ${transition.code} inválida.`);
  }
}

const forms = await readJson("config/forms/catalog.json");
if (!Array.isArray(forms.forms) || forms.forms.length < 5)
  failures.push("Catálogo de formulários incompleto.");

const result = {
  ok: failures.length === 0,
  failures,
  warnings,
  tenants: tenantFiles.length,
  workflows: workflow.templates?.length ?? 0,
  forms: forms.forms?.length ?? 0,
  generatedAt: new Date().toISOString(),
};
await import("node:fs/promises").then(({ writeFile }) =>
  writeFile(
    path.join(root, "validation/product-factory.json"),
    JSON.stringify(result, null, 2) + "\n",
  ),
);
console.log(JSON.stringify(result, null, 2));
if (!result.ok) process.exit(1);
