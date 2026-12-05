import { mkdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const positional = process.argv.slice(2).filter((value) => !value.startsWith("--"));
const option = (name, fallback) => {
  const value = process.argv.slice(2).find((item) => item.startsWith(`--${name}=`));
  return value ? value.slice(name.length + 3) : fallback;
};

const [slug, tradeName, adminEmail] = positional;
const product = option("product", "plans");
const adminName = option("admin-name", "Administrador");
const domain = option("domain", "");

if (!slug || !tradeName || !adminEmail) {
  console.error(
    "Uso: node scripts/new-tenant.mjs <slug> <nome-fantasia> <admin-email> " +
      "[--product=plans|assets] [--admin-name=Nome] [--domain=app.exemplo.com]",
  );
  process.exit(1);
}
if (!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug)) throw new Error("Slug inválido.");
if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(adminEmail)) throw new Error("E-mail inválido.");
if (!["plans", "assets"].includes(product)) throw new Error("Produto deve ser plans ou assets.");

const template = JSON.parse(await readFile("tenants/_template.json", "utf8"));
const sourceTenantPath =
  product === "assets" ? "tenants/celomar-patrimonio.json" : "tenants/luto-cruzeiro.json";
const sourceRulesPath =
  product === "assets"
    ? "config/tenants/celomar-patrimonio/business-rules.json"
    : "config/tenants/luto-cruzeiro/business-rules.json";
const sourceTenant = JSON.parse(await readFile(sourceTenantPath, "utf8"));
const sourceRules = JSON.parse(await readFile(sourceRulesPath, "utf8"));

const tenant = {
  ...template,
  slug,
  product: {
    ...sourceTenant.product,
    releaseChannel: "pilot",
  },
  organization: {
    ...template.organization,
    legalName: tradeName.toUpperCase(),
    tradeName,
    taxId: "",
  },
  branding: {
    ...template.branding,
    ...sourceTenant.branding,
    productName: `${tradeName} — ${sourceTenant.product.commercialProductName}`,
    shortName: tradeName,
    supportEmail: adminEmail,
  },
  domains: domain ? [domain] : [],
  modules: [...sourceTenant.modules],
  integrations: Object.fromEntries(
    Object.entries(sourceTenant.integrations ?? {}).map(([code, integration]) => [
      code,
      { ...integration, mode: "FAKE" },
    ]),
  ),
  businessConfig: {
    ...sourceTenant.businessConfig,
    productionSalesBlocked: true,
    pricingApproved: false,
    splitApproved: false,
    commissionApproved: false,
    legalDocumentsApproved: false,
    migrationApproved: false,
    notes: [
      "Tenant criado pela fábrica Yatta; produção bloqueada até homologação.",
      "Providers permanecem em modo FAKE.",
    ],
  },
  initialAdmin: { email: adminEmail, fullName: adminName },
  metadata: {
    firstCustomer: false,
    generatedAt: new Date().toISOString(),
    generatedBy: "YATTA_PRODUCT_FACTORY",
  },
  ...(sourceTenant.publicPaymentPortal
    ? { publicPaymentPortal: { ...sourceTenant.publicPaymentPortal } }
    : {}),
};

// planRules (e as referências a ele) é conteúdo só da Cruzeiro do Sul: preços,
// Cemitério Pedro Fuss, decisões e histórico dela. Cliente novo não herda.
const LUTO_ONLY_KEYS = new Set(["planRules", "detailedRules"]);
const LUTO_ONLY_TEXT = /planRules|luto-cruzeiro|plan-rules-config/u;
function withoutLutoOnlyRules(value) {
  if (Array.isArray(value)) {
    return value
      .filter((item) => typeof item !== "string" || !LUTO_ONLY_TEXT.test(item))
      .map(withoutLutoOnlyRules);
  }
  if (value && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value)
        .filter(([key]) => !LUTO_ONLY_KEYS.has(key))
        .map(([key, item]) => [key, withoutLutoOnlyRules(item)]),
    );
  }
  return value;
}
const baseRules = withoutLutoOnlyRules(sourceRules);

const rules = {
  ...baseRules,
  tenantSlug: slug,
  productionBlocked: true,
  approvals: Object.fromEntries(
    Object.keys(sourceRules.approvals ?? {}).map((key) => [key, false]),
  ),
  metadata: {
    ...(sourceRules.metadata ?? {}),
    generatedAt: new Date().toISOString(),
    generatedBy: "YATTA_PRODUCT_FACTORY",
  },
};

await mkdir("tenants", { recursive: true });
await mkdir(path.join("config/tenants", slug), { recursive: true });
const tenantOutput = path.join("tenants", `${slug}.json`);
const rulesOutput = path.join("config/tenants", slug, "business-rules.json");
await writeFile(tenantOutput, `${JSON.stringify(tenant, null, 2)}\n`);
await writeFile(rulesOutput, `${JSON.stringify(rules, null, 2)}\n`);

console.log(
  JSON.stringify(
    {
      tenant: tenantOutput,
      businessRules: rulesOutput,
      product: tenant.product.commercialProductCode,
      vertical: tenant.product.verticalTemplateCode,
      next: [
        `pnpm tenant:validate -- --config ${tenantOutput}`,
        `pnpm tenant:plan -- --config ${tenantOutput}`,
      ],
    },
    null,
    2,
  ),
);
