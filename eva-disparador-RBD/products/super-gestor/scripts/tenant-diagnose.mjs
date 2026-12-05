import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const root = process.cwd();
const arg = process.argv.find((value) => value.startsWith("--tenant="));
const slug = arg?.split("=")[1] ?? process.env.YATTA_DEFAULT_TENANT_SLUG ?? "luto-cruzeiro";
const tenantPath = path.join(
  root,
  "tenants",
  `${slug === "celomar" ? "celomar-patrimonio" : slug}.json`,
);
const tenant = JSON.parse(await readFile(tenantPath, "utf8"));
const rules = JSON.parse(
  await readFile(path.join(root, "config/tenants", tenant.slug, "business-rules.json"), "utf8"),
);
const design = JSON.parse(await readFile(path.join(root, "design-system/eva-source.json"), "utf8"));
const blockers = [];
if (tenant.businessConfig?.productionSalesBlocked) blockers.push("Vendas de produção bloqueadas.");
for (const [name, integration] of Object.entries(tenant.integrations ?? {}))
  if (integration.enabled && integration.mode !== "PRODUCTION")
    blockers.push(`${name}: ${integration.mode}.`);
if (rules.productionBlocked) blockers.push("Regras comerciais ainda bloqueiam produção.");
if (!design.exact_snapshot) blockers.push("Design exato da EVA ainda não sincronizado.");
const report = {
  tenant: tenant.slug,
  commercialProduct: tenant.product?.commercialProductName,
  releaseChannel: tenant.product?.releaseChannel,
  modules: tenant.modules,
  integrations: tenant.integrations,
  businessApprovals: tenant.businessConfig,
  design,
  blockers,
  pilotReadyStatic: true,
  productionReadyStatic: blockers.length === 0,
  generatedAt: new Date().toISOString(),
};
const output = path.join(root, "validation", `diagnostic-${tenant.slug}.json`);
await writeFile(output, JSON.stringify(report, null, 2) + "\n");
console.log(JSON.stringify(report, null, 2));
