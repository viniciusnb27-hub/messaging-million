import assert from "node:assert/strict";
import crypto from "node:crypto";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import nodeTest from "node:test";

// Every test spawns the helper synchronously (~6 s each), so CI splits this
// file across processes: EVA_TEST_SHARD=i/n registers only every n-th test.
const [shardIndex, shardCount] = (process.env.EVA_TEST_SHARD || "1/1").split("/").map(Number);
assert.ok(
  shardCount >= 1 && shardIndex >= 1 && shardIndex <= shardCount,
  "EVA_TEST_SHARD must be i/n",
);
let testOrdinal = 0;
function test(name, fn) {
  if (testOrdinal++ % shardCount === shardIndex - 1) nodeTest(name, fn);
}

const root = path.resolve(import.meta.dirname, "../..");
const helper = path.join(root, "scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs");

function invokeWithEnv(env, ...args) {
  return spawnSync(process.execPath, [helper, ...args], {
    cwd: root,
    encoding: "utf8",
    env: { ...process.env, EVA_PR156_RECONCILE_SOURCE_REF: "HEAD", ...env },
  });
}

function invoke(...args) {
  return invokeWithEnv({}, ...args);
}

function scopedSourceRef() {
  const index = path.join(os.tmpdir(), `eva-pr156-scope-index-${crypto.randomUUID()}`);
  const runGit = (args) => {
    const result = spawnSync("git", args, {
      cwd: root,
      encoding: "utf8",
      env: { ...process.env, GIT_INDEX_FILE: index },
    });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.trim();
  };
  try {
    runGit(["read-tree", "HEAD"]);
    runGit([
      "add",
      "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json",
      "docs/eden/specs/eva-trem-unico-release-20261028.json",
      "docs/eden/specs/eva-trem-41-release-20261028.json",
      "docs/eden/specs/eva-trem-42-release-20261028.json",
      "docs/eden/specs/eva-trem-43-release-20261028.json",
      "docs/eden/specs/eva-trem-44-release-20261028.json",
      "docs/eden/specs/eva-trem-45-release-20261029.json",
      "docs/eden/specs/eva-trem-47-release-20261029.json",
      "docs/eden/specs/eva-trem-48-release-20261029.json",
      "docs/eden/specs/eva-trem-49-release-20261029.json",
      "docs/eden/specs/eva-trem-50-release-20261029.json",
      "docs/eden/specs/eva-trem-51-release-20261029.json",
      "docs/eden/specs/eva-trem-52-release-20261029.json",
      "docs/eden/specs/eva-trem-53-release-20261030.json",
      "docs/eden/specs/eva-trem-54-release-20261030.json",
      "docs/eden/specs/eva-trem-cadastro-codigo-release-20261030.json",
      "docs/eden/specs/eva-trem-whatsapp-flutuante-release-20261031.json",
      "docs/eden/specs/eva-trem-rotulo-clinica-release-20261107.json",
      "docs/eden/specs/eva-trem-funil-site-release-20261031.json",
      "docs/eden/specs/eva-trem-gf-release-20261103.json",
      "docs/eden/specs/eva-trem-mobile-release-20261103.json",
      "docs/eden/specs/eva-trem-eva-release-20261104.json",
      "docs/eden/specs/eva-trem-portal-rotas-release-20261030.json",
      "docs/eden/specs/eva-trem-saude-mental-2-release-20261104.json",
      "docs/eden/specs/eva-trem-clinica-release-20261104.json",
      "docs/eden/specs/eva-trem-site-cadastro-release-20261030.json",
      "docs/eden/specs/eva-trem-meta-abas-release-20261105.json",
      "docs/eden/specs/eva-trem-dono-lead-release-20261105.json",
      "docs/eden/specs/eva-trem-dinheiro-release-20261105.json",
      "docs/eden/specs/eva-trem-voz-release-20261106.json",
      "docs/eden/specs/eva-trem-torre-release-20261107.json",
      "docs/eden/specs/eva-trem-vender-v1-release-20261111.json",
      "docs/eden/specs/eva-trem-vender-v1-telas-release-20261111.json",
      "docs/eden/specs/eva-trem-bancario-release-20261106.json",
      "docs/eden/specs/eva-trem-gateways-release-20261106.json",
      "docs/eden/specs/eva-trem-mobipedidos-release-20261106.json",
      "supabase/migrations/20261008191500_eva_crm_mobimedical_lead_archive_command.sql",
      "supabase/migrations/20260928180813_eva_patient_self_registration.sql",
      "supabase/migrations/20260930225524_eva_patient_registration_independent_otp_route.sql",
      "supabase/migrations/20261004013427_eva_patient_registration_dedicated_sender.sql",
      "supabase/migrations/20261007050310_eva_clinic_paid_access_priority.sql",
      "supabase/migrations/20261007053601_eva_patient_plan_checkout_dependents.sql",
      "supabase/migrations/20261015060000_eva_patient_principal_self_scope_resolution.sql",
      "supabase/migrations/20261015060100_salvy_provisioning_requests.sql",
      "supabase/migrations/20261015060200_eva_clinic_whatsapp_video_identity_confirmation.sql",
      "supabase/migrations/20261015060300_eva_academy_scoped_content_governance.sql",
      "supabase/migrations/20261015060400_eva_finance_weekly_sales_closures.sql",
      "supabase/migrations/20261015060500_crm_global_filters_and_franchise_scope.sql",
      "supabase/migrations/20261015060600_eva_sales_shadow_routing_evidence.sql",
      "supabase/migrations/20261015065849_eva_franchise_share_verified_basis_gate.sql",
      "supabase/migrations/20261016020000_eva_patient_principal_fingerprint_confirmed_flag.sql",
    ]);
    const tree = runGit(["write-tree"]);
    return runGit([
      "-c",
      "user.name=PR156 scope test",
      "-c",
      "user.email=pr156-scope-test@example.invalid",
      "commit-tree",
      tree,
      "-p",
      "HEAD",
      "-m",
      "temporary PR156 scoped reconciliation fixture",
    ]);
  } finally {
    fs.rmSync(index, { force: true });
  }
}

function createFetchedInventory(workspace) {
  const marker = JSON.parse(
    fs.readFileSync(path.join(workspace, ".eva-pr156-ephemeral-reconciliation.json"), "utf8"),
  );
  const audited = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/evidence/PR156-REMOTE-15-STATEMENTS-AUDITED-EXPORT-20260820.json"),
      "utf8",
    ),
  );
  const migrationDir = path.join(workspace, "remote-fetch", "supabase", "migrations");
  for (const version of marker.expectedRemoteVersions) {
    const historical = marker.expectedHistorical15.find((entry) => entry.version === version);
    const suffix = historical?.name || `remote_history_${version}`;
    const content = historical
      ? `${audited.rows.find((entry) => entry.version === version).statements.join(";\n")};\n`
      : `-- remote ${version}\nselect 1;\n`;
    fs.writeFileSync(path.join(migrationDir, `${version}_${suffix}.sql`), content);
  }
  return marker;
}

function createSeptemberAliasInventory(workspace, marker) {
  const migrationDir = path.join(workspace, "remote-fetch", "supabase", "migrations");
  const fixturePaths = [
    "tests/fixtures/pr156-september-remote-statements.json",
    "tests/fixtures/pr156-september21-remote-statements.json",
  ];
  const fixtureRows = fixturePaths.flatMap((relativePath) => {
    const fixture = JSON.parse(fs.readFileSync(path.join(root, relativePath), "utf8"));
    return fixture.rows || [];
  });
  const fixtureByVersion = new Map(fixtureRows.map((row) => [row.version, row]));
  for (const alias of marker.septemberRemoteAliases) {
    const candidate = marker.candidates.find((entry) => entry.version === alias.candidateVersion);
    assert.ok(candidate, `missing candidate fixture ${alias.candidateVersion}`);
    const fetched = fixtureByVersion.get(alias.remoteVersion);
    const content = fetched
      ? `${fetched.statements.join(";\n")};\n`
      : `${fs.readFileSync(path.join(root, candidate.file), "utf8")};\n`;
    fs.writeFileSync(
      path.join(migrationDir, `${alias.remoteVersion}_${alias.remoteName}.sql`),
      content,
    );
  }
}

function composedPendingCandidates(workspace, marker) {
  const manifest = JSON.parse(
    fs.readFileSync(path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json"), "utf8"),
  );
  const versions = new Set(manifest.pendingCandidateVersions);
  return marker.candidates.filter((candidate) => versions.has(candidate.version));
}

test("composes the exact verified partial remote prefix plus manifest-derived pending candidates", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    const prepared = invoke("prepare", "--workspace", workspace);
    assert.equal(prepared.status, 0, prepared.stderr);
    assert.match(prepared.stdout, /PR156_CANDIDATES_ALREADY_REMOTE=4/);
    const marker = createFetchedInventory(workspace);
    assert.equal(marker.domainScope, undefined);
    const pendingCount = marker.pendingCandidates.length;
    const composedCount = marker.expectedRemoteMigrationCount + pendingCount;
    assert.match(prepared.stdout, new RegExp(`PR156_CANDIDATES_PENDING_EXACT=${pendingCount}`));
    assert.equal(marker.expectedRemoteMigrationCount, 209);
    assert.deepEqual(marker.verifiedRemoteCandidatePrefix, [
      "20260817223000",
      "20260818073000",
      "20260818189900",
      "20260826203553",
    ]);
    // Reproduce deploy #169: these three reviewed files are older than the
    // fetched production tail and must be explicitly withheld rather than
    // coerced into the immutable ledger with `--include-all`.
    fs.writeFileSync(
      path.join(
        workspace,
        "remote-fetch",
        "supabase",
        "migrations",
        "20260831195000_remote_history_after_backfill_candidates.sql",
      ),
      "-- remote tail after dated local candidates\nselect 1;\n",
    );
    const composed = invoke("compose", "--workspace", workspace);
    assert.equal(composed.status, 0, composed.stderr);
    const deferredVersions = ["20260901025815", "20260901180014", "20260901192115"];
    const deferredCount = deferredVersions.length;
    const expectedComposedCount = composedCount + 1 - deferredCount;
    assert.match(composed.stdout, new RegExp(`COMPOSED_MIGRATIONS=${expectedComposedCount}`));
    assert.match(
      composed.stdout,
      new RegExp(`PR156_CANDIDATES_DEFERRED_REMOTE_BACKFILL=${deferredCount}`),
    );
    const inventory = fs.readdirSync(path.join(workspace, "reconciled", "supabase", "migrations"));
    assert.equal(inventory.length, expectedComposedCount);
    const composedManifest = JSON.parse(
      fs.readFileSync(path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(composedManifest.pendingPr156CandidateCount, pendingCount - deferredCount);
    assert.deepEqual(composedManifest.deferredRemoteBackfillCandidateVersions, deferredVersions);
    assert.equal(composedManifest.remoteTailVersion, "20260831195000");
    assert.equal(composedManifest.pendingCandidateVersions.includes("20260821000000"), false);
    assert.equal(composedManifest.pendingCandidateVersions.includes("20260822090000"), true);
    assert.equal(composedManifest.pendingCandidateVersions.includes("20260823213000"), true);
    assert.deepEqual(
      composedManifest.alreadyRemotePr156CandidateVersions,
      marker.verifiedRemoteCandidatePrefix,
    );
    for (const forbidden of marker.forbiddenW0) {
      assert.equal(composedManifest.pendingCandidateVersions.includes(forbidden), false);
      assert.equal(composedManifest.alreadyRemotePr156CandidateVersions.includes(forbidden), false);
    }
    const dryRun = invoke("print-dry-run", "--workspace", workspace);
    assert.equal(dryRun.status, 0, dryRun.stderr);
    assert.match(dryRun.stdout, /supabase db push --linked --dry-run/);
    assert.match(dryRun.stdout, /NON_DRY_RUN_DB_PUSH_FORBIDDEN=true/);
    const capturedDryRun = path.join(temporary, "captured-dry-run.log");
    fs.writeFileSync(
      capturedDryRun,
      composedManifest.pendingCandidateVersions
        .map((version) => `DRY RUN: Applying migration ${version}`)
        .join("\n") + "\n",
    );
    const verifiedDryRun = invoke(
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      capturedDryRun,
    );
    assert.equal(verifiedDryRun.status, 0, verifiedDryRun.stderr);
    assert.match(
      verifiedDryRun.stdout,
      new RegExp(`PENDING_PR156_CANDIDATES_EXACT=${pendingCount - deferredCount}`),
    );
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("scopes patient self-registration to its exact three candidates and rejects every extra dry-run version", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-scope-test-"));
  const workspace = path.join(temporary, "workspace");
  const sourceRef = scopedSourceRef();
  const scope = "patient_self_registration_20260928";
  try {
    const prepared = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "prepare",
      "--workspace",
      workspace,
    );
    assert.equal(prepared.status, 0, prepared.stderr);
    assert.match(prepared.stdout, /PR156_CANDIDATES_ALREADY_REMOTE=0/);
    const marker = createFetchedInventory(workspace);
    assert.equal(marker.domainScope, scope);
    assert.deepEqual(
      marker.candidates.map((candidate) => [candidate.domain, candidate.version]),
      [
        [scope, "20260928180813"],
        [scope, "20260930225524"],
        [scope, "20261004013427"],
      ],
    );
    assert.deepEqual(
      marker.pendingCandidates.map((candidate) => candidate.version),
      ["20260928180813", "20260930225524", "20261004013427"],
    );

    const composed = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "compose",
      "--workspace",
      workspace,
    );
    assert.equal(composed.status, 0, composed.stderr);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(manifest.domainScope, scope);
    assert.equal(manifest.totalPr156CandidateCount, 3);
    assert.deepEqual(manifest.pendingCandidateVersions, [
      "20260928180813",
      "20260930225524",
      "20261004013427",
    ]);

    const dryRun = path.join(temporary, "dry-run.log");
    fs.writeFileSync(
      dryRun,
      "Would apply migration 20260928180813\nWould apply migration 20260930225524\nWould apply migration 20261004013427\nWould apply migration 20260928180814\n",
    );
    const rejected = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      dryRun,
    );
    assert.equal(rejected.status, 2);
    assert.match(rejected.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_SET_MISMATCH/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("scopes MobiMedical CRM archive to its one exact migration", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-mobimedical-archive-scope-"));
  const workspace = path.join(temporary, "workspace");
  const sourceRef = scopedSourceRef();
  const scope = "mobimedical_crm_archive_20261008";
  try {
    const prepared = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "prepare",
      "--workspace",
      workspace,
    );
    assert.equal(prepared.status, 0, prepared.stderr);
    const marker = createFetchedInventory(workspace);
    assert.equal(marker.domainScope, scope);
    assert.deepEqual(
      marker.candidates.map((candidate) => [candidate.domain, candidate.version]),
      [[scope, "20261008191500"]],
    );

    const composed = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "compose",
      "--workspace",
      workspace,
    );
    assert.equal(composed.status, 0, composed.stderr);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(manifest.domainScope, scope);
    assert.deepEqual(manifest.pendingCandidateVersions, ["20261008191500"]);

    const dryRun = path.join(temporary, "dry-run.log");
    fs.writeFileSync(dryRun, "Would apply migration 20261008191500\n");
    const verified = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      dryRun,
    );
    assert.equal(verified.status, 0, verified.stderr);

    fs.writeFileSync(
      dryRun,
      "Would apply migration 20261008191500\nWould apply migration 20261008191501\n",
    );
    const rejected = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      dryRun,
    );
    assert.equal(rejected.status, 2);
    assert.match(rejected.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_SET_MISMATCH/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("scopes patient self-binding review to its one exact migration", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-patient-self-scope-"));
  const workspace = path.join(temporary, "workspace");
  const sourceRef = scopedSourceRef();
  const scope = "patient_principal_self_scope_20261015";
  const version = "20261015060000";
  try {
    const prepared = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "prepare",
      "--workspace",
      workspace,
    );
    assert.equal(prepared.status, 0, prepared.stderr);
    const marker = createFetchedInventory(workspace);
    assert.equal(marker.domainScope, scope);
    assert.deepEqual(
      marker.candidates.map((candidate) => [candidate.domain, candidate.version]),
      [[scope, version]],
    );
    assert.deepEqual(
      marker.pendingCandidates.map((candidate) => candidate.version),
      [version],
    );

    const composed = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "compose",
      "--workspace",
      workspace,
    );
    assert.equal(composed.status, 0, composed.stderr);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(manifest.domainScope, scope);
    assert.equal(manifest.totalPr156CandidateCount, 1);
    assert.deepEqual(manifest.pendingCandidateVersions, [version]);

    const dryRun = path.join(temporary, "dry-run.log");
    fs.writeFileSync(dryRun, `Would apply migration ${version}\n`);
    const verified = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      dryRun,
    );
    assert.equal(verified.status, 0, verified.stderr);

    fs.writeFileSync(
      dryRun,
      `Would apply migration ${version}\nWould apply migration 20261015060001\n`,
    );
    const rejected = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      dryRun,
    );
    assert.equal(rejected.status, 2);
    assert.match(rejected.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_SET_MISMATCH/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

function assertExactReleaseScope(scope, versions, domains = versions.map(() => scope)) {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), `eva-pr156-${scope}-`));
  const workspace = path.join(temporary, "workspace");
  const sourceRef = scopedSourceRef();
  try {
    const prepared = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "prepare",
      "--workspace",
      workspace,
    );
    assert.equal(prepared.status, 0, prepared.stderr);
    const marker = createFetchedInventory(workspace);
    assert.equal(marker.domainScope, scope);
    assert.deepEqual(
      marker.candidates.map((candidate) => [candidate.domain, candidate.version]),
      versions.map((version, index) => [domains[index], version]),
    );
    assert.deepEqual(
      marker.pendingCandidates.map((candidate) => candidate.version),
      versions,
    );

    const composed = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "compose",
      "--workspace",
      workspace,
    );
    assert.equal(composed.status, 0, composed.stderr);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(manifest.domainScope, scope);
    assert.equal(manifest.totalPr156CandidateCount, versions.length);
    assert.deepEqual(manifest.pendingCandidateVersions, versions);

    const dryRun = path.join(temporary, "dry-run.log");
    const wouldApply = versions.map((version) => `Would apply migration ${version}\n`).join("");
    fs.writeFileSync(dryRun, wouldApply);
    const verified = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      dryRun,
    );
    assert.equal(verified.status, 0, verified.stderr);

    fs.writeFileSync(dryRun, `${wouldApply}Would apply migration 20261016020001\n`);
    const rejected = invokeWithEnv(
      {
        EVA_PR156_RECONCILE_SOURCE_REF: sourceRef,
        EVA_PR156_RECONCILE_DOMAIN_SCOPE: scope,
      },
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      dryRun,
    );
    assert.equal(rejected.status, 2);
    assert.match(rejected.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_SET_MISMATCH/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
}

test("scopes the EVA MVP consolidation release to its eight exact forward migrations", () => {
  assertExactReleaseScope("eva_mvp_consolidation_20261016", [
    "20261015060100",
    "20261015060200",
    "20261015060300",
    "20261015060400",
    "20261015060500",
    "20261015060600",
    "20261015065849",
    "20261016020000",
  ]);
});

test("scopes EVA release 2 to its two exact forward migrations", () => {
  assertExactReleaseScope("eva_release2_20261016", ["20261017000000", "20261017000100"]);
});

test("scopes EVA portal Empresa 1-4 vidas to its one exact forward migration", () => {
  assertExactReleaseScope("eva_portal_empresa_20261017", ["20261017120000"]);
});

test("scopes the patient account PIN login release to its one exact migration", () => {
  assertExactReleaseScope("patient_account_pin_20261018", ["20261018010000"]);
});

test("scopes the patient contract fidelity and Terms of Use release to its three exact migrations", () => {
  assertExactReleaseScope("patient_contract_terms_20261019", [
    "20261019140000",
    "20261019140100",
    "20261019140200",
  ]);
});

test("scopes the patient contract Asaas provider steps release to its one exact migration", () => {
  assertExactReleaseScope("patient_contract_asaas_20261019", ["20261019160000"]);
});

test("scopes the patient registration CPF-in-use release to its one exact migration", () => {
  assertExactReleaseScope("patient_registration_cpf_in_use_20261019", ["20261019180000"]);
});

test("scopes the contract fine without seller commission release to its one exact migration", () => {
  assertExactReleaseScope("eva_contract_fine_no_commission_20261019", ["20261019200000"]);
});

test("scopes the scale indexes (escala 60 mil) release to its one exact migration", () => {
  assertExactReleaseScope("eva_escala_indices_20261019", ["20261020010000"]);
});

test("scopes the RLS cost (escala 60 mil) release to its one exact migration", () => {
  assertExactReleaseScope("eva_escala_rls_20261019", ["20261020010100"]);
});

test("scopes the collaborator telemedicine benefit release to its one exact migration", () => {
  assertExactReleaseScope("eva_collaborator_benefit_20261019", ["20261019210000"]);
});

test("scopes the CRM conversation company scope release to its one exact migration", () => {
  assertExactReleaseScope("eva_crm_conversa_empresa_20261020", ["20261019230000"]);
});

test("scopes the patient post-paid lives clinical access release to its one exact migration", () => {
  assertExactReleaseScope("patient_postpaid_lives_20261019", ["20261019170000"]);
});

test("scopes the patient Privacy Policy final version release to its one exact migration", () => {
  assertExactReleaseScope("patient_privacy_policy_v2_20261019", ["20261019190000"]);
});

test("scopes the test data cleanup release to its one exact migration", () => {
  assertExactReleaseScope("eva_limpeza_dados_teste_20261019", ["20261019220000"]);
});

test("scopes the duplicate index cleanup release to its one exact migration", () => {
  assertExactReleaseScope("eva_bancos_indices_20261020", ["20261020200000"]);
});

test("scopes the finance activation read-only grant release to its one exact migration", () => {
  assertExactReleaseScope("eva_finance_activation_grant_20261020", ["20261020200100"]);
});

test("scopes the inbound reset cutoff release to its one exact migration", () => {
  assertExactReleaseScope("eva_inbound_reset_cutoff_20261020", ["20261020210000"]);
});

test("scopes the authenticated permissions release to its one exact migration", () => {
  assertExactReleaseScope("eva_permissoes_authenticated_20261020", ["20261020240000"]);
});

test("scopes the Asaas sandbox payment link release to its one exact migration", () => {
  assertExactReleaseScope("eva_finance_asaas_sandbox_20261022", ["20261023142300"]);
});

test("scopes the C-Level self-confirm release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_clevel_self_confirm_20261023", ["20261023120000"]);
});

test("scopes the single release train to the forward migrations of its member domains", () => {
  const train = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-trem-unico-release-20261023.json"),
      "utf8",
    ),
  ).domains.eva_trem_unico_20261023;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_unico_20261023",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("scopes Trem 40 to its nine forward migrations and excludes the #983 migration", () => {
  const train = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-trem-unico-release-20261028.json"),
      "utf8",
    ),
  ).domains.eva_trem_unico_20261028;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  assert.equal(train.migrationsPrefix.length, 9);
  assert.equal(train.migrationsPrefix.includes("20261031120900"), false);
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_unico_20261028",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("scopes Trem 41 to its four forward migrations after Trem 40", () => {
  const train = JSON.parse(
    fs.readFileSync(path.join(root, "docs/eden/specs/eva-trem-41-release-20261028.json"), "utf8"),
  ).domains.eva_trem_41_20261028;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  assert.equal(train.migrationsPrefix.length, 4);
  assert.equal(
    train.migrationsPrefix.every((version) => version.startsWith("2026103114")),
    true,
  );
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_41_20261028",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("scopes Trem 42 to its forward migrations inside 20261031150000-150499", () => {
  const train = JSON.parse(
    fs.readFileSync(path.join(root, "docs/eden/specs/eva-trem-42-release-20261028.json"), "utf8"),
  ).domains.eva_trem_42_20261028;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  assert.ok(train.migrationsPrefix.length >= 2);
  assert.equal(
    train.migrationsPrefix.every(
      (version) => version >= "20261031150000" && version <= "20261031150499",
    ),
    true,
  );
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_42_20261028",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("scopes Trem 43 to its forward migrations (initially none) inside 20261031160000-160499", () => {
  const train = JSON.parse(
    fs.readFileSync(path.join(root, "docs/eden/specs/eva-trem-43-release-20261028.json"), "utf8"),
  ).domains.eva_trem_43_20261028;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  assert.equal(
    train.migrationsPrefix.every(
      (version) => version >= "20261031160000" && version <= "20261031160499",
    ),
    true,
  );
  // Scope starts empty: the reconciler requires >=1 migration, so there is nothing to run until
  // the 43-N fronts add theirs (then this exercises the same exact-scope check as Trem 42).
  if (train.migrationsPrefix.length === 0) return;
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_43_20261028",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("scopes Trem 44 to its forward migrations (initially none) inside 20261031170000-219999", () => {
  const train = JSON.parse(
    fs.readFileSync(path.join(root, "docs/eden/specs/eva-trem-44-release-20261028.json"), "utf8"),
  ).domains.eva_trem_44_20261028;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  assert.equal(
    train.migrationsPrefix.every(
      (version) => version >= "20261031170000" && version <= "20261031219999",
    ),
    true,
  );
  // Scope starts empty: the reconciler requires >=1 migration, so there is nothing to run until
  // the 44-N fronts add theirs (then this exercises the same exact-scope check as Trem 42).
  if (train.migrationsPrefix.length === 0) return;
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_44_20261028",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("scopes Trem 45 to its forward migrations inside 20261031220000-219999", () => {
  const train = JSON.parse(
    fs.readFileSync(path.join(root, "docs/eden/specs/eva-trem-45-release-20261029.json"), "utf8"),
  ).domains.eva_trem_45_20261029;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  assert.equal(
    train.migrationsPrefix.every(
      (version) => version >= "20261031220000" && version <= "20261031229999",
    ),
    true,
  );
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_45_20261029",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("scopes Trem 47 to its forward migrations inside 20261031230000-239999", () => {
  const train = JSON.parse(
    fs.readFileSync(path.join(root, "docs/eden/specs/eva-trem-47-release-20261029.json"), "utf8"),
  ).domains.eva_trem_47_20261029;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  assert.equal(
    train.migrationsPrefix.every(
      (version) => version >= "20261031230000" && version <= "20261031239999",
    ),
    true,
  );
  // Scope starts empty: the reconciler requires >=1 migration, so there is nothing to run until
  // the F1-F6 fronts add theirs (then this exercises the same exact-scope check as Trem 45).
  if (train.migrationsPrefix.length === 0) return;
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_47_20261029",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("Trem 48 é forward-fix sem migrations: escopo vazio de migrations", () => {
  const train = JSON.parse(
    fs.readFileSync(path.join(root, "docs/eden/specs/eva-trem-48-release-20261029.json"), "utf8"),
  ).domains.eva_trem_48_20261029;
  assert.deepEqual(train.migrationsPrefix, []);
  assert.deepEqual(train.migrations, []);
});

test("scopes Trem 49 to its forward migrations inside 20261031240000-249999", () => {
  const train = JSON.parse(
    fs.readFileSync(path.join(root, "docs/eden/specs/eva-trem-49-release-20261029.json"), "utf8"),
  ).domains.eva_trem_49_20261029;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  assert.equal(
    train.migrationsPrefix.every(
      (version) => version >= "20261031240000" && version <= "20261031249999",
    ),
    true,
  );
  if (train.migrationsPrefix.length === 0) return;
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_49_20261029",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("scopes Trem 50 to its forward migrations inside 20261031240000-250999", () => {
  const train = JSON.parse(
    fs.readFileSync(path.join(root, "docs/eden/specs/eva-trem-50-release-20261029.json"), "utf8"),
  ).domains.eva_trem_50_20261029;
  const backend = JSON.parse(
    fs.readFileSync(
      path.join(root, "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
      "utf8",
    ),
  );
  assert.equal(
    train.migrationsPrefix.every(
      (version) => version >= "20261031240000" && version <= "20261031250999",
    ),
    true,
  );
  if (train.migrationsPrefix.length === 0) return;
  const domainOf = new Map(
    train.memberDomains.flatMap((domain) =>
      backend.domains[domain].migrationsPrefix.map((version) => [version, domain]),
    ),
  );
  assertExactReleaseScope(
    "eva_trem_50_20261029",
    train.migrationsPrefix,
    train.migrationsPrefix.map((version) => domainOf.get(version)),
  );
});

test("scopes the second release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_2_20261023",
    ["20261023170000", "20261023170100", "20261023180000"],
    [
      "eva_academy_trilhas_progresso_20261023",
      "eva_academy_produto_20261023",
      "eva_auditoria_banco_hardening_20261023",
    ],
  );
});

test("scopes the third release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_3_20261023",
    ["20261023200000", "20261024050000"],
    ["eva_mobimedical_capacidade_portal_20261023", "eva_roteador_otp_failover_20261024"],
  );
});

test("scopes the fourth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_4_20261024",
    [
      "20261024200000",
      "20261024200100",
      "20261024200200",
      "20261024220000",
      "20261024220100",
      "20261024220200",
      "20261024220300",
      "20261024250000",
    ],
    [
      "eva_first_access_lead_by_phone_20261024",
      "eva_first_access_lead_by_phone_20261024",
      "eva_first_access_lead_by_phone_20261024",
      "eva_patient_plan_renewal_coverage_20261024",
      "eva_finance_sao_paulo_today_20261024",
      "eva_asaas_customer_links_20261024",
      "eva_patient_plan_retry_due_date_20261024",
      "eva_pentest_grants_rls_20261024",
    ],
  );
});

test("scopes the fifth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_5_20261024",
    ["20261024260000", "20261024260100", "20261024260200", "20261024260300"],
    [
      "eva_whatsapp_frente4_20261024",
      "eva_whatsapp_frente4_20261024",
      "eva_whatsapp_frente4_20261024",
      "eva_whatsapp_frente4_20261024",
    ],
  );
});

test("scopes the eighth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_8_20261024",
    ["20261024270000", "20261024270100", "20261024270200"],
    [
      "eva_banco_escala_polling_portal_20261024",
      "eva_finance_asaas_reconciliation_20261024",
      "eva_clinic_courtesy_20261024",
    ],
  );
});

test("scopes the ninth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_9_20261024",
    [
      "20261024270300",
      "20261024270400",
      "20261024270500",
      "20261024270600",
      "20261024270700",
      "20261024270800",
      "20261024270900",
      "20261025100000",
      "20261025100100",
      "20261025100200",
      "20261025120100",
      "20261025130000",
      "20261025150000",
      "20261025170000",
      "20261025180000",
    ],
    [
      "eva_clinic_lsx_patient_import_20261024",
      "eva_campaign_launch_control_20261024",
      "eva_patient_plan_upgrade_prorata_20261024",
      "eva_patient_plan_annual_20261024",
      "patient_registration_refusal_reason_20261024",
      "eva_saude_sistema_falhas_20261024",
      "eva_saude_sistema_falhas_20261024",
      "eva_frente1_historico_resultado_20261025",
      "eva_frente1_historico_resultado_20261025",
      "eva_frente1_historico_resultado_20261025",
      "eva_chip_router_otp_conversa_20261025",
      "eva_customer_ficha360_20261025",
      "eva_billing_dunning_retention_20261025",
      "eva_cockpit_snapshot_20261025",
      "eva_frente9_analise_semanal_20261025",
    ],
  );
});

test("scopes the tenth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_10_20261025",
    ["20261025190000", "20261025190100", "20261025190200", "20261025190300", "20261025190400"],
    [
      "eva_llm_economia_tokens_20261025",
      "eva_chip_pool_reserva_mobimedical_20261025",
      "eva_chip_router_retoma_respostas_20261025",
      "eva_chip_pool_por_produto_20261025",
      "eva_followup_engine_20261025",
    ],
  );
});

test("scopes the LSX patient profile mirror train to its one exact migration", () => {
  assertExactReleaseScope(
    "eva_trem_lsx_cadastro_20261025",
    ["20261025200000"],
    ["eva_clinic_lsx_cadastro_espelho_20261025"],
  );
});

test("scopes the LSX patient phone mirror fix train to its one exact migration", () => {
  assertExactReleaseScope(
    "eva_trem_lsx_telefone_20261025",
    ["20261025210000"],
    ["eva_clinic_lsx_cadastro_telefone_paciente_20261025"],
  );
});

test("scopes the eleventh release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_11_20261025",
    [
      "20261025220000",
      "20261025230000",
      "20261025240000",
      "20261025240100",
      "20261025240200",
      "20261026110000",
      "20261026120000",
      "20261026160000",
      "20261026170000",
    ],
    [
      "eva_clinic_cortesia_seguranca_20261025",
      "eva_finance_asaas_reconciliation_policies_20261025",
      "eva_cockpit_signups_fix_20261025",
      "eva_followup_candidates_finished_touch_20261025",
      "eva_whatsapp_destination_sem_campanha_20261025",
      "eva_flags_diretoria_mobimedical_20261026",
      "eva_g3_financeiro_diretoria_20261026",
      "eva_finance_asaas_overdue_deleted_20261026",
      "eva_finance_dre_imposto_20261026",
    ],
  );
});

test("scopes the twelfth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_12_20261025",
    [
      "20261026190000",
      "20261026190100",
      "20261026190200",
      "20261026190300",
      "20261026190400",
      "20261026190500",
      "20261026190600",
      "20261026190700",
    ],
    [
      "eva_crm_vendedor_g4_20261026",
      "eva_crm_vendedor_g4_20261026",
      "eva_crm_vendedor_g4_20261026",
      "eva_crm_vendedor_g4_20261026",
      "eva_crm_vendedor_g4_20261026",
      "eva_whatsapp_entrada_g5_20261026",
      "eva_whatsapp_entrada_g5_20261026",
      "eva_whatsapp_entrada_g5_20261026",
    ],
  );
});

test("scopes the patient plan dependent swap release to its one exact migration", () => {
  assertExactReleaseScope("eva_patient_plan_dependent_remove_20261023", ["20261023142400"]);
});

test("scopes the consolidated C-Level BI release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_clevel_bi_20261021", ["20261023145000"]);
});

test("scopes the MobiMedical sales release to its exact forward migrations", () => {
  assertExactReleaseScope("eva_venda_mobimedical_20261022", [
    "20261023110000",
    "20261023110100",
    "20261023110200",
    "20261023110300",
    "20261023110400",
    "20261023110500",
    "20261023110600",
    "20261023110700",
    "20261023110800",
  ]);
});

test("scopes the patient plan scope lead reuse release to its one exact migration", () => {
  assertExactReleaseScope("eva_patient_plan_scope_reuse_lead_20261019", ["20261019230050"]);
});

test("scopes the patient plan change request release to its one exact migration", () => {
  assertExactReleaseScope("eva_patient_plan_change_20261023", ["20261023142000"]);
});

test("scopes the patient plan family extra person release to its one exact migration", () => {
  assertExactReleaseScope("eva_patient_plan_family_extra_20261023", ["20261023142100"]);
});

test("scopes the Salvy private RPC release to its exact migration", () => {
  assertExactReleaseScope("eva_salvy_private_rpc_20261020", ["20261020230000"]);
});

test("scopes the finance contract scope trigger fix release to its one exact migration", () => {
  assertExactReleaseScope("eva_finance_contract_scope_trigger_fix_20261022", ["20261023142200"]);
});

test("scopes the chip integrations private RPC release to its exact migration", () => {
  assertExactReleaseScope("eva_chip_integracoes_private_rpc_20261020", ["20261020230100"]);
});

test("scopes the remaining private RPC release to its exact migration", () => {
  assertExactReleaseScope("eva_demais_private_rpc_20261020", ["20261020230200"]);
});

test("scopes the LSX sync retry release to its exact migration", () => {
  assertExactReleaseScope("eva_lsx_sync_retry_20261020", ["20261019230300"]);
});

test("scopes the post-paid billing fixes release to its exact migration", () => {
  assertExactReleaseScope("eva_pospago_cobranca_20261020", ["20261019230200"]);
});

test("scopes the finance Sao Paulo dates release to its exact migration", () => {
  assertExactReleaseScope("eva_financeiro_datas_sp_20261020", ["20261019230100"]);
});

test("scopes the cancellation charges release to its exact migration", () => {
  assertExactReleaseScope("eva_cancelamento_cobranca_20261020", ["20261019230400"]);
});

test("scopes the seller proposal release to its two exact migrations", () => {
  assertExactReleaseScope("eva_vendedor_proposta_20261019", ["20261019130000", "20261019130100"]);
});

test("scopes the Supabase hardening release to its three exact migrations", () => {
  assertExactReleaseScope("eva_hardening_supabase_20261020", [
    "20261020100000",
    "20261020100100",
    "20261020100200",
  ]);
});

test("scopes the patient Privacy Policy acceptance release to its one exact migration", () => {
  assertExactReleaseScope("patient_privacy_policy_20261017", ["20261017130000"]);
});

test("scopes the executive BI per-unit results release to its one exact migration", () => {
  assertExactReleaseScope("executive_bi_unit_results_20261018", ["20261019150000"]);
});

test("scopes the franchise sales readiness release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_franquia_vendas_20261018", ["20261019130200"]);
});

test("scopes the Salvy UAZAPI activation release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_salvy_uazapi_20261016", ["20261018000000"]);
});

test("scopes the dispatch capacity release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_dispatch_capacity_20261020", ["20261020000300"]);
});

test("scopes the warm-up engine release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_warmup_engine_20261020", ["20261020000200"]);
});

test("scopes the Automind warm-up release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_automind_warmup_20261020", ["20261020220000"]);
});

test("scopes the chip health release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_chip_health_20261020", ["20261020000100"]);
});

test("scopes the handoff B2B release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_handoff_b2b_20261020", ["20261020000400"]);
});

test("scopes the chip pipeline release to its one exact forward migration", () => {
  assertExactReleaseScope("eva_chip_pipeline_20261020", ["20261020000000"]);
});

test("scopes the patient PA session recovery release to its one exact forward migration", () => {
  assertExactReleaseScope("patient_pa_session_recovery_20261019", ["20261019120000"]);
});

test("accepts only the exact named forward-only remote equivalent for a candidate", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const acceptedWorkspace = path.join(temporary, "accepted-workspace");
  const rejectedWorkspace = path.join(temporary, "rejected-workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", acceptedWorkspace).status, 0);
    const acceptedMarker = createFetchedInventory(acceptedWorkspace);
    const remoteEquivalents = Object.entries(acceptedMarker.remoteEquivalentCandidates);
    const [candidateVersion, [remoteVersion]] = remoteEquivalents[0];
    const acceptedMigrationDir = path.join(
      acceptedWorkspace,
      "remote-fetch",
      "supabase",
      "migrations",
    );
    for (const [, [equivalentVersion, equivalentName]] of remoteEquivalents) {
      fs.writeFileSync(
        path.join(acceptedMigrationDir, `${equivalentVersion}_${equivalentName}.sql`),
        "-- forward-only remote equivalent\nselect 1;\n",
      );
    }
    for (const candidate of acceptedMarker.pendingCandidates) {
      if (acceptedMarker.remoteEquivalentCandidates[candidate.version]) continue;
      fs.copyFileSync(
        path.join(root, candidate.file),
        path.join(acceptedMigrationDir, path.basename(candidate.file)),
      );
    }
    const accepted = invoke("compose", "--workspace", acceptedWorkspace);
    assert.equal(accepted.status, 0, accepted.stderr);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(acceptedWorkspace, "reconciled", "COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(manifest.alreadyRemotePr156CandidateEquivalents[candidateVersion], remoteVersion);
    assert.equal(manifest.pendingCandidateVersions.includes(candidateVersion), false);
    assert.equal(
      Object.keys(manifest.alreadyRemotePr156CandidateEquivalents).length,
      remoteEquivalents.length,
    );
    assert.equal(manifest.pendingPr156CandidateCount, 0);
    const zeroPendingDryRun = path.join(temporary, "zero-pending-dry-run.log");
    fs.writeFileSync(
      zeroPendingDryRun,
      [
        "DRY RUN: migrations will *not* be pushed to the database.",
        "Initialising login role...",
        "Connecting to remote database...",
        "Remote database is up to date.",
      ].join("\n") + "\n",
    );
    const zeroPendingVerified = invoke(
      "verify-dry-run",
      "--workspace",
      acceptedWorkspace,
      "--output",
      zeroPendingDryRun,
    );
    assert.equal(zeroPendingVerified.status, 0, zeroPendingVerified.stderr);
    assert.match(zeroPendingVerified.stdout, /PENDING_PR156_CANDIDATES_EXACT=0/);

    fs.writeFileSync(zeroPendingDryRun, "DRY RUN completed without a bounded result.\n");
    const ambiguousZeroPending = invoke(
      "verify-dry-run",
      "--workspace",
      acceptedWorkspace,
      "--output",
      zeroPendingDryRun,
    );
    assert.equal(ambiguousZeroPending.status, 2);
    assert.match(
      ambiguousZeroPending.stderr,
      /NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_VERSIONS_UNPARSEABLE/,
    );

    assert.equal(invoke("prepare", "--workspace", rejectedWorkspace).status, 0);
    createFetchedInventory(rejectedWorkspace);
    const rejectedMigrationDir = path.join(
      rejectedWorkspace,
      "remote-fetch",
      "supabase",
      "migrations",
    );
    fs.writeFileSync(
      path.join(rejectedMigrationDir, `${remoteVersion}_wrong_name.sql`),
      "-- wrong remote migration identity\nselect 1;\n",
    );
    const rejected = invoke("compose", "--workspace", rejectedWorkspace);
    assert.equal(rejected.status, 2);
    assert.match(rejected.stderr, /NO_GO_PR156_RECONCILE_REMOTE_EQUIVALENT_FILENAME_MISMATCH/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("fails closed unless the captured dry-run names exactly the manifest-derived pending candidates", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    assert.equal(invoke("compose", "--workspace", workspace).status, 0);
    const capturedDryRun = path.join(temporary, "captured-dry-run.log");
    const incomplete = marker.pendingCandidates
      .slice(0, -1)
      .map((candidate) => `Would apply migration ${candidate.version}`);
    incomplete.push("Would apply migration 20269999999999");
    fs.writeFileSync(capturedDryRun, `${incomplete.join("\n")}\n`);
    const result = invoke("verify-dry-run", "--workspace", workspace, "--output", capturedDryRun);
    assert.equal(result.status, 2);
    assert.match(result.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_SET_MISMATCH/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("rejects a truncated workspace marker even when its remaining counts are internally consistent", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const markerPath = path.join(workspace, ".eva-pr156-ephemeral-reconciliation.json");
    const marker = JSON.parse(fs.readFileSync(markerPath, "utf8"));
    marker.candidates = marker.candidates.slice(0, 4);
    marker.pendingCandidates = [];
    fs.writeFileSync(markerPath, `${JSON.stringify(marker, null, 2)}\n`);

    const result = invoke("compose", "--workspace", workspace);
    assert.equal(result.status, 2);
    assert.match(result.stderr, /NO_GO_PR156_RECONCILE_WORKSPACE_CANONICAL_MANIFEST_MISMATCH/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("rejects remote candidate content or audited catalog drift", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    createFetchedInventory(workspace);
    const migrationDir = path.join(workspace, "remote-fetch", "supabase", "migrations");
    const actualPrefixFile = fs
      .readdirSync(migrationDir)
      .find((entry) => entry.startsWith("20260818189900_"));
    assert.ok(actualPrefixFile);
    fs.renameSync(
      path.join(migrationDir, actualPrefixFile),
      path.join(migrationDir, "20260818190000_unverified_partial_candidate.sql"),
    );

    const result = invoke("compose", "--workspace", workspace);
    assert.equal(result.status, 2);
    assert.match(result.stderr, /NO_GO_PR156_RECONCILE_REMOTE_CATALOG_AUDITED_SET_MISSING/);
    assert.match(result.stderr, /20260818189900/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("accepts SGR-colored exact migration lines but rejects wrong, unexpected, and hidden control text", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    assert.equal(invoke("compose", "--workspace", workspace).status, 0);
    const pendingCandidates = composedPendingCandidates(workspace, marker);
    const capturedDryRun = path.join(temporary, "captured-dry-run.log");
    const genuineColored = pendingCandidates
      .map(
        (candidate) => `Applying migration \u001b[1;32m${candidate.version}_reviewed.sql\u001b[0m`,
      )
      .join("\n");
    fs.writeFileSync(capturedDryRun, `${genuineColored}\n`);
    const accepted = invoke("verify-dry-run", "--workspace", workspace, "--output", capturedDryRun);
    assert.equal(accepted.status, 0, accepted.stderr);

    const wrongVersion = pendingCandidates.map((candidate) => candidate.version);
    wrongVersion[0] = "20269999999999";
    fs.writeFileSync(
      capturedDryRun,
      wrongVersion.map((version) => `Would apply migration ${version}`).join("\n") + "\n",
    );
    const wrong = invoke("verify-dry-run", "--workspace", workspace, "--output", capturedDryRun);
    assert.equal(wrong.status, 2);
    assert.match(wrong.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_SET_MISMATCH/);

    fs.writeFileSync(
      capturedDryRun,
      pendingCandidates
        .map((candidate) => `Would apply migration ${candidate.version}`)
        .concat("Would apply migration 20269999999998")
        .join("\n") + "\n",
    );
    const unexpected = invoke(
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      capturedDryRun,
    );
    assert.equal(unexpected.status, 2);
    assert.match(unexpected.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_PENDING_SET_MISMATCH/);

    fs.writeFileSync(
      capturedDryRun,
      pendingCandidates
        .map(
          (candidate, index) =>
            `Would apply migration ${index === 0 ? "\u001b[?25l" : ""}${candidate.version}`,
        )
        .join("\n") + "\n",
    );
    const hidden = invoke("verify-dry-run", "--workspace", workspace, "--output", capturedDryRun);
    assert.equal(hidden.status, 2);
    assert.match(hidden.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_UNSUPPORTED_ANSI_ESCAPE_SEQUENCE/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("parses only the bounded native Supabase dry-run migration section", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    assert.equal(invoke("compose", "--workspace", workspace).status, 0);
    const pendingCandidates = composedPendingCandidates(workspace, marker);
    const capturedDryRun = path.join(temporary, "captured-native-dry-run.log");
    const nativeSection = pendingCandidates
      .map(
        (candidate) =>
          ` • \u001b[1;32m${candidate.version}_${path.basename(candidate.file).slice(15)}\u001b[0m`,
      )
      .join("\n");
    fs.writeFileSync(
      capturedDryRun,
      [
        "Applying migration 20269999999999_not_evidence.sql",
        "Would push these migrations:",
        nativeSection,
        "Finished supabase db push.",
        "Would apply migration 20269999999998_not_evidence.sql",
      ].join("\n") + "\n",
    );
    const accepted = invoke("verify-dry-run", "--workspace", workspace, "--output", capturedDryRun);
    assert.equal(accepted.status, 0, accepted.stderr);
    assert.match(
      accepted.stdout,
      new RegExp(`PENDING_PR156_CANDIDATES_EXACT=${pendingCandidates.length}`),
    );

    fs.writeFileSync(
      capturedDryRun,
      ["Would push these migrations:", nativeSection].join("\n") + "\n",
    );
    const unterminated = invoke(
      "verify-dry-run",
      "--workspace",
      workspace,
      "--output",
      capturedDryRun,
    );
    assert.equal(unterminated.status, 2);
    assert.match(unterminated.stderr, /NO_GO_PR156_RECONCILE_DRY_RUN_SECTION_UNTERMINATED/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("requires a post-apply dry-run with no remaining pending migration", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    assert.equal(invoke("compose", "--workspace", workspace).status, 0);
    const postApply = path.join(temporary, "post-apply.log");
    fs.writeFileSync(postApply, `Would apply migration ${marker.pendingCandidates[0].version}\n`);
    const pending = invoke("verify-applied", "--workspace", workspace, "--output", postApply);
    assert.equal(pending.status, 2);
    assert.match(pending.stderr, /NO_GO_PR156_RECONCILE_POST_APPLY_PENDING_MIGRATIONS/);
    fs.writeFileSync(postApply, "Remote database is up to date.\n");
    const clean = invoke("verify-applied", "--workspace", workspace, "--output", postApply);
    assert.equal(clean.status, 0, clean.stderr);
    assert.match(clean.stdout, /PR156_LINKED_POST_APPLY_ZERO_PENDING_VERIFIED/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("fails closed when the fetched catalog has the right count but a wrong version", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    const migrationDir = path.join(workspace, "remote-fetch", "supabase", "migrations");
    const removed = marker.expectedRemoteVersions.find((version) => version === "20260713235017");
    assert.ok(removed);
    const file = fs.readdirSync(migrationDir).find((entry) => entry.startsWith(`${removed}_`));
    fs.renameSync(
      path.join(migrationDir, file),
      path.join(migrationDir, "20269999999998_wrong_catalog_version.sql"),
    );
    const result = invoke("compose", "--workspace", workspace);
    assert.equal(result.status, 2);
    assert.match(result.stderr, /NO_GO_PR156_RECONCILE_REMOTE_CATALOG_AUDITED_SET_MISSING/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("fails closed when fetched history is not the exact verified 209-version catalog", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const result = invoke("compose", "--workspace", workspace);
    assert.equal(result.status, 2);
    assert.match(result.stderr, /NO_GO_PR156_RECONCILE_FETCHED_REMOTE_COUNT/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("accepts exact CLI serialization of audited history but rejects semantic drift", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  const driftWorkspace = path.join(temporary, "drift-workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    const historical = marker.expectedHistorical15[0];
    assert.ok(historical);
    assert.equal(invoke("compose", "--workspace", workspace).status, 0);

    assert.equal(invoke("prepare", "--workspace", driftWorkspace).status, 0);
    createFetchedInventory(driftWorkspace);
    const historicalFile = path.join(
      driftWorkspace,
      "remote-fetch",
      "supabase",
      "migrations",
      `${historical.version}_${historical.name}.sql`,
    );
    const fetchedContents = fs.readFileSync(historicalFile, "utf8");
    const semanticallyDrifted = fetchedContents.replace(
      "create unique index if not exists agents_id_empresa_id_key",
      "drop index if exists agents_id_empresa_id_key",
    );
    assert.notEqual(semanticallyDrifted, fetchedContents);
    fs.writeFileSync(historicalFile, semanticallyDrifted);
    const drift = invoke("compose", "--workspace", driftWorkspace);
    assert.equal(drift.status, 2);
    assert.match(
      drift.stderr,
      new RegExp(`NO_GO_PR156_RECONCILE_HISTORICAL15_STATEMENT_MISMATCH:${historical.version}`),
    );
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("accepts the Supabase CLI empty-name migration filename but rejects unsafe fetched files", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  const workspace = path.join(temporary, "workspace");
  try {
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    const migrationDir = path.join(workspace, "remote-fetch", "supabase", "migrations");
    const emptyNameVersion = marker.expectedRemoteVersions.find(
      (version) => !marker.expectedHistorical15.some((entry) => entry.version === version),
    );
    assert.ok(emptyNameVersion);
    const original = fs
      .readdirSync(migrationDir)
      .find((entry) => entry.startsWith(`${emptyNameVersion}_`));
    assert.ok(original);
    fs.renameSync(
      path.join(migrationDir, original),
      path.join(migrationDir, `${emptyNameVersion}_.sql`),
    );
    const accepted = invoke("compose", "--workspace", workspace);
    assert.equal(accepted.status, 0, accepted.stderr);

    const unsafeWorkspace = path.join(temporary, "unsafe-workspace");
    assert.equal(invoke("prepare", "--workspace", unsafeWorkspace).status, 0);
    createFetchedInventory(unsafeWorkspace);
    fs.writeFileSync(
      path.join(unsafeWorkspace, "remote-fetch", "supabase", "migrations", "unexpected.txt"),
      "unsafe\n",
    );
    const rejected = invoke("compose", "--workspace", unsafeWorkspace);
    assert.equal(rejected.status, 2);
    assert.match(rejected.stderr, /NO_GO_PR156_RECONCILE_FETCHED_MIGRATION_FILENAME_INVALID/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("rejects forbidden repair and include-all flags before changing any workspace", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-reconcile-test-"));
  try {
    const includeAll = invoke(
      "prepare",
      "--workspace",
      path.join(temporary, "workspace"),
      "--include-all",
      "true",
    );
    assert.equal(includeAll.status, 2);
    assert.match(includeAll.stderr, /NO_GO_PR156_RECONCILE_FORBIDDEN_OPERATION_REQUESTED/);
    const repair = invoke("repair", "--workspace", path.join(temporary, "other"));
    assert.equal(repair.status, 2);
    assert.match(repair.stderr, /NO_GO_PR156_RECONCILE_FORBIDDEN_OPERATION_REQUESTED/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("reconciles the September remote aliases with exact source and fetched hashes", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-september-alias-test-"));
  try {
    const workspace = path.join(temporary, "workspace");
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    // The 13 identical/comments-only aliases and the September 21 alias became plain
    // version matches when their repo files were renamed to the production version
    // (docs/operations/migrations-mapa-versoes-prod-repo-20261105.json). One alias
    // remains: its SQL differs from production and its file was not renamed.
    assert.equal(marker.septemberRemoteAliases.length, 1);
    createSeptemberAliasInventory(workspace, marker);
    const composed = invoke("compose", "--workspace", workspace);
    assert.equal(composed.status, 0, composed.stderr);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(workspace, "reconciled", "COMPOSED-MANIFEST.json"), "utf8"),
    );
    for (const alias of marker.septemberRemoteAliases) {
      assert.equal(
        manifest.alreadyRemotePr156CandidateEquivalents[alias.candidateVersion],
        alias.remoteVersion,
      );
      assert.equal(manifest.pendingCandidateVersions.includes(alias.candidateVersion), false);
      if (alias.classification === "historical_with_required_forward") {
        assert.equal(
          manifest.pendingCandidateVersions.includes(alias.requiredForwardVersion),
          true,
        );
      }
    }
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("accepts the remaining September payment-snapshot alias with pinned local and fetched hashes", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-september21-alias-test-"));
  try {
    const workspace = path.join(temporary, "workspace");
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    const alias = marker.septemberRemoteAliases.find(
      (entry) => entry.candidateVersion === "20260914190000",
    );
    assert.ok(alias);
    assert.equal(alias.remoteVersion, "20260915021619");
    assert.equal(alias.remoteName, "eva_client_payment_snapshot");
    assert.match(alias.localSha256, /^[a-f0-9]{64}$/);
    assert.match(alias.remoteFetchSha256, /^[a-f0-9]{64}$/);
    const candidate = marker.candidates.find((entry) => entry.version === alias.candidateVersion);
    assert.ok(candidate);
    assert.equal(candidate.sha256, alias.localSha256);
    createSeptemberAliasInventory(workspace, marker);
    const fetchedPath = path.join(
      workspace,
      "remote-fetch/supabase/migrations",
      `${alias.remoteVersion}_${alias.remoteName}.sql`,
    );
    const fetchedHash = crypto
      .createHash("sha256")
      .update(fs.readFileSync(fetchedPath))
      .digest("hex");
    assert.equal(fetchedHash, alias.remoteFetchSha256);

    const composed = invoke("compose", "--workspace", workspace);
    assert.equal(composed.status, 0, composed.stderr);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(workspace, "reconciled/COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(
      manifest.alreadyRemotePr156CandidateEquivalents[alias.candidateVersion],
      alias.remoteVersion,
    );
    assert.equal(manifest.pendingCandidateVersions.includes(alias.candidateVersion), false);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("fails closed for the remaining September payment-snapshot alias filename and content drift", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-september21-alias-negative-"));
  try {
    const prepare = (name) => {
      const workspace = path.join(temporary, name);
      assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
      const marker = createFetchedInventory(workspace);
      const alias = marker.septemberRemoteAliases.find(
        (entry) => entry.candidateVersion === "20260914190000",
      );
      assert.ok(alias);
      createSeptemberAliasInventory(workspace, marker);
      return { workspace, alias };
    };

    const filenameCase = prepare("filename");
    const filenameDir = path.join(filenameCase.workspace, "remote-fetch/supabase/migrations");
    fs.renameSync(
      path.join(
        filenameDir,
        `${filenameCase.alias.remoteVersion}_${filenameCase.alias.remoteName}.sql`,
      ),
      path.join(filenameDir, `${filenameCase.alias.remoteVersion}_wrong_name.sql`),
    );
    const filenameResult = invoke("compose", "--workspace", filenameCase.workspace);
    assert.equal(filenameResult.status, 2);
    assert.match(
      filenameResult.stderr,
      /NO_GO_PR156_RECONCILE_REMOTE_EQUIVALENT_FILENAME_MISMATCH/,
    );

    const contentCase = prepare("content");
    const contentPath = path.join(
      contentCase.workspace,
      "remote-fetch/supabase/migrations",
      `${contentCase.alias.remoteVersion}_${contentCase.alias.remoteName}.sql`,
    );
    fs.appendFileSync(contentPath, "-- drift\n");
    const contentResult = invoke("compose", "--workspace", contentCase.workspace);
    assert.equal(contentResult.status, 2);
    assert.match(contentResult.stderr, /NO_GO_PR156_RECONCILE_REMOTE_ALIAS_CONTENT_MISMATCH/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("accepts the audited transaction-array fetch without normalizing the forward SQL body", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-forward-array-fetch-"));
  try {
    const workspace = path.join(temporary, "workspace");
    assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
    const marker = createFetchedInventory(workspace);
    createSeptemberAliasInventory(workspace, marker);
    const alias = marker.septemberRemoteAliases.find(
      (entry) => entry.classification === "historical_with_required_forward",
    );
    const candidate = marker.candidates.find(
      (entry) => entry.version === alias.requiredForwardVersion,
    );
    const source = fs.readFileSync(path.join(root, candidate.file), "utf8");
    assert.ok(source.startsWith("begin;\n\n") && source.endsWith("\n\ncommit;\n"));
    const body = source.slice("begin;\n\n".length, -"\n\ncommit;\n".length);
    assert.ok(body.endsWith(";"));
    const fetched = `${["begin", body.slice(0, -1), "commit"].join(";\n")};\n`;
    // Sanitized catalog receipt from failed release 35758083076: all three
    // statements, including the function body, were compared byte-for-byte.
    assert.equal(
      crypto.createHash("sha256").update(fetched).digest("hex"),
      "e23e2e2ddb208ec5e6b57b9f0d8d814756b2b1536934c0f3c6677906f2cae7f7",
    );
    const forwardPath = path.join(
      workspace,
      "remote-fetch/supabase/migrations",
      path.basename(candidate.file),
    );
    fs.writeFileSync(forwardPath, fetched);
    const accepted = invoke("compose", "--workspace", workspace);
    assert.equal(accepted.status, 0, accepted.stderr);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(workspace, "reconciled/COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(manifest.pendingCandidateVersions.includes(alias.requiredForwardVersion), false);

    for (const changed of [
      fetched.replace("asaas[.]com", "unapproved[.]example"),
      fetched.replace("declare\n", "declare\n\n"),
    ]) {
      assert.notEqual(changed, fetched);
      fs.writeFileSync(forwardPath, changed);
      const rejected = invoke("compose", "--workspace", workspace);
      assert.equal(rejected.status, 2);
      assert.match(rejected.stderr, /NO_GO_PR156_RECONCILE_REMOTE_ALIAS_FORWARD_REQUIRED/);
    }
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("fails closed on September alias content, filename, absence, and forward-guard drift", () => {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "eva-pr156-september-alias-negative-"));
  try {
    const prepare = (name) => {
      const workspace = path.join(temporary, name);
      assert.equal(invoke("prepare", "--workspace", workspace).status, 0);
      const marker = createFetchedInventory(workspace);
      createSeptemberAliasInventory(workspace, marker);
      return { workspace, marker };
    };
    const contentCase = prepare("content");
    const contentAlias = contentCase.marker.septemberRemoteAliases[0];
    const contentPath = path.join(
      contentCase.workspace,
      "remote-fetch/supabase/migrations",
      `${contentAlias.remoteVersion}_${contentAlias.remoteName}.sql`,
    );
    fs.appendFileSync(contentPath, "-- drift\n");
    const contentResult = invoke("compose", "--workspace", contentCase.workspace);
    assert.equal(contentResult.status, 2);
    assert.match(contentResult.stderr, /NO_GO_PR156_RECONCILE_REMOTE_ALIAS_CONTENT_MISMATCH/);

    const filenameCase = prepare("filename");
    const filenameAlias = filenameCase.marker.septemberRemoteAliases[0];
    const filenameDir = path.join(filenameCase.workspace, "remote-fetch/supabase/migrations");
    fs.renameSync(
      path.join(filenameDir, `${filenameAlias.remoteVersion}_${filenameAlias.remoteName}.sql`),
      path.join(filenameDir, `${filenameAlias.remoteVersion}_wrong_name.sql`),
    );
    const filenameResult = invoke("compose", "--workspace", filenameCase.workspace);
    assert.equal(filenameResult.status, 2);
    assert.match(
      filenameResult.stderr,
      /NO_GO_PR156_RECONCILE_REMOTE_EQUIVALENT_FILENAME_MISMATCH/,
    );

    const absentCase = prepare("absent");
    const absentAlias = absentCase.marker.septemberRemoteAliases[0];
    fs.rmSync(
      path.join(
        absentCase.workspace,
        "remote-fetch/supabase/migrations",
        `${absentAlias.remoteVersion}_${absentAlias.remoteName}.sql`,
      ),
    );
    const absentResult = invoke("compose", "--workspace", absentCase.workspace);
    assert.equal(absentResult.status, 0, absentResult.stderr);
    const absentManifest = JSON.parse(
      fs.readFileSync(path.join(absentCase.workspace, "reconciled/COMPOSED-MANIFEST.json"), "utf8"),
    );
    assert.equal(
      absentManifest.pendingCandidateVersions.includes(absentAlias.candidateVersion),
      true,
    );

    const forwardCase = prepare("forward");
    const paymentAlias = forwardCase.marker.septemberRemoteAliases.find(
      (alias) => alias.classification === "historical_with_required_forward",
    );
    assert.ok(paymentAlias);
    const forwardPath = path.join(
      forwardCase.workspace,
      "remote-fetch/supabase/migrations",
      `${paymentAlias.requiredForwardVersion}_forward.sql`,
    );
    fs.writeFileSync(forwardPath, "-- wrong forward migration\n");
    const forwardResult = invoke("compose", "--workspace", forwardCase.workspace);
    assert.equal(forwardResult.status, 2);
    assert.match(forwardResult.stderr, /NO_GO_PR156_RECONCILE_REMOTE_ALIAS_FORWARD_REQUIRED/);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
});

test("scopes the thirteenth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_13_20261026",
    ["20261026195000"],
    ["eva_escopo_supervisor_franquia_20261026"],
  );
});

test("scopes the fifteenth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_15_20261026",
    [
      "20261026200000",
      "20261026200100",
      "20261026210000",
      "20261026220000",
      "20261026230000",
      "20261026250000",
      "20261026260000",
      "20261026270000",
    ],
    [
      "eva_clinic_courtesy_diretoria_20261026",
      "eva_clinic_courtesy_diretoria_20261026",
      "eva_clinic_degustacao_20261026",
      "eva_lead_attribution_paineis_20261026",
      "eva_captacao_leads_20261026",
      "eva_clinic_lsx_status_autosync_20261026",
      "eva_ads_spend_roas_20261026",
      "eva_lead_frio_abertura_20261026",
    ],
  );
});

test("scopes the sixteenth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_16_20261026",
    ["20261026300000", "20261026310000", "20261026320000", "20261026330000"],
    [
      "eva_clinic_emergency_fresh_link_20261026",
      "eva_client_status_oportunidade_20261026",
      "eva_ads_conversoes_20261026",
      "eva_meta_ads_20261026",
    ],
  );
});

test("scopes the seventeenth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_17_20261026",
    ["20261026340000", "20261026350000"],
    ["eva_google_ads_20261026", "eva_whatsapp_oficial_20261026"],
  );
});

test("scopes the eighteenth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_18_20261026",
    ["20261026410000", "20261026430000", "20261026430100", "20261026450000"],
    [
      "eva_nfse_brasilnfe_20261026",
      "eva_revisao_optout_lgpd_20261026",
      "eva_revisao_optout_lgpd_20261026",
      "eva_clinic_paid_verified_claim_20261026",
    ],
  );
});

test("scopes the nineteenth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_19_20261026",
    [
      "20261026480000",
      "20261026480100",
      "20261026480200",
      "20261026490000",
      "20261026490100",
      "20261026490200",
      "20261026490300",
      "20261026490400",
    ],
    [
      "eva_seg_revisao_20261025",
      "eva_seg_revisao_20261025",
      "eva_seg_revisao_20261025",
      "eva_revisao_status_dinheiro_20261025",
      "eva_revisao_status_dinheiro_20261025",
      "eva_revisao_status_dinheiro_20261025",
      "eva_revisao_status_dinheiro_20261025",
      "eva_revisao_status_dinheiro_20261025",
    ],
  );
});

test("scopes the twentieth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_20_20261026",
    ["20261026500000", "20261026510000"],
    ["eva_patient_access_by_cpf_20261026", "eva_clinic_lsx_import_dados_completos_20261026"],
  );
});

test("scopes the twenty-first release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_21_20261026",
    [
      "20261026600000",
      "20261026600100",
      "20261026630000",
      "20261026650000",
      "20261026650100",
      "20261026660000",
      "20261026660100",
      "20261026730000",
    ],
    [
      "eva_disparos_rodada_final_20261026",
      "eva_disparos_rodada_final_20261026",
      "eva_blast_campaign_metrics_desempenho_20261026",
      "eva_financeiro_rodada_final_20261026",
      "eva_clinic_financial_sync_claim_incremental_20261026",
      "eva_clinic_estado_intermediario_20261026",
      "eva_clinic_estado_intermediario_20261026",
      "eva_diretoria_numeros_20261026",
    ],
  );
});

test("scopes the twenty-second release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_22_20261026",
    [
      "20261026730100",
      "20261026740000",
      "20261026741000",
      "20261026742000",
      "20261026743000",
      "20261026744000",
    ],
    [
      "eva_diretoria_filtros_20261026",
      "eva_ops_telemetry_retention_20261026",
      "eva_crm_captacao_simplifica_20261026",
      "eva_ads_gasto_sem_dupla_contagem_20261026",
      "eva_client_status_trial_por_cliente_20261026",
      "eva_banco_inventario_20261026",
    ],
  );
});

test("scopes the twenty-third release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_23_20261026",
    ["20261026750000", "20261026751000", "20261026752000"],
    [
      "eva_degustacao_padrao_consulta_20261026",
      "eva_franquia_repasse_anual_20261026",
      "eva_agente_miguel_aposentado_20261026",
    ],
  );
});

// TREM24-BEGIN
test("scopes the twenty-fourth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_24_20261026",
    ["20261026800000", "20261026800100", "20261026900000"],
    [
      "eva_telas_capacidades_diretoria_20261026",
      "eva_telas_diretoria_gasto_chips_20261026",
      "eva_ads_integracoes_tela_20261026",
    ],
  );
});
// TREM24-END

// TREM25-BEGIN
test("scopes the twenty-fifth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_25_20261026",
    ["20261026910000", "20261026910100"],
    ["eva_funil_mobimedical_20261026", "eva_funil_mobimedical_20261026"],
  );
});
// TREM25-END

// TREM26-BEGIN
test("scopes the twenty-sixth release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_26_20261027",
    ["20261027060000", "20261027070000", "20261027070100", "20261027090000", "20261027150000"],
    [
      "eva_crm_funil_resumo_20261027",
      "eva_diretoria_acoes_20261027",
      "eva_diretoria_acoes_20261027",
      "eva_clevel_bi_clientes_contratos_20261027",
      "eva_site_pixel_captacao_conexoes_20261027",
    ],
  );
});
// TREM26-END

// TREM27-BEGIN
test("scopes the twenty-seventh release train to the forward migrations of its member domains", () => {
  assertExactReleaseScope(
    "eva_trem_27_20261027",
    [
      "20261027160000",
      "20261027170000",
      "20261027180000",
      "20261027180100",
      "20261027190000",
      "20261027200000",
      "20261027210000",
      "20261027220000",
      "20261027220100",
      "20261027230000",
      "20261027230100",
      "20261027230200",
      "20261027240000",
      "20261027260000",
      "20261027260100",
    ],
    [
      "eva_noite_n1_followup_20261027",
      "eva_vendas_n2_flags_20261027",
      "eva_noite_n3_aprendizado_20261027",
      "eva_noite_n3_aprendizado_20261027",
      "eva_noite_n4_caixa_20261027",
      "eva_clinic_consulta_paga_20261027",
      "eva_beneficio_colaborador_20261027",
      "eva_noite_n7_chips_20261027",
      "eva_noite_n7_chips_20261027",
      "eva_noite_n8_360_custos_20261027",
      "eva_noite_n8_360_custos_20261027",
      "eva_noite_n8_360_custos_20261027",
      "eva_clinic_lsx_import_classificacao_20261027",
      "eva_telas_campanhas_20261027",
      "eva_telas_campanhas_20261027",
    ],
  );
});
// TREM27-END
