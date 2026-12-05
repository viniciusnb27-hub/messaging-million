import { existsSync, readFileSync, readdirSync } from "node:fs";
import path from "node:path";

const documentPath = "docs/45_CRUZEIRO_LIFE_READINESS_2026-09-22.md";
const migrationsDir = "supabase/migrations";
const operationsJobsMigration = "202609200005_operations_jobs.sql";
const universalBillingMigration = "202609200025_universal_billing_core.sql";
const evidencePaths = [
  "validation/final-cycle-verify-e2e-2026-09-22.json",
  "validation/cruzeiro-life-current-sha-local-certification-20260922.md",
  "validation/external-effects-static-audit-20260922.md",
  "validation/design-check.json",
  "validation/supabase-local-reconciliation-20260922.md",
  "validation/cruzeiro-life-backup-rollback-static-audit-20260922.md",
  "docs/41_CRUZEIRO_LIFE_HOMOLOGATION_READINESS.md",
  "docs/42_CRUZEIRO_LIFE_VPS_PILOT_RUNBOOK.md",
  "docs/44_CRUZEIRO_LIFE_MOCK_TO_OPERATIONAL.md",
  "docs/47_CRUZEIRO_LIFE_LANCAMENTO.md",
];

const requiredSections = [
  "## Demo e piloto FAKE certificados",
  "## Próximos passos locais seguros",
  "## Bloqueios para uso real",
  "## Decisão de prontidão",
  "## Atualização de 2026-10-18",
];

// Histórico do bloqueio de 22/09: continua no documento (nada é apagado), mas
// deixou de valer na base atual.
const historicalBlockerMarkers = [
  operationsJobsMigration,
  universalBillingMigration,
  "billing_schedules_touch_updated_at",
  "SQLSTATE 42710",
];

// Registro da correção: a 0025 passou a criar o cronograma universal como
// billing_agreement_schedules, e a billing_schedules funerária (0005) ficou igual.
const updateMarkers = [
  "billing_agreement_schedules",
  "billing_agreement_schedules_touch_updated_at",
  "202610170005_base_hardening.sql",
];

const failures = [];
for (const evidencePath of evidencePaths) {
  if (!existsSync(evidencePath)) failures.push(`Evidência ausente: ${evidencePath}`);
}

if (!existsSync(documentPath)) {
  failures.push(`Documento ausente: ${documentPath}`);
} else {
  const document = readFileSync(documentPath, "utf8");
  for (const section of requiredSections) {
    if (!document.includes(section)) failures.push(`Seção ausente: ${section}`);
  }
  for (const marker of historicalBlockerMarkers) {
    if (!document.includes(marker)) failures.push(`Histórico do bloqueio ausente: ${marker}`);
  }
  for (const marker of updateMarkers) {
    if (!document.includes(marker)) failures.push(`Registro da correção ausente: ${marker}`);
  }
  for (const evidencePath of evidencePaths) {
    if (!document.includes(`\`${evidencePath}\``)) {
      failures.push(`Referência ausente no documento: ${evidencePath}`);
    }
  }
}

/** Remove comentários de linha do SQL para não contar texto explicativo. */
function sqlWithoutComments(sql) {
  return sql
    .split("\n")
    .map((line) => line.replace(/--.*$/, ""))
    .join("\n");
}

function countMatches(text, pattern) {
  return [...text.matchAll(pattern)].length;
}

// Linhagem 005/025 corrigida: a tabela e o gatilho da mensalidade funerária
// nascem uma vez só (0005); a 0025 cria o cronograma universal com outro nome.
const lineage = { ok: false, migrations: 0 };
if (!existsSync(migrationsDir)) {
  failures.push(`Pasta de migrations ausente: ${migrationsDir}`);
} else {
  const migrationFiles = readdirSync(migrationsDir)
    .filter((file) => file.endsWith(".sql"))
    .sort();
  lineage.migrations = migrationFiles.length;
  const sqlByFile = new Map(
    migrationFiles.map((file) => [
      file,
      sqlWithoutComments(readFileSync(path.join(migrationsDir, file), "utf8")),
    ]),
  );
  const operationsJobs = sqlByFile.get(operationsJobsMigration);
  const universalBilling = sqlByFile.get(universalBillingMigration);
  const lineageFailures = [];

  if (operationsJobs === undefined) {
    lineageFailures.push(`Migration ausente: ${operationsJobsMigration}`);
  } else {
    if (
      !/create\s+table\s+(?:if\s+not\s+exists\s+)?public\.billing_schedules\s*\(/i.test(
        operationsJobs,
      )
    ) {
      lineageFailures.push(`${operationsJobsMigration} não cria public.billing_schedules.`);
    }
    if (!/create\s+trigger\s+billing_schedules_touch_updated_at\b/i.test(operationsJobs)) {
      lineageFailures.push(
        `${operationsJobsMigration} não cria billing_schedules_touch_updated_at.`,
      );
    }
  }

  if (universalBilling === undefined) {
    lineageFailures.push(`Migration ausente: ${universalBillingMigration}`);
  } else {
    if (
      !/create\s+table\s+(?:if\s+not\s+exists\s+)?public\.billing_agreement_schedules\s*\(/i.test(
        universalBilling,
      )
    ) {
      lineageFailures.push(
        `${universalBillingMigration} não cria public.billing_agreement_schedules.`,
      );
    }
    if (
      !/create\s+trigger\s+billing_agreement_schedules_touch_updated_at\b/i.test(universalBilling)
    ) {
      lineageFailures.push(
        `${universalBillingMigration} não cria billing_agreement_schedules_touch_updated_at.`,
      );
    }
    if (
      /create\s+table\s+(?:if\s+not\s+exists\s+)?public\.billing_schedules\s*\(/i.test(
        universalBilling,
      )
    ) {
      lineageFailures.push(`${universalBillingMigration} voltou a criar public.billing_schedules.`);
    }
  }

  let triggerCount = 0;
  for (const sql of sqlByFile.values()) {
    triggerCount += countMatches(sql, /create\s+trigger\s+billing_schedules_touch_updated_at\b/gi);
  }
  if (triggerCount !== 1) {
    lineageFailures.push(
      `billing_schedules_touch_updated_at é criado ${triggerCount} vez(es) nas migrations; o esperado é 1 (só na ${operationsJobsMigration}).`,
    );
  }

  lineage.ok = lineageFailures.length === 0;
  failures.push(...lineageFailures);
}

const finalCycle = JSON.parse(
  readFileSync("validation/final-cycle-verify-e2e-2026-09-22.json", "utf8"),
);
if (finalCycle.verify?.status !== "passed") failures.push("Recibo de verify não está aprovado.");
if (finalCycle.e2e?.status !== "passed") failures.push("Recibo E2E não está aprovado.");

const report = {
  check: "cruzeiro-life-readiness-static",
  document: documentPath,
  evidenceCount: evidencePaths.length,
  lineage005025: lineage,
  ok: failures.length === 0,
  failures,
};

console.log(JSON.stringify(report, null, 2));
if (!report.ok) process.exitCode = 1;
