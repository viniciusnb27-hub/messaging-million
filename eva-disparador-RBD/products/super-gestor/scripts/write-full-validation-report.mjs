import { existsSync } from "node:fs";
import { readFile, writeFile } from "node:fs/promises";
import { execFileSync } from "node:child_process";

async function readJson(file) {
  if (!existsSync(file)) return null;
  try {
    return JSON.parse(await readFile(file, "utf8"));
  } catch {
    return null;
  }
}

let commit = null;
try {
  commit = execFileSync("git", ["rev-parse", "HEAD"], {
    encoding: "utf8",
    stdio: ["ignore", "pipe", "ignore"],
  }).trim();
} catch {
  // ZIPs sem .git são suportados.
}

const reports = {
  platform: await readJson("PLATFORM_VERIFY_REPORT.json"),
  typescriptSyntax: await readJson("TS_SYNTAX_REPORT.json"),
  sqlStatic: await readJson("SQL_STATIC_REPORT.json"),
  staticValidation: await readJson("STATIC_VALIDATION_REPORT.json"),
  productFactory: await readJson("validation/product-factory.json"),
  goldenTests: await readJson("validation/golden-tests.json"),
  lutoDiagnostic: await readJson("validation/diagnostic-luto-cruzeiro.json"),
  celomarDiagnostic: await readJson("validation/diagnostic-celomar-patrimonio.json"),
  backupRestore: await readJson("validation/backup-restore-drill.json"),
  designSource: await readJson("design-system/eva-source.json"),
  preflight: await readJson("validation/codex-preflight.json"),
};

const runtimeCertified = existsSync("validation/runtime-certified.marker");
const staticPassed =
  reports.platform?.ok === true &&
  (reports.typescriptSyntax?.diagnostics?.length ?? 1) === 0 &&
  (reports.sqlStatic?.diagnostics?.length ?? 1) === 0 &&
  reports.productFactory?.ok === true &&
  reports.goldenTests?.ok === true;
const designExact =
  reports.designSource?.exact_snapshot === true &&
  Boolean(reports.designSource?.sourceCommit) &&
  reports.designSource?.sourceDirty === false;

const report = {
  product: "YATTA_SUPER_GESTOR",
  productCode: "YATTA_GESTOR_NEGOCIOS",
  version: "3.0.0",
  generatedAt: new Date().toISOString(),
  passed: Boolean(runtimeCertified && staticPassed && designExact),
  status: runtimeCertified
    ? staticPassed && designExact
      ? "CERTIFIED_FOR_PILOT"
      : "FAILED_GATES"
    : "RUNTIME_NOT_CERTIFIED",
  commit,
  runtimeCertified,
  staticPassed,
  designExact,
  commands: [
    "pnpm install --frozen-lockfile",
    "pnpm product:validate",
    "pnpm golden:test",
    "pnpm design:sync",
    "pnpm design:check",
    "pnpm platform:verify",
    "pnpm verify",
    "pnpm db:start",
    "pnpm db:reset",
    "pnpm db:types",
    "pnpm db:test",
    "pnpm client:luto:provision",
    "pnpm client:luto:smoke",
    "pnpm client:celomar:provision",
    "pnpm client:celomar:smoke",
    "pnpm demo",
    "pnpm test:e2e",
    "pnpm backup:drill",
  ],
  tenants: ["luto-cruzeiro", "celomar-patrimonio"],
  reports,
  productionStillRequires: [
    "Paglog official API and sandbox",
    "MobiMedical API and sandbox",
    "signature provider and sandbox",
    "notification provider and delivery proof",
    "approved pricing, split, commission and delinquency rules",
    "approved legal documents",
    "real data migration and reconciliation",
    "backup restoreStatus PASSED",
    "production canary",
  ],
};

await writeFile("FULL_VALIDATION_REPORT.json", `${JSON.stringify(report, null, 2)}\n`);
console.log(JSON.stringify(report, null, 2));
if (runtimeCertified && !report.passed) process.exit(1);
