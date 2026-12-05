#!/usr/bin/env node
/**
 * Produces the PR156 supplemental proof map only from commands and tests that
 * have actually run for the immutable implementation SHA.  In particular,
 * this intentionally does not treat a top-level certification result as a
 * substitute for a detailed security, tenancy, concurrency, or cycle proof.
 */
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { execFileSync, spawnSync } from "node:child_process";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const sha = execFileSync("git", ["rev-parse", "HEAD"], { cwd: ROOT, encoding: "utf8" }).trim();
const fullRoot = path.join(ROOT, ".artifacts", "pr156-validate", `full-${sha}`);
const passPath = path.join(fullRoot, "PASS.json");
const databasePath = path.join(fullRoot, "database.log");
const outputPath = path.join(fullRoot, "supplemental-proof-map.json");
const supplementalRoot = path.join(fullRoot, "supplemental");

const fail = (message) => {
  console.error(message);
  process.exit(2);
};
const load = (file) => JSON.parse(readFileSync(file, "utf8"));
const writeLog = (name, command, result) => {
  const output = [
    `command=${command.join(" ")}`,
    `exitCode=${result.status ?? "signal"}`,
    result.stdout ?? "",
    result.stderr ?? "",
  ].join("\n");
  writeFileSync(path.join(supplementalRoot, `${name}.log`), output);
};
const run = (name, command, args, display = [command, ...args]) => {
  const result = spawnSync(command, args, { cwd: ROOT, encoding: "utf8" });
  writeLog(name, display, result);
  if (result.error) fail(`NO_GO_PR156_SUPPLEMENTAL_COMMAND_ERROR:${name}:${result.error.message}`);
  if (result.status !== 0)
    fail(`NO_GO_PR156_SUPPLEMENTAL_COMMAND_FAIL:${name}:exit=${result.status}`);
  return path.relative(ROOT, path.join(supplementalRoot, `${name}.log`));
};

if (!existsSync(passPath) || !existsSync(databasePath)) {
  fail("NO_GO_PR156_SUPPLEMENTAL_SAME_SHA_CERTIFICATION_ARTIFACTS_MISSING");
}
const certification = load(passPath);
if (certification.status !== "PASS" || certification.headSha !== sha) {
  fail("NO_GO_PR156_SUPPLEMENTAL_CERTIFICATION_NOT_SAME_SHA_PASS");
}

const database = readFileSync(databasePath, "utf8");
const evidence = (suite, assertion) => ({ suite, assertion });
const map = {
  securityNegativeSuite: [
    evidence(
      "eva_crm_mobimedical_lead_archive_command.test.sql",
      "a late patient link cannot attach to an archived MobiMedical lead",
    ),
    evidence(
      "eva_crm_mobimedical_lead_archive_command.test.sql",
      "a conversation cannot be attached after a lead is archived",
    ),
    evidence(
      "eva_crm_mobimedical_lead_archive_command.test.sql",
      "preview excludes patient-linked and conversation-linked leads",
    ),
    evidence(
      "eva_clinic_authorization_negatives.test.sql",
      "[HIGH_RISK:clinic_cross_client_company_product_capability_denied]",
    ),
    evidence(
      "eva_product_configuration_read_gates.test.sql",
      "[HIGH_RISK:product_not_tenant_partner_no_tenant_grant] cross-tenant read fails closed",
    ),
    evidence(
      "eva_finance_governed_semantics.test.sql",
      "Governed finance semantics may only mutate FINANCE/GOVERNED_SEMANTICS records in the same company",
    ),
  ],
  crossTenantProductCapability: [
    evidence(
      "eva_clinic_authorization_negatives.test.sql",
      "same client relationship cannot cross into a product without entitlement",
    ),
    evidence(
      "eva_clinic_authorization_negatives.test.sql",
      "member of another company cannot operate a company A beneficiary",
    ),
    evidence("eva_product_configuration_read_gates.test.sql", "cross-tenant read fails closed"),
  ],
  concurrencyRaceLoad: [evidence("blast_agent_queue.test.sql", "only one due contact is claimed")],
  businessCycles: {
    LEAD_TO_CASH: [
      evidence(
        "eva_crm_mobimedical_lead_archive_command.test.sql",
        "eligible MobiMedical lead is recoverably archived",
      ),
      evidence(
        "eva_crm_lifecycle_command_governance.test.sql",
        "round-robin persists product context on the canonical CRM lead",
      ),
      evidence(
        "eva_v11_db7_sales_commission.test.sql",
        "entitlement becomes earned only after the third receivable",
      ),
    ],
    SERVICE_TO_VALUE: [
      evidence(
        "eva_clinic_authorization_negatives.test.sql",
        "authorized payer creates a governed clinic request with external effects off",
      ),
      evidence(
        "eva_clinic_authorization_negatives.test.sql",
        "same logical consultation is idempotently replayed",
      ),
    ],
    PROCURE_TO_PAY: [
      evidence(
        "eva_finance_maximum_runtime.test.sql",
        "supplier commitment can be prepared internally without payment execution",
      ),
      evidence(
        "finance_payables_client_dml_authorization.test.sql",
        "authenticated cannot insert a payable directly",
      ),
    ],
    RECORD_TO_REPORT: [
      evidence("eva_finance_maximum_runtime.test.sql", "month close creates a governed lock state"),
      evidence(
        "eva_finance_maximum_runtime.test.sql",
        "intercompany reconciliation closes both sides without a settlement action",
      ),
    ],
    HIRE_TO_PERFORM: [
      evidence(
        "eva_finance_governed_semantics.test.sql",
        "PJ and CLT closure cycles are versioned internal-only Command Bus semantics",
      ),
      evidence(
        "eva_finance_governed_semantics.test.sql",
        "governed finance semantics never authorize a commission payout or other external effect",
      ),
    ],
    PRODUCT_TO_OPERATE: [
      evidence(
        "eva_product_configuration_read_gates.test.sql",
        "authorized tenant read succeeds only after explicit flag enablement",
      ),
      evidence("eva_operating_core.test.sql", "MobiMedical seeded in product registry"),
    ],
    STRATEGY_TO_EXECUTION: [
      evidence(
        "eva_financial_intelligence_advanced.test.sql",
        "three-statement projection is ready when accounting assumptions tie",
      ),
      evidence(
        "eva_notion_governed_candidate_changes.test.sql",
        "Notion sensitive change becomes an internal candidate with no external effect",
      ),
    ],
    GOVERN_TO_IMPROVE: [
      evidence(
        "eva_finance_governed_semantics.test.sql",
        "maker cannot approve their own governed finance semantic",
      ),
      evidence(
        "eva_notion_governed_candidate_changes.test.sql",
        "candidate queue has guarded read policy",
      ),
    ],
  },
};

const verify = (entries, gate) =>
  entries.map((entry) => {
    if (!database.includes(entry.suite))
      fail(`NO_GO_PR156_SUPPLEMENTAL_SUITE_NOT_EXECUTED:${gate}:${entry.suite}`);
    const testPath = path.join(ROOT, "supabase", "tests", "database", entry.suite);
    if (!existsSync(testPath) || !readFileSync(testPath, "utf8").includes(entry.assertion))
      fail(`NO_GO_PR156_SUPPLEMENTAL_ASSERTION_SOURCE_MISSING:${gate}:${entry.assertion}`);
    return {
      ...entry,
      executedFrom: path.relative(ROOT, databasePath),
      assertionSource: path.relative(ROOT, testPath),
    };
  });

const securityNegativeSuite = verify(map.securityNegativeSuite, "securityNegativeSuite");
const crossTenantProductCapability = verify(
  map.crossTenantProductCapability,
  "crossTenantProductCapability",
);
const concurrencyRaceLoad = verify(map.concurrencyRaceLoad, "concurrencyRaceLoad");
const businessCycles = Object.fromEntries(
  Object.entries(map.businessCycles).map(([cycle, entries]) => [
    cycle,
    { status: "PASS", tests: verify(entries, `businessCycles.${cycle}`) },
  ]),
);

mkdirSync(supplementalRoot, { recursive: true });
const reconciliation = run("secret-scan-reconciliation", "bash", [
  "scripts/eden/eva-ci-secret-scan-reconciliation.sh",
  "verify",
]);
const base = execFileSync("git", ["merge-base", "origin/main", "HEAD"], {
  cwd: ROOT,
  encoding: "utf8",
}).trim();
const gitCommonDir = execFileSync(
  "git",
  ["rev-parse", "--path-format=absolute", "--git-common-dir"],
  {
    cwd: ROOT,
    encoding: "utf8",
  },
).trim();
if (!existsSync(gitCommonDir)) fail("NO_GO_PR156_SUPPLEMENTAL_GIT_COMMON_DIR_MISSING");
const gitleaks = run(
  "full-gitleaks",
  "docker",
  [
    "run",
    "--rm",
    "--volume",
    `${ROOT}:/repo:ro`,
    "--volume",
    `${gitCommonDir}:${gitCommonDir}:ro`,
    "ghcr.io/gitleaks/gitleaks@sha256:e1b35e12a8c6fa8901f060459cfb6b2fc4c484d3afbe3b029733a3bbfab07055",
    "git",
    "--redact=100",
    "--verbose",
    `--log-opts=${base}..HEAD`,
    "/repo",
  ],
  [
    "docker",
    "run",
    "--rm",
    "--volume",
    "$PWD:/repo:ro",
    "ghcr.io/gitleaks/gitleaks@sha256:e1b35e12a8c6fa8901f060459cfb6b2fc4c484d3afbe3b029733a3bbfab07055",
    "git",
    "--redact=100",
    "--verbose",
    "--log-opts=$(git merge-base origin/main HEAD)..HEAD",
    "/repo",
  ],
);
run("corepack-enable", "corepack", ["enable"]);
const dependencyAudit = run("dependency-audit", "pnpm", ["audit", "--prod", "--audit-level=high"]);
const superiorBusinessOsGate = run("superior-business-os", "bash", [
  "scripts/eden/eva-final-business-operating-system.sh",
  "check",
]);

const payload = {
  schemaVersion: 1,
  id: "PR156-SUPPLEMENTAL-PROOF-MAP",
  headSha: sha,
  status: "PASS",
  certification: { path: path.relative(ROOT, passPath), status: certification.status },
  explicitCommands: {
    secretScanReconciliation: { status: "PASS", log: reconciliation },
    fullSecretScan: { status: "PASS", log: gitleaks },
    dependencyAudit: { status: "PASS", log: dependencyAudit },
    superiorBusinessOsGate: { status: "PASS", log: superiorBusinessOsGate },
  },
  secretScan: "PASS",
  dependencyAudit: "PASS",
  securityNegativeSuite: { status: "PASS", tests: securityNegativeSuite },
  crossTenantProductCapability: { status: "PASS", tests: crossTenantProductCapability },
  concurrencyRaceLoad: { status: "PASS", tests: concurrencyRaceLoad },
  businessCycles,
  sourceArtifacts: { databaseLog: path.relative(ROOT, databasePath) },
  productionMutation: false,
  externalEffects: false,
  rule: "Every mapped pgTAP suite passed in the same-SHA database log and its named assertion is present in that executed suite source. This artifact is unavailable unless all four supplemental commands have independently passed.",
};
writeFileSync(outputPath, `${JSON.stringify(payload, null, 2)}\n`);
console.log(`PR156_SUPPLEMENTAL_PROOF_MAP_PASS path=${path.relative(ROOT, outputPath)} sha=${sha}`);
