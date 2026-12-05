import { createHash } from "node:crypto";
import { readdir, readFile, stat, writeFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import path from "node:path";

const root = process.cwd();
const ignoredRoots = [
  ".git",
  "node_modules",
  "dist",
  ".output",
  "coverage",
  ".generated/eva-design-source",
  "validation/backups",
  "validation-logs",
];
const ignoredFiles = new Set(["MANIFEST.sha256", "TREE.txt"]);

function ignored(relative) {
  return ignoredRoots.some((item) => relative === item || relative.startsWith(`${item}/`));
}

async function walk(directory, output) {
  for (const entry of await readdir(directory, { withFileTypes: true })) {
    const full = path.join(directory, entry.name);
    const relative = path.relative(root, full).replaceAll("\\", "/");
    if (ignored(relative)) continue;
    if (entry.isDirectory()) await walk(full, output);
    else if (!ignoredFiles.has(relative)) output.push(relative);
  }
}

async function sha256(relative) {
  const buffer = await readFile(path.join(root, relative));
  return createHash("sha256").update(buffer).digest("hex");
}

async function json(relative, fallback = null) {
  if (!existsSync(path.join(root, relative))) return fallback;
  try {
    return JSON.parse(await readFile(path.join(root, relative), "utf8"));
  } catch {
    return fallback;
  }
}

const files = [];
await walk(root, files);
files.sort();

const workflows = (await json("config/workflows/catalog.json", { templates: [] })).templates ?? [];
const forms = (await json("config/forms/catalog.json", { forms: [] })).forms ?? [];
const factory = await json("config/product-factory/catalog.json", {
  coreModules: [],
  verticals: [],
});
const modules = new Set([
  ...(factory.coreModules ?? []),
  ...(factory.verticals ?? []).flatMap((vertical) => vertical.modules ?? []),
]);
const goldenFiles = [
  await json("config/golden-tests/luto-cruzeiro.json", { scenarios: [] }),
  await json("config/golden-tests/celomar-patrimonio.json", { scenarios: [] }),
];
const goldenScenarios = goldenFiles.reduce(
  (total, item) => total + (item.scenarios?.length ?? 0),
  0,
);
const edgeFunctions = existsSync(path.join(root, "supabase/functions"))
  ? (await readdir(path.join(root, "supabase/functions"), { withFileTypes: true })).filter(
      (entry) => entry.isDirectory() && entry.name !== "_shared",
    ).length
  : 0;

const inventory = {
  files: files.length + 2,
  bytes: (await Promise.all(files.map((file) => stat(path.join(root, file))))).reduce(
    (sum, item) => sum + item.size,
    0,
  ),
  typescriptFiles: files.filter((file) => /\.(?:ts|tsx)$/.test(file)).length,
  sqlMigrations: files.filter((file) => /^supabase\/migrations\/.*\.sql$/.test(file)).length,
  edgeFunctions,
  workflows: workflows.length,
  dynamicForms: forms.length,
  platformModules: modules.size,
  goldenScenarios,
  tenants: files.filter(
    (file) => /^tenants\/[^/]+\.json$/.test(file) && !file.endsWith("_template.json"),
  ).length,
};

const reports = {
  static: await json("STATIC_VALIDATION_REPORT.json"),
  typescriptSyntax: await json("TS_SYNTAX_REPORT.json"),
  sqlStatic: await json("SQL_STATIC_REPORT.json"),
  platform: await json("PLATFORM_VERIFY_REPORT.json"),
  productFactory: await json("validation/product-factory.json"),
  goldenTests: await json("validation/golden-tests.json"),
  security: await json("validation/security-check.json"),
  full: await json("FULL_VALIDATION_REPORT.json"),
  design: await json("design-system/eva-source.json"),
};

const staticPassed = Boolean(
  reports.static?.ok &&
  reports.typescriptSyntax?.diagnostics?.length === 0 &&
  reports.sqlStatic?.diagnostics?.length === 0 &&
  reports.platform?.ok &&
  reports.productFactory?.ok &&
  reports.goldenTests?.ok &&
  reports.security?.ok,
);

const finalStatic = {
  product: "YATTA_SUPER_GESTOR",
  version: "3.0.0",
  generatedAt: new Date().toISOString(),
  passed: staticPassed,
  inventory,
  checks: {
    jsonAndShell: reports.static?.ok ?? false,
    typescriptSyntax: reports.typescriptSyntax?.diagnostics?.length === 0,
    sqlStatic: reports.sqlStatic?.diagnostics?.length === 0,
    platformStructure: reports.platform?.ok ?? false,
    productFactory: reports.productFactory?.ok ?? false,
    goldenTests: reports.goldenTests?.ok ?? false,
    securityScan: reports.security?.ok ?? false,
    pilotStaticLuto: (await json("RELEASE_READINESS_LUTO_PILOT.json"))?.ready ?? false,
    pilotStaticCelomar: (await json("RELEASE_READINESS_CELOMAR_PILOT.json"))?.ready ?? false,
    productionBlockedLuto: !((await json("RELEASE_READINESS_LUTO_PRODUCTION.json"))?.ready ?? true),
    productionBlockedCelomar: !(
      (await json("RELEASE_READINESS_CELOMAR_PRODUCTION.json"))?.ready ?? true
    ),
  },
  runtime: {
    certified: reports.full?.passed ?? false,
    exactEvaDesign: reports.design?.exact_snapshot ?? false,
    lockfile: existsSync(path.join(root, "pnpm-lock.yaml")),
    note: "A certificação integral exige internet, Docker/Supabase e acesso ao repositório EVA.",
  },
};
await writeFile("FINAL_STATIC_VALIDATION.json", `${JSON.stringify(finalStatic, null, 2)}\n`);

const implementation = {
  name: "yatta-super-gestor-codex-ready",
  productCode: "YATTA_GESTOR_NEGOCIOS",
  version: "3.0.0",
  generatedAt: new Date().toISOString(),
  commercialProducts: ["YATTA_PLANOS_BENEFICIOS", "YATTA_PATRIMONIO_RECEBIVEIS"],
  tenants: ["luto-cruzeiro", "celomar-patrimonio"],
  stack: {
    packageManager: "pnpm@11.8.0",
    node: ">=22",
    react: "19",
    typescript: "5.8",
    supabase: "Postgres 17",
  },
  inventory,
  capabilities: [
    "multi-tenant SaaS core",
    "Customer 360",
    "universal receivables engine",
    "public CPF/CNPJ + OTP payment portal",
    "custom fields and dynamic forms",
    "declarative workflows and worker",
    "multichannel notification center and worker",
    "document builder",
    "universal importer",
    "support console",
    "SaaS lifecycle and metering",
    "tenant/product factory",
    "Luto Cruzeiro funeral and telemedicine vertical",
    "Celomar vehicle sales, property leases and vehicle rentals vertical",
    "EVA design-system synchronizer",
    "Paglog, MobiMedical, signature and notification provider adapters",
    "one-command Codex runtime certification",
  ],
  validation: {
    staticPassed,
    runtimeCertified: reports.full?.passed ?? false,
    exactEvaDesign: reports.design?.exact_snapshot ?? false,
    goldenScenarios: `${reports.goldenTests?.passed ?? 0}/${reports.goldenTests?.total ?? 0}`,
  },
  oneCommand: "EVA_REPO_PATH=../eva-disparador bash scripts/codex-go.sh",
  externalBlockers: [
    "exact EVA design synchronization",
    "runtime certification with npm and Docker/Supabase",
    "Paglog official API and sandbox",
    "MobiMedical official API and sandbox",
    "signature provider and sandbox",
    "notification/OTP provider",
    "approved business and legal rules",
    "real-data migration and reconciliation",
    "backup restore proof",
    "production canary",
  ],
};
await writeFile("IMPLEMENTATION_MANIFEST.json", `${JSON.stringify(implementation, null, 2)}\n`);

const criticalFiles = [
  "package.json",
  "README.md",
  "AGENTS.md",
  "CODEX_START_HERE.md",
  "codex/taskboard.yaml",
  "PRODUCT_MAP.json",
  "tenants/luto-cruzeiro.json",
  "tenants/celomar-patrimonio.json",
  "config/product-factory/catalog.json",
  "config/workflows/catalog.json",
  "config/forms/catalog.json",
  "packages/domain/src/billing-engine.ts",
  "packages/domain/src/customer-360.ts",
  "packages/product-factory/src/workflow.ts",
  "supabase/migrations/202609200039_universal_payment_portal.sql",
  "supabase/migrations/202609200041_universal_charge_commands.sql",
  "supabase/functions/public-payment-portal/index.ts",
  "supabase/functions/outbox-worker/index.ts",
  "supabase/functions/integration-worker/index.ts",
  "scripts/codex-go.sh",
  "scripts/codex-preflight.mjs",
  "scripts/sync-eva-design-system.mjs",
  "scripts/release-readiness.mjs",
].filter((file) => existsSync(path.join(root, file)));
const criticalHashes = Object.fromEntries(
  await Promise.all(criticalFiles.map(async (file) => [file, await sha256(file)])),
);
const release = {
  name: "yatta-super-gestor-codex-ready",
  version: "3.0.0",
  generatedAt: new Date().toISOString(),
  inventory,
  commercialProducts: implementation.commercialProducts,
  tenants: implementation.tenants,
  staticGates: staticPassed ? "passed" : "failed",
  runtimeCertification: reports.full?.passed ? "passed" : "required",
  pilotReadiness: {
    luto: (await json("RELEASE_READINESS_LUTO_PILOT.json"))?.ready ?? false,
    celomar: (await json("RELEASE_READINESS_CELOMAR_PILOT.json"))?.ready ?? false,
  },
  productionReadiness: "blocked_as_designed",
  evaDesign: reports.design,
  launchCommand: implementation.oneCommand,
  criticalFiles: criticalHashes,
};
await writeFile("RELEASE_MANIFEST.json", `${JSON.stringify(release, null, 2)}\n`);

// Recalculate tree after generated manifests are present.
const finalFiles = [];
await walk(root, finalFiles);
finalFiles.sort();
await writeFile("TREE.txt", `${finalFiles.join("\n")}\n`);
const hashLines = [];
for (const file of finalFiles.filter((file) => file !== "MANIFEST.sha256")) {
  hashLines.push(`${await sha256(file)}  ${file}`);
}
await writeFile("MANIFEST.sha256", `${hashLines.join("\n")}\n`);

console.log(
  JSON.stringify({ ok: staticPassed, inventory, criticalFiles: criticalFiles.length }, null, 2),
);
if (!staticPassed) process.exit(1);
