import { existsSync } from "node:fs";
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const root = process.cwd();
const required = [
  "package.json",
  "AGENTS.md",
  "CODEX_START_HERE.md",
  "packages/yatta-ui/src/index.ts",
  "packages/tenant-config/src/index.ts",
  "packages/domain/src/receivables.ts",
  "packages/domain/src/assets.ts",
  "tools/provision/src/cli.ts",
  "tools/importer/src/cli.ts",
  "tenants/luto-cruzeiro.json",
  "tenants/celomar-patrimonio.json",
  "templates/verticals/funeral-telemedicine.v1.json",
  "templates/verticals/assets-receivables.v1.json",
  "templates/contracts/vehicle-sale.html",
  "templates/contracts/property-lease.html",
  "templates/contracts/vehicle-rental.html",
  "templates/contracts/payment-second-copy.html",
  "supabase/migrations/202609200001_yatta_control_plane.sql",
  "supabase/migrations/202609200002_seller_team_members.sql",
  "supabase/migrations/202609200016_assets_receivables.sql",
  "supabase/migrations/202609200017_public_payment_portal.sql",
  "supabase/migrations/202609200018_assets_vertical_provisioning.sql",
  "supabase/migrations/202609200019_assets_ui_views.sql",
  "supabase/migrations/202609200020_asset_job_handlers.sql",
  "supabase/migrations/202609200021_asset_commands.sql",
  "supabase/migrations/202609200022_asset_master_commands.sql",
  "supabase/migrations/202609200023_public_payment_hardening.sql",
  "supabase/functions/public-payment-portal/index.ts",
  "supabase/functions/asset-operations/index.ts",
  "supabase/functions/outbox-worker/index.ts",
  "apps/web/src/pages/PublicSecondCopyPage.tsx",
  "apps/web/src/pages/AssetOperationPage.tsx",
  "apps/web/src/pages/AssetsPage.tsx",
  "apps/web/src/pages/VehicleSalesPage.tsx",
  "apps/web/src/pages/PropertyLeasesPage.tsx",
  "apps/web/src/pages/VehicleRentalsPage.tsx",
  "apps/web/src/pages/ReceivablesPage.tsx",
  "design-system/eva-manifest.json",
  "product/products.json",
  "packages/domain/src/billing-engine.ts",
  "packages/domain/src/customer-360.ts",
  "packages/product-factory/src/index.ts",
  "packages/notifications/src/index.ts",
  "config/product-factory/catalog.json",
  "config/workflows/catalog.json",
  "config/forms/catalog.json",
  "config/golden-tests/luto-cruzeiro.json",
  "config/golden-tests/celomar-patrimonio.json",
  "supabase/migrations/202609200025_universal_billing_core.sql",
  "supabase/migrations/202609200026_customer_360.sql",
  "supabase/migrations/202609200038_product_factory_templates.sql",
  "supabase/migrations/202609200039_universal_payment_portal.sql",
  "supabase/migrations/202609200040_workers_and_diagnostics.sql",
  "supabase/migrations/202609200041_universal_charge_commands.sql",
  "supabase/functions/notification-worker/index.ts",
  "supabase/functions/workflow-worker/index.ts",
  "apps/web/src/pages/Customer360Page.tsx",
  "apps/web/src/pages/WorkflowsPage.tsx",
  "apps/web/src/pages/ProductFactoryPage.tsx",
  "apps/web/src/pages/SupportConsolePage.tsx",
  "scripts/codex-go.sh",
  "scripts/codex-preflight.mjs",
];

const checks = [];
const warning = (name, ok, details = []) => checks.push({ name, ok, severity: "warning", details });
const requiredCheck = (name, ok, details = []) =>
  checks.push({ name, ok, severity: "required", details });

const missing = required.filter((file) => !existsSync(path.join(root, file)));
requiredCheck("required-files", missing.length === 0, missing);

async function loadTenant(file) {
  return JSON.parse(await readFile(path.join(root, file), "utf8"));
}

function validateSharedTenant(tenant, expected) {
  requiredCheck(`${expected.slug}:schema-version`, tenant.schemaVersion === 1);
  requiredCheck(
    `${expected.slug}:platform-product`,
    tenant.product?.code === "YATTA_GESTOR_NEGOCIOS",
  );
  // O tenant pode usar a marca comercial do parceiro (ex.: CRUZEIRO_LIFE) como alias
  // do produto do catálogo (ex.: YATTA_PLANOS_BENEFICIOS).
  const acceptedCommercialCodes = [
    expected.commercialProductCode,
    ...(expected.commercialProductAliases ?? []),
  ];
  const commercialProductOk = acceptedCommercialCodes.includes(
    tenant.product?.commercialProductCode,
  );
  requiredCheck(
    `${expected.slug}:commercial-product`,
    commercialProductOk,
    commercialProductOk
      ? []
      : [
          `esperado: ${acceptedCommercialCodes.join(" ou ")}`,
          `atual: ${tenant.product?.commercialProductCode}`,
        ],
  );
  requiredCheck(
    `${expected.slug}:vertical-template`,
    tenant.product?.verticalTemplateCode === expected.verticalTemplateCode,
  );
  requiredCheck(
    `${expected.slug}:production-blocked`,
    tenant.businessConfig?.productionSalesBlocked === true,
  );

  const productionModes = Object.entries(tenant.integrations ?? {})
    .filter(([, config]) => config?.mode === "PRODUCTION")
    .map(([name]) => name);
  requiredCheck(
    `${expected.slug}:no-production-integrations`,
    productionModes.length === 0,
    productionModes,
  );

  const missingModules = expected.modules.filter((module) => !tenant.modules?.includes(module));
  requiredCheck(`${expected.slug}:required-modules`, missingModules.length === 0, missingModules);
}

try {
  const luto = await loadTenant("tenants/luto-cruzeiro.json");
  validateSharedTenant(luto, {
    slug: "luto-cruzeiro",
    commercialProductCode: "YATTA_PLANOS_BENEFICIOS",
    commercialProductAliases: ["CRUZEIRO_LIFE"],
    verticalTemplateCode: "FUNERAL_TELEMEDICINE_V1",
    modules: [
      "customers",
      "contracts",
      "billing",
      "sales",
      "telemedicine",
      "funeral_assistance",
      "customer_360",
      "custom_fields",
      "workflow_engine",
      "notifications",
      "document_builder",
      "universal_importer",
      "universal_billing",
      "public_payment_portal",
    ],
  });
  requiredCheck("luto-cruzeiro:first-customer", luto.metadata?.firstCustomer === true);
} catch (error) {
  requiredCheck("luto-cruzeiro:json", false, [String(error)]);
}

try {
  const celomar = await loadTenant("tenants/celomar-patrimonio.json");
  validateSharedTenant(celomar, {
    slug: "celomar-patrimonio",
    commercialProductCode: "YATTA_PATRIMONIO_RECEBIVEIS",
    verticalTemplateCode: "ASSET_RECEIVABLES_V1",
    // Foco em veículos (docs/29_FLOW_AMBIENTES.md). property_leases, custom_fields,
    // workflow_engine e universal_importer saíram do tenant em 2026-10-16.
    modules: [
      "dashboard",
      "customers",
      "contracts",
      "billing",
      "assets",
      "vehicle_sales",
      "vehicle_rentals",
      "asset_expenses",
      "receivable_schedules",
      "public_payment_portal",
      "client_portal",
      "integrations",
      "imports",
      "reports",
      "audit",
      "settings",
      "customer_360",
      "notifications",
      "document_builder",
      "universal_billing",
    ],
  });
  requiredCheck("celomar-patrimonio:second-customer", celomar.metadata?.secondCustomer === true);
  requiredCheck(
    "celomar-patrimonio:portfolio-size",
    Number(celomar.metadata?.estimatedInstallmentVehicleSales) === 150 &&
      Number(celomar.metadata?.estimatedPropertyLeases) === 40 &&
      Number(celomar.metadata?.estimatedRideHailingVehicleRentals) === 30,
  );
  requiredCheck(
    "celomar-patrimonio:secure-public-payment",
    celomar.publicPaymentPortal?.enabled === true &&
      celomar.publicPaymentPortal?.requireOtp === true &&
      celomar.integrations?.paglog?.enabled === true,
  );
  requiredCheck(
    "celomar-patrimonio:no-unneeded-clinical-integration",
    celomar.integrations?.mobimedical?.enabled === false,
  );
} catch (error) {
  requiredCheck("celomar-patrimonio:json", false, [String(error)]);
}

try {
  const pkg = JSON.parse(await readFile(path.join(root, "package.json"), "utf8"));
  requiredCheck("package-name", pkg.name === "yatta-gestor-negocios");
  for (const script of [
    "tenant:provision",
    "client:luto:validate",
    "client:celomar:validate",
    "quickstart:all",
    "import:validate",
    "import:apply",
    "design:sync",
    "codex:go",
    "product:validate",
    "golden:test",
    "tenant:diagnose",
    "sbom:generate",
  ]) {
    requiredCheck(`package-script:${script}`, Boolean(pkg.scripts?.[script]));
  }
} catch (error) {
  requiredCheck("package-json", false, [String(error)]);
}

try {
  const products = JSON.parse(await readFile(path.join(root, "product/products.json"), "utf8"));
  const catalog = Array.isArray(products)
    ? products
    : (products.commercialProducts ?? products.products ?? []);
  const codes = new Set(catalog.map((product) => product.code));
  requiredCheck(
    "commercial-products-catalog",
    codes.has("YATTA_PLANOS_BENEFICIOS") && codes.has("YATTA_PATRIMONIO_RECEBIVEIS"),
    [...codes],
  );
} catch (error) {
  requiredCheck("commercial-products-catalog", false, [String(error)]);
}

try {
  const source = JSON.parse(
    await readFile(path.join(root, "design-system/eva-source.json"), "utf8"),
  );
  warning(
    "eva-design-exact-snapshot",
    source.exact_snapshot === true,
    source.exact_snapshot
      ? []
      : ["Execute EVA_REPO_PATH=../eva-disparador pnpm design:sync antes da produção."],
  );
} catch (error) {
  warning("eva-design-exact-snapshot", false, [String(error)]);
}

const publicPortalSql = await readFile(
  path.join(root, "supabase/migrations/202609200017_public_payment_portal.sql"),
  "utf8",
);
requiredCheck(
  "public-payment:no-anon-table-policy",
  !/create\s+policy[\s\S]{0,400}\bto\s+(?:anon|public)\b/i.test(publicPortalSql),
);
requiredCheck(
  "public-payment:otp-required",
  /public_payment_challenges/.test(publicPortalSql) &&
    /public_payment_sessions/.test(publicPortalSql),
);

const universalPortalSql = await readFile(
  path.join(root, "supabase/migrations/202609200039_universal_payment_portal.sql"),
  "utf8",
);
requiredCheck(
  "public-payment:universal-directory",
  /app_public_payment_directory_v2/.test(universalPortalSql) &&
    /payment_portal_subjects/.test(universalPortalSql),
);
requiredCheck(
  "public-payment:phone-maps-to-sms",
  /pc\.kind='PHONE' then 'SMS'/.test(universalPortalSql),
);

const report = {
  product: "YATTA_GESTOR_NEGOCIOS",
  commercialProducts: ["YATTA_PLANOS_BENEFICIOS", "YATTA_PATRIMONIO_RECEBIVEIS"],
  generatedAt: new Date().toISOString(),
  ok: checks.filter((check) => check.severity === "required").every((check) => check.ok),
  warnings: checks.filter((check) => check.severity === "warning" && !check.ok),
  checks,
};

await writeFile(
  path.join(root, "PLATFORM_VERIFY_REPORT.json"),
  JSON.stringify(report, null, 2) + "\n",
);

for (const check of checks) {
  const prefix =
    check.severity === "warning" ? (check.ok ? "OK" : "WARN") : check.ok ? "OK" : "FAIL";
  console.log(`${prefix} ${check.name}`);
  if (check.details?.length) {
    console.log(`  ${check.details.join(", ")}`);
  }
}

if (!report.ok) process.exit(1);
