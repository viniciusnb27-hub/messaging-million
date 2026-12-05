import { existsSync } from "node:fs";
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const tenantArgument = process.argv.slice(2).find((argument) => argument.startsWith("--tenant="));
const positionalTenant = process.argv.slice(2).find((argument) => !argument.startsWith("--"));
const tenantPath = path.resolve(
  tenantArgument?.slice("--tenant=".length) ??
    positionalTenant ??
    process.env.TENANT_CONFIG_PATH ??
    "tenants/luto-cruzeiro.json",
);
const target = process.env.RELEASE_TARGET ?? "pilot";
const config = JSON.parse(await readFile(tenantPath, "utf8"));
const design = JSON.parse(await readFile(path.resolve("design-system/eva-manifest.json"), "utf8"));
const designSource = JSON.parse(
  await readFile(path.resolve("design-system/eva-source.json"), "utf8"),
);

async function readOptionalJson(relativePath) {
  if (!existsSync(relativePath)) return null;
  try {
    return JSON.parse(await readFile(path.resolve(relativePath), "utf8"));
  } catch {
    return null;
  }
}

const productFactoryReport = await readOptionalJson("validation/product-factory.json");
const goldenTestsReport = await readOptionalJson("validation/golden-tests.json");
const tenantDiagnosticReport = await readOptionalJson(`validation/diagnostic-${config.slug}.json`);
const backupDrillReport = await readOptionalJson("validation/backup-restore-drill.json");
const fullValidationReport = await readOptionalJson("FULL_VALIDATION_REPORT.json");

const checks = [];
const productionSeverity = target === "production" ? "blocker" : "warning";
const check = (name, ok, severity = "blocker", details) =>
  checks.push({ name, ok: Boolean(ok), severity, ...(details ? { details } : {}) });

check(
  "tenant-production-unblocked",
  config.businessConfig.productionSalesBlocked === false,
  productionSeverity,
);
check("pricing-approved", config.businessConfig.pricingApproved === true, productionSeverity);
check("split-approved", config.businessConfig.splitApproved === true, productionSeverity);
check("commission-approved", config.businessConfig.commissionApproved === true, productionSeverity);
check(
  "legal-documents-approved",
  config.businessConfig.legalDocumentsApproved === true,
  productionSeverity,
);
check("migration-approved", config.businessConfig.migrationApproved === true, productionSeverity);

const serializedConfig = JSON.stringify(config);
check(
  "no-placeholder-values",
  !/A_DEFINIR|replace-me|example\.com/i.test(serializedConfig),
  productionSeverity,
);

if (config.product?.commercialProductCode === "YATTA_PATRIMONIO_RECEBIVEIS") {
  check(
    "public-payment-otp",
    config.publicPaymentPortal?.enabled === true && config.publicPaymentPortal?.requireOtp === true,
    productionSeverity,
  );
  check(
    "public-payment-methods",
    config.publicPaymentPortal?.allowedMethods?.includes("PIX") &&
      config.publicPaymentPortal?.allowedMethods?.includes("BOLETO"),
    productionSeverity,
  );
  check(
    "asset-contract-templates",
    existsSync("templates/contracts/vehicle-sale.html") &&
      existsSync("templates/contracts/property-lease.html") &&
      existsSync("templates/contracts/vehicle-rental.html"),
    productionSeverity,
  );
  check(
    "paglog-adapter-endpoint",
    target !== "production" || Boolean(process.env.PAGLOG_ADAPTER_ENDPOINT),
    productionSeverity,
  );
  check(
    "notification-adapter-endpoint",
    target !== "production" || Boolean(process.env.NOTIFICATION_ADAPTER_ENDPOINT),
    productionSeverity,
  );
}

for (const [name, integration] of Object.entries(config.integrations ?? {})) {
  if (integration.enabled) {
    check(`${name}-production`, integration.mode === "PRODUCTION", productionSeverity);
  }
}

check(
  "eva-design-exact",
  design.mode === "eva-repository" &&
    designSource.exact_snapshot === true &&
    Boolean(designSource.sourceCommit) &&
    designSource.sourceDirty === false,
  target === "production" ? "blocker" : "warning",
  { design, designSource },
);
check(
  "pnpm-lockfile",
  existsSync("pnpm-lock.yaml"),
  target === "production" ? "blocker" : "warning",
);
check("static-validation", existsSync("STATIC_VALIDATION_REPORT.json"), "warning");
check(
  "product-factory-validation",
  productFactoryReport?.ok === true,
  target === "production" ? "blocker" : "warning",
  productFactoryReport ?? { missing: true },
);
check(
  "golden-tests",
  goldenTestsReport?.ok === true,
  target === "production" ? "blocker" : "warning",
  goldenTestsReport ?? { missing: true },
);
check(
  "tenant-diagnostic",
  tenantDiagnosticReport?.pilotReadyStatic === true,
  target === "production" ? "blocker" : "warning",
  tenantDiagnosticReport ?? { missing: true },
);
check("sbom", existsSync("SBOM.json"), target === "production" ? "blocker" : "warning");
check(
  "backup-restore-evidence",
  backupDrillReport?.backupStatus === "PASSED" && backupDrillReport?.restoreStatus === "PASSED",
  target === "production" ? "blocker" : "warning",
  backupDrillReport ?? { missing: true },
);
check(
  "full-validation",
  fullValidationReport?.passed === true,
  target === "production" ? "blocker" : "warning",
  fullValidationReport ?? { missing: true },
);

const blockers = checks.filter((item) => !item.ok && item.severity === "blocker");
const warnings = checks.filter((item) => !item.ok && item.severity === "warning");
const report = {
  product: "YATTA_GESTOR_NEGOCIOS",
  tenant: config.slug,
  target,
  generatedAt: new Date().toISOString(),
  ready: blockers.length === 0,
  blockers,
  warnings,
  checks,
};
await writeFile("RELEASE_READINESS.json", JSON.stringify(report, null, 2) + "\n");
console.log(JSON.stringify(report, null, 2));
if (!report.ready) process.exit(1);
