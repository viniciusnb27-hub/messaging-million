// Read-only check for the release trains (eva_trem_unico_20261023,
// eva_trem_2_20261023, eva_trem_3_20261023, eva_trem_4_20261024,
// eva_trem_5_20261024, eva_trem_6_20261024, eva_trem_7_20261024,
// eva_trem_8_20261024, eva_trem_9_20261024, eva_trem_10_20261025,
// eva_trem_lsx_cadastro_20261025, eva_trem_lsx_telefone_20261025,
// eva_trem_11_20261025, eva_trem_12_20261025
//, eva_trem_13_20261026
//, eva_trem_15_20261026
//, eva_trem_16_20261026
//, eva_trem_17_20261026
//, eva_trem_18_20261026
//, eva_trem_19_20261026
//, eva_trem_20_20261026
//, eva_trem_21_20261026
//, eva_trem_22_20261026
//, eva_trem_23_20261026
//, eva_trem_23b_20261026
//, eva_trem_25_20261026
//, eva_trem_26_20261027
//, eva_trem_27_20261027
//, eva_trem_28_20261027
//, eva_trem_29_20261027
//, eva_trem_30_20261027
//, eva_trem_31_20261029
//, eva_trem_32_20261029
// eva_trem_33_20261029, and eva_trem_34_20261027; --scope picks
// eva_trem_33_20261029, eva_trem_34_20261027, eva_trem_unico_20261028, eva_trem_41_20261028, eva_trem_42_20261028, eva_trem_43_20261028, eva_trem_44_20261028, eva_trem_45_20261029, and eva_trem_47_20261029; --scope picks
// one, the first is the default).
//
// It compares the release spec with what actually changed on main since the
// train baseline and, when given the production migration history, with what
// production still lacks. It fails when anything would ship (or be left
// pending) outside the scope. It never talks to Supabase, GitHub or the VPS:
// the production history is passed in as a file.
//
//   node scripts/eden/check-trem-unico-release-scope.mjs [--scope eva_trem_2_20261023] [--ref origin/main]
//     [--remote-versions prod-migrations.json] [--expected-migrations 9] [--suggest] [--json]
//
// --remote-versions accepts a JSON array of versions, a JSON array of
// objects with a "version" field (Supabase MCP list_migrations, or
// `select version from supabase_migrations.schema_migrations`), or plain text
// with one 14-digit version per line.
// --suggest prints the migrations and Edge Functions the spec should list,
// to update the scope with the final PR list.
import fs from "node:fs";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { pathToFileURL } from "node:url";

export const TREM_SCOPE = "eva_trem_unico_20261023";
export const TREM_SPEC = "docs/eden/specs/eva-trem-unico-release-20261023.json";
// Each train has its own spec and baseline; the checks are the same.
export const TREM_SPECS = {
  [TREM_SCOPE]: TREM_SPEC,
  eva_trem_2_20261023: "docs/eden/specs/eva-trem-2-release-20261023.json",
  eva_trem_3_20261023: "docs/eden/specs/eva-trem-3-release-20261023.json",
  eva_trem_4_20261024: "docs/eden/specs/eva-trem-4-release-20261024.json",
  eva_trem_5_20261024: "docs/eden/specs/eva-trem-5-release-20261024.json",
  eva_trem_6_20261024: "docs/eden/specs/eva-trem-6-release-20261024.json",
  eva_trem_cardapio_cache_20261110: "docs/eden/specs/eva-trem-cardapio-cache-release-20261110.json",
  eva_trem_7_20261024: "docs/eden/specs/eva-trem-7-release-20261024.json",
  eva_trem_14_20261026: "docs/eden/specs/eva-trem-14-release-20261026.json",
  eva_trem_8_20261024: "docs/eden/specs/eva-trem-8-release-20261024.json",
  eva_trem_9_20261024: "docs/eden/specs/eva-trem-9-release-20261024.json",
  eva_trem_10_20261025: "docs/eden/specs/eva-trem-10-release-20261025.json",
  eva_trem_lsx_cadastro_20261025: "docs/eden/specs/eva-trem-lsx-cadastro-release-20261025.json",
  eva_trem_lsx_telefone_20261025: "docs/eden/specs/eva-trem-lsx-telefone-release-20261025.json",
  eva_trem_11_20261025: "docs/eden/specs/eva-trem-11-release-20261025.json",
  eva_trem_12_20261025: "docs/eden/specs/eva-trem-12-release-20261025.json",
  eva_trem_13_20261026: "docs/eden/specs/eva-trem-13-release-20261026.json",
  eva_trem_15_20261026: "docs/eden/specs/eva-trem-15-release-20261026.json",
  eva_trem_16_20261026: "docs/eden/specs/eva-trem-16-release-20261026.json",
  eva_trem_17_20261026: "docs/eden/specs/eva-trem-17-release-20261026.json",
  eva_trem_18_20261026: "docs/eden/specs/eva-trem-18-release-20261026.json",
  eva_trem_19_20261026: "docs/eden/specs/eva-trem-19-release-20261026.json",
  eva_trem_20_20261026: "docs/eden/specs/eva-trem-20-release-20261026.json",
  eva_trem_21_20261026: "docs/eden/specs/eva-trem-21-release-20261026.json",
  eva_trem_22_20261026: "docs/eden/specs/eva-trem-22-release-20261026.json",
  eva_trem_24_20261026: "docs/eden/specs/eva-trem-24-release-20261026.json",
  eva_trem_25_20261026: "docs/eden/specs/eva-trem-25-release-20261026.json",
  eva_trem_26_20261027: "docs/eden/specs/eva-trem-26-release-20261027.json",
  eva_trem_27_20261027: "docs/eden/specs/eva-trem-27-release-20261027.json",
  eva_trem_28_20261027: "docs/eden/specs/eva-trem-28-release-20261027.json",
  eva_trem_29_20261027: "docs/eden/specs/eva-trem-29-release-20261027.json",
  eva_trem_30_20261027: "docs/eden/specs/eva-trem-30-release-20261027.json",
  eva_trem_31_20261029: "docs/eden/specs/eva-trem-31-release-20261029.json",
  eva_trem_32_20261029: "docs/eden/specs/eva-trem-32-release-20261029.json",
  eva_trem_33_20261029: "docs/eden/specs/eva-trem-33-release-20261029.json",
  eva_trem_34_20261027: "docs/eden/specs/eva-trem-34-release-20261027.json",
  eva_trem_unico_20261028: "docs/eden/specs/eva-trem-unico-release-20261028.json",
  eva_trem_41_20261028: "docs/eden/specs/eva-trem-41-release-20261028.json",
  eva_trem_42_20261028: "docs/eden/specs/eva-trem-42-release-20261028.json",
  eva_trem_43_20261028: "docs/eden/specs/eva-trem-43-release-20261028.json",
  eva_trem_44_20261028: "docs/eden/specs/eva-trem-44-release-20261028.json",
  eva_trem_45_20261029: "docs/eden/specs/eva-trem-45-release-20261029.json",
  eva_trem_47_20261029: "docs/eden/specs/eva-trem-47-release-20261029.json",
  eva_trem_48_20261029: "docs/eden/specs/eva-trem-48-release-20261029.json",
  eva_trem_49_20261029: "docs/eden/specs/eva-trem-49-release-20261029.json",
  eva_trem_50_20261029: "docs/eden/specs/eva-trem-50-release-20261029.json",
  eva_trem_53_20261030: "docs/eden/specs/eva-trem-53-release-20261030.json",
  eva_trem_54_20261030: "docs/eden/specs/eva-trem-54-release-20261030.json",
  eva_trem_cadastro_codigo_20261030:
    "docs/eden/specs/eva-trem-cadastro-codigo-release-20261030.json",
  eva_trem_whatsapp_flutuante_20261031:
    "docs/eden/specs/eva-trem-whatsapp-flutuante-release-20261031.json",
  eva_trem_rotulo_clinica_20261107: "docs/eden/specs/eva-trem-rotulo-clinica-release-20261107.json",
  eva_trem_visao_clevel_20261107: "docs/eden/specs/eva-trem-visao-clevel-release-20261107.json",
  eva_trem_funil_site_20261031: "docs/eden/specs/eva-trem-funil-site-release-20261031.json",
  eva_trem_saude_mental_2_20261104: "docs/eden/specs/eva-trem-saude-mental-2-release-20261104.json",
  eva_trem_clinica_20261104: "docs/eden/specs/eva-trem-clinica-release-20261104.json",
  eva_trem_gf_20261103: "docs/eden/specs/eva-trem-gf-release-20261103.json",
  eva_trem_mobile_20261103: "docs/eden/specs/eva-trem-mobile-release-20261103.json",
  eva_trem_eva_20261104: "docs/eden/specs/eva-trem-eva-release-20261104.json",
  eva_trem_site_cadastro_20261030: "docs/eden/specs/eva-trem-site-cadastro-release-20261030.json",
  eva_trem_meta_abas_20261105: "docs/eden/specs/eva-trem-meta-abas-release-20261105.json",
  eva_trem_open_delivery_20261107: "docs/eden/specs/eva-trem-open-delivery-release-20261107.json",
  eva_trem_whatsapp_t1_20261107: "docs/eden/specs/eva-trem-whatsapp-t1-release-20261107.json",
  eva_trem_whatsapp_t2_20261107: "docs/eden/specs/eva-trem-whatsapp-t2-release-20261107.json",
  eva_trem_dono_lead_20261105: "docs/eden/specs/eva-trem-dono-lead-release-20261105.json",
  eva_trem_vender_20261106: "docs/eden/specs/eva-trem-vender-release-20261106.json",
  eva_trem_dinheiro_20261105: "docs/eden/specs/eva-trem-dinheiro-release-20261105.json",
  eva_trem_voz_20261106: "docs/eden/specs/eva-trem-voz-release-20261106.json",
  eva_trem_4_20261108: "docs/eden/specs/eva-trem-4-release-20261108.json",
  eva_trem_5_20261108: "docs/eden/specs/eva-trem-5-release-20261108.json",
  eva_trem_3_20261108: "docs/eden/specs/eva-trem-3-release-20261108.json",
  eva_trem_lote2_20261108: "docs/eden/specs/eva-trem-lote2-release-20261108.json",
  eva_trem_nfse_direto_20261108: "docs/eden/specs/eva-trem-nfse-direto-release-20261108.json",
  eva_trem_torre_20261107: "docs/eden/specs/eva-trem-torre-release-20261107.json",
  eva_trem_funis_20261107: "docs/eden/specs/eva-trem-funis-release-20261107.json",
  eva_trem_contas_pagar_20261107: "docs/eden/specs/eva-trem-contas-pagar-release-20261107.json",
  eva_trem_canal_caido_20261110: "docs/eden/specs/eva-trem-canal-caido-release-20261110.json",
  eva_trem_ajustes_20261109: "docs/eden/specs/eva-trem-ajustes-release-20261109.json",
  eva_trem_od_overview_20261109: "docs/eden/specs/eva-trem-od-overview-release-20261109.json",
  eva_trem_canal_od_sinais_20261112:
    "docs/eden/specs/eva-trem-canal-od-sinais-release-20261112.json",
  eva_trem_wa_fix_seguranca_2_20261112:
    "docs/eden/specs/eva-trem-wa-fix-seguranca-2-release-20261112.json",
  eva_trem_auditoria_20261107: "docs/eden/specs/eva-trem-auditoria-release-20261107.json",
  eva_trem_google_business_20261108:
    "docs/eden/specs/eva-trem-google-business-release-20261108.json",
  eva_trem_vender_v1_20261111: "docs/eden/specs/eva-trem-vender-v1-release-20261111.json",
  eva_trem_vender_v1_telas_20261111:
    "docs/eden/specs/eva-trem-vender-v1-telas-release-20261111.json",
  eva_trem_vender_v13_20261109: "docs/eden/specs/eva-trem-vender-v13-release-20261109.json",
  eva_trem_vender_v12_20261109: "docs/eden/specs/eva-trem-vender-v12-release-20261109.json",
  eva_trem_segmentos_20261109: "docs/eden/specs/eva-trem-segmentos-release-20261109.json",
  eva_trem_campanhas_lotes_20261109:
    "docs/eden/specs/eva-trem-campanhas-lotes-release-20261109.json",
  eva_trem_autocadastro_mp_20261109:
    "docs/eden/specs/eva-trem-autocadastro-mp-release-20261109.json",
  eva_trem_aquecimento_20261109: "docs/eden/specs/eva-trem-aquecimento-release-20261109.json",
  eva_trem_pente_fino_20261109: "docs/eden/specs/eva-trem-pente-fino-release-20261109.json",
  eva_trem_publicos_20261110: "docs/eden/specs/eva-trem-publicos-release-20261110.json",
  eva_trem_segunda_20261116: "docs/eden/specs/eva-trem-segunda-release-20261116.json",
  eva_trem_vendas_mvp_20261116: "docs/eden/specs/eva-trem-vendas-mvp-release-20261116.json",
  eva_trem_limpeza_20261116: "docs/eden/specs/eva-trem-limpeza-release-20261116.json",
  eva_trem_escala_ops_20261114: "docs/eden/specs/eva-trem-escala-ops-release-20261114.json",
  eva_trem_aquecimento_ajustes_20261109:
    "docs/eden/specs/eva-trem-aquecimento-ajustes-release-20261109.json",
  eva_trem_autocadastro_mp_wa_20261109:
    "docs/eden/specs/eva-trem-autocadastro-mp-wa-release-20261109.json",
  eva_trem_lote_a_20261109: "docs/eden/specs/eva-trem-lote-a-release-20261109.json",
  eva_trem_autocadastro_otp_20261109:
    "docs/eden/specs/eva-trem-autocadastro-otp-release-20261109.json",
  eva_trem_lote_b_20261109: "docs/eden/specs/eva-trem-lote-b-release-20261109.json",
  eva_trem_lote_d_20261109: "docs/eden/specs/eva-trem-lote-d-release-20261109.json",
  eva_trem_aiqfome_contatos_20261109:
    "docs/eden/specs/eva-trem-aiqfome-contatos-release-20261109.json",
  eva_trem_academy_escopo_20261109: "docs/eden/specs/eva-trem-academy-escopo-release-20261109.json",
  eva_trem_academy_modulo_20261117: "docs/eden/specs/eva-trem-academy-modulo-release-20261117.json",
  eva_trem_abertura_2_bolhas_20261118:
    "docs/eden/specs/eva-trem-abertura-2-bolhas-release-20261118.json",
  eva_trem_aiqfome_base_20261116: "docs/eden/specs/eva-trem-aiqfome-base-release-20261116.json",
  eva_trem_claim_nativo_20261109: "docs/eden/specs/eva-trem-claim-nativo-release-20261109.json",
  eva_trem_voz_todos_chips_20261109:
    "docs/eden/specs/eva-trem-voz-todos-chips-release-20261109.json",
  eva_trem_cortesia_avulsa_20261109:
    "docs/eden/specs/eva-trem-cortesia-avulsa-release-20261109.json",
  eva_trem_clevel_vinculo_20261109: "docs/eden/specs/eva-trem-clevel-vinculo-release-20261109.json",
  eva_trem_pap_perfil_20261109: "docs/eden/specs/eva-trem-pap-perfil-release-20261109.json",
  eva_trem_vender_v11_20261113: "docs/eden/specs/eva-trem-vender-v11-release-20261113.json",
  eva_trem_bancario_20261106: "docs/eden/specs/eva-trem-bancario-release-20261106.json",
  eva_trem_gateways_20261106: "docs/eden/specs/eva-trem-gateways-release-20261106.json",
  eva_trem_mobipedidos_20261106: "docs/eden/specs/eva-trem-mobipedidos-release-20261106.json",
  eva_trem_gestor_api_20261107: "docs/eden/specs/eva-trem-gestor-api-release-20261107.json",
  eva_trem_portal_rotas_20261030: "docs/eden/specs/eva-trem-portal-rotas-release-20261030.json",
  eva_trem_lote_front_20261109: "docs/eden/specs/eva-trem-lote-front-release-20261109.json",
  eva_trem_fix_logout_20261109: "docs/eden/specs/eva-trem-fix-logout-release-20261109.json",
  eva_trem_51_20261029: "docs/eden/specs/eva-trem-51-release-20261029.json",
  eva_trem_52_20261029: "docs/eden/specs/eva-trem-52-release-20261029.json",
  eva_trem_23_20261026: "docs/eden/specs/eva-trem-23-release-20261026.json",
  eva_trem_23b_20261026: "docs/eden/specs/eva-trem-23b-release-20261026.json",
};
const BACKEND_PACKAGE = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const MIGRATION_FILE = /^supabase\/migrations\/(\d{14})_[^/]+\.sql$/;
const FUNCTIONS_ROOT = "supabase/functions/";
// Changed files under supabase/functions that are not runtime source of any
// function: inventories, tests and docs.
const NON_RUNTIME = [
  /^supabase\/functions\/inventory(\.extensions)?\.json$/,
  /\.test\.ts$/,
  /\/tests?\//,
  /\.md$/,
];

function git(args, options = {}) {
  return execFileSync("git", args, {
    cwd: options.cwd ?? process.cwd(),
    encoding: "utf8",
    maxBuffer: 256 * 1024 * 1024,
    input: options.input,
  });
}

function listTree(ref, prefix) {
  return git(["ls-tree", "-r", "--name-only", ref, "--", prefix]).split("\n").filter(Boolean);
}

// Reads many blobs at one ref with a single git process.
function readBlobs(ref, files) {
  if (!files.length) return new Map();
  const out = execFileSync("git", ["cat-file", "--batch"], {
    cwd: process.cwd(),
    input: files.map((file) => `${ref}:${file}`).join("\n") + "\n",
    maxBuffer: 512 * 1024 * 1024,
  });
  const blobs = new Map();
  let offset = 0;
  for (const file of files) {
    const headerEnd = out.indexOf(10, offset);
    const header = out.subarray(offset, headerEnd).toString("utf8");
    offset = headerEnd + 1;
    if (header.endsWith(" missing")) continue;
    const size = Number(header.split(" ")[2]);
    blobs.set(file, out.subarray(offset, offset + size).toString("utf8"));
    offset += size + 1;
  }
  return blobs;
}

export function migrationVersions(files) {
  const versions = new Map();
  for (const file of files) {
    const match = MIGRATION_FILE.exec(file);
    if (!match) continue;
    if (versions.has(match[1])) throw new Error(`NO_GO_TREM_DUPLICATE_LOCAL_VERSION:${match[1]}`);
    versions.set(match[1], path.basename(file));
  }
  return versions;
}

export function parseRemoteVersions(text) {
  const trimmed = text.trim();
  let versions;
  if (trimmed.startsWith("[")) {
    versions = JSON.parse(trimmed).map((entry) =>
      typeof entry === "string" ? entry : String(entry?.version ?? ""),
    );
  } else {
    versions = trimmed
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter(Boolean);
  }
  for (const version of versions)
    if (!/^\d{14}$/.test(version)) throw new Error(`NO_GO_TREM_REMOTE_VERSION_INVALID:${version}`);
  if (!versions.length) throw new Error("NO_GO_TREM_REMOTE_VERSIONS_EMPTY");
  return new Set(versions);
}

const IMPORT = /(?:\bfrom\s*|\bimport\s*\(?\s*)["']([^"']+)["']/g;

// Function name -> every repository file in its static relative import closure.
export function edgeFunctionClosures(files, blobs) {
  const fileSet = new Set(files);
  const closures = new Map();
  for (const file of files) {
    const match = /^supabase\/functions\/([^/_][^/]*)\/index\.ts$/.exec(file);
    if (!match) continue;
    const seen = new Set();
    const queue = [file];
    while (queue.length) {
      const current = queue.pop();
      if (seen.has(current) || !fileSet.has(current)) continue;
      seen.add(current);
      for (const [, specifier] of (blobs.get(current) ?? "").matchAll(IMPORT)) {
        if (!specifier.startsWith(".")) continue;
        queue.push(path.posix.normalize(path.posix.join(path.posix.dirname(current), specifier)));
      }
    }
    closures.set(match[1], seen);
  }
  return closures;
}

export function affectedEdgeFunctions(changedFiles, closures) {
  const affected = new Set();
  const unmapped = [];
  for (const file of changedFiles) {
    if (!file.startsWith(FUNCTIONS_ROOT) || NON_RUNTIME.some((pattern) => pattern.test(file)))
      continue;
    let mapped = false;
    for (const [name, closure] of closures) {
      if (closure.has(file)) {
        affected.add(name);
        mapped = true;
      }
    }
    // A deleted or orphaned shared file changes no deployed bundle.
    if (!mapped) unmapped.push(file);
  }
  return { affected: [...affected].sort(), unmapped: unmapped.sort() };
}

export function loadTremSpec(readFile, scope = TREM_SCOPE) {
  const specFile = TREM_SPECS[scope];
  if (!specFile) throw new Error(`NO_GO_TREM_SCOPE_UNKNOWN:${scope}`);
  const spec = JSON.parse(readFile(specFile));
  const domain = spec.domains?.[scope];
  if (!domain || Object.keys(spec.domains).length !== 1) throw new Error("NO_GO_TREM_SPEC_DOMAIN");
  return { spec, domain };
}

export function checkTrem({
  ref = "origin/main",
  remoteVersions,
  scope = TREM_SCOPE,
  expectedMigrationCount,
} = {}) {
  const errors = [];
  const notes = [];
  const readAtRef = (file) => git(["show", `${ref}:${file}`]);
  const { spec, domain } = loadTremSpec(readAtRef, scope);
  const backend = JSON.parse(readAtRef(BACKEND_PACKAGE));
  const baseline = spec.trainBaseline?.sha;
  if (!/^[0-9a-f]{40}$/.test(baseline ?? "")) throw new Error("NO_GO_TREM_BASELINE_SHA");
  git(["merge-base", "--is-ancestor", baseline, ref]);

  // 1. Spec internal consistency.
  const scopeMigrations = domain.migrations ?? [];
  const scopeVersions = scopeMigrations.map((file) => file.slice(0, 14));
  if (expectedMigrationCount !== undefined && scopeMigrations.length !== expectedMigrationCount)
    errors.push(
      `scope lists ${scopeMigrations.length} migrations, expected ${expectedMigrationCount}`,
    );
  if (JSON.stringify(scopeVersions) !== JSON.stringify(domain.migrationsPrefix ?? []))
    errors.push("migrationsPrefix must equal the versions of migrations, in the same order");
  if (JSON.stringify([...scopeVersions].sort()) !== JSON.stringify(scopeVersions))
    errors.push("migrations must be in timestamp (apply) order");
  if (
    JSON.stringify(spec.humanAuthorization?.scope?.migrations) !== JSON.stringify(scopeMigrations)
  )
    errors.push("humanAuthorization.scope.migrations differs from the domain migrations");
  if (
    JSON.stringify(spec.humanAuthorization?.scope?.edgeFunctions) !==
    JSON.stringify(domain.edgeFunctions)
  )
    errors.push("humanAuthorization.scope.edgeFunctions differs from the domain edgeFunctions");
  const memberVersions = [];
  const memberDeferred = new Set((domain.edgeFunctionsDeferred ?? []).map((entry) => entry.name));
  for (const member of domain.memberDomains ?? []) {
    const details = backend.domains?.[member];
    if (!details) errors.push(`member domain ${member} is not in the backend package`);
    else {
      memberVersions.push(...(details.migrationsPrefix ?? []));
      // A member domain may ship a Function its PR added before the baseline.
      for (const name of details.edgeFunctions ?? [])
        if (!domain.edgeFunctions.includes(name) && !memberDeferred.has(name))
          errors.push(`Edge Function ${name} of member domain ${member} is outside the scope`);
    }
  }
  if (JSON.stringify([...memberVersions].sort()) !== JSON.stringify(scopeVersions))
    errors.push(
      `member domains cover ${[...memberVersions].sort().join(",") || "nothing"}, scope lists ${scopeVersions.join(",") || "nothing"}`,
    );

  // 2. Migrations on main since the baseline must be exactly the scope.
  const local = migrationVersions(listTree(ref, "supabase/migrations"));
  const atBaseline = migrationVersions(listTree(baseline, "supabase/migrations"));
  for (const [version, file] of local) {
    if (atBaseline.has(version) && atBaseline.get(version) !== file)
      errors.push(`baseline migration ${version} was renamed to ${file}`);
  }
  // A baseline migration that production never received may move after the
  // last production version (as in #671), but only through trainBaseline.renumbered.
  const renumbered = new Map(Object.entries(spec.trainBaseline?.renumbered ?? {}));
  for (const version of atBaseline.keys()) {
    if (local.has(version)) continue;
    const target = renumbered.get(version);
    if (!target) errors.push(`baseline migration ${version} was removed from main`);
    else if (local.get(target)?.slice(15) !== atBaseline.get(version).slice(15))
      errors.push(
        `baseline migration ${version} was not renumbered to ${target} with the same name`,
      );
    else if (!scopeVersions.includes(target))
      errors.push(`renumbered migration ${target} is outside the scope`);
  }
  if (remoteVersions)
    for (const version of renumbered.keys())
      if (remoteVersions.has(version))
        errors.push(`renumbered migration ${version} is already applied in production`);
  // Files added to catch the repository up with versions production already
  // recorded (as #679 and #681 did) are never applied by this release.
  const alreadyApplied = new Set(spec.trainBaseline?.addedAlreadyApplied ?? []);
  const added = [...local.keys()]
    .filter((version) => !atBaseline.has(version) && !alreadyApplied.has(version))
    .sort();
  for (const version of alreadyApplied) {
    if (!local.has(version) || atBaseline.has(version))
      errors.push(`addedAlreadyApplied ${version} is not a migration added since the baseline`);
    if (scopeVersions.includes(version))
      errors.push(`addedAlreadyApplied ${version} must not be in the scope`);
    if (remoteVersions && !remoteVersions.has(version))
      errors.push(`addedAlreadyApplied ${version} is not applied in production`);
  }
  // Migrations the owner kept out of this release (for example #688, which
  // deletes companies): never in the scope, and main must not have them.
  for (const { version, reason } of spec.trainBaseline?.forbiddenMigrations ?? []) {
    if (scopeVersions.includes(version))
      errors.push(`forbidden migration ${version} is in the scope (${reason})`);
    if (local.has(version))
      errors.push(`forbidden migration ${local.get(version)} is on main (${reason})`);
  }
  for (const version of added)
    if (!scopeVersions.includes(version))
      errors.push(`migration ${local.get(version)} is on main but outside the scope`);
  scopeMigrations.forEach((file, index) => {
    const version = scopeVersions[index];
    if (local.get(version) !== file) errors.push(`scope migration ${file} is not on main`);
    else if (!added.includes(version))
      errors.push(`scope migration ${file} already existed at the train baseline`);
  });

  // 3. Edge Functions whose import closure changed since the baseline.
  const functionFiles = listTree(ref, FUNCTIONS_ROOT);
  const blobs = readBlobs(
    ref,
    functionFiles.filter((file) => /\.(ts|tsx|js|mjs)$/.test(file)),
  );
  const changed = git(["diff", "--name-only", baseline, ref, "--", FUNCTIONS_ROOT])
    .split("\n")
    .filter(Boolean);
  const closures = edgeFunctionClosures(functionFiles, blobs);
  const { affected, unmapped } = affectedEdgeFunctions(changed, closures);
  // Which changed files reach each affected Function, to decide what to ship.
  const changedByFunction = Object.fromEntries(
    affected.map((name) => [name, changed.filter((file) => closures.get(name).has(file))]),
  );
  const deferred = new Map(
    (domain.edgeFunctionsDeferred ?? []).map((entry) => [entry.name, entry.reason]),
  );
  for (const name of affected)
    if (!domain.edgeFunctions.includes(name) && !deferred.get(name))
      errors.push(`Edge Function ${name} changed since the baseline but is outside the scope`);
  for (const name of domain.edgeFunctions) {
    if (!functionFiles.includes(`${FUNCTIONS_ROOT}${name}/index.ts`))
      errors.push(`scope Edge Function ${name} has no source on main`);
    else if (!affected.includes(name))
      notes.push(`scope Edge Function ${name} did not change since the baseline (redeploy only)`);
  }
  if (JSON.stringify([...domain.edgeFunctions].sort()) !== JSON.stringify(domain.edgeFunctions))
    errors.push("edgeFunctions must be sorted");
  for (const file of unmapped) notes.push(`changed ${file} is imported by no function`);

  // 4. Optional: production history.
  let pending;
  if (remoteVersions) {
    const remoteMax = [...remoteVersions].sort().at(-1);
    pending = [...local.keys()].filter((version) => !remoteVersions.has(version)).sort();
    // Divergence that predates the train is the reconciler's business, not this
    // scope's: it is reported, never applied by this release.
    const preexisting = pending.filter((version) => atBaseline.has(version));
    const trainPending = pending.filter((version) => !atBaseline.has(version));
    // Since outOfOrderSince every release went through an exact scope, so a
    // newer baseline migration that production lacks is a forward migration
    // left behind before the last production version: renumber it (#684).
    const outOfOrderSince = spec.trainBaseline?.outOfOrderSince;
    if (!/^\d{14}$/.test(outOfOrderSince ?? "")) throw new Error("NO_GO_TREM_OUT_OF_ORDER_SINCE");
    for (const version of preexisting)
      if (version >= outOfOrderSince)
        errors.push(
          `production lacks ${local.get(version)}, older than its last version ${remoteMax}: renumber it into the scope`,
        );
    for (const version of trainPending)
      if (!scopeVersions.includes(version))
        errors.push(`production lacks ${local.get(version)}, which is outside the scope`);
    for (const version of scopeVersions) {
      if (remoteVersions.has(version))
        errors.push(`scope migration ${version} is already applied in production`);
      else if (version <= remoteMax)
        errors.push(
          `scope migration ${version} is not after the last production version ${remoteMax} (would need --include-all)`,
        );
    }
    const remoteOnlyAfterBaseline = [...remoteVersions]
      .filter((version) => !local.has(version) && version > [...atBaseline.keys()].sort().at(-1))
      .sort();
    for (const version of remoteOnlyAfterBaseline)
      notes.push(`production has ${version}, which is not in the repository`);
    notes.push(
      `production lacks ${preexisting.length} migration(s) that predate the train baseline (known divergence, not part of this release)`,
    );
    pending = trainPending;
  }

  return {
    ok: errors.length === 0,
    scope,
    ref,
    baseline,
    scopeMigrations,
    scopeEdgeFunctions: domain.edgeFunctions,
    suggestedMigrations: added.map((version) => local.get(version)),
    suggestedEdgeFunctions: affected.filter((name) => !deferred.get(name)),
    changedByFunction,
    deferredEdgeFunctions: [...deferred.keys()],
    pendingInProduction: pending,
    errors,
    notes,
  };
}

function main() {
  const args = process.argv.slice(2);
  const value = (name) => {
    const index = args.indexOf(name);
    return index >= 0 ? args[index + 1] : undefined;
  };
  const remoteFile = value("--remote-versions");
  const expectedMigrations = value("--expected-migrations");
  if (args.includes("--expected-migrations") && !/^\d+$/.test(expectedMigrations ?? ""))
    throw new Error(`NO_GO_TREM_EXPECTED_MIGRATION_COUNT_INVALID:${expectedMigrations}`);
  const result = checkTrem({
    scope: value("--scope") ?? TREM_SCOPE,
    ref: value("--ref") ?? "origin/main",
    expectedMigrationCount:
      expectedMigrations === undefined ? undefined : Number(expectedMigrations),
    remoteVersions: remoteFile
      ? parseRemoteVersions(fs.readFileSync(remoteFile, "utf8"))
      : undefined,
  });
  if (args.includes("--json")) {
    console.log(JSON.stringify(result, null, 2));
  } else {
    console.log(`TREM_SCOPE=${result.scope}`);
    console.log(`TREM_REF=${result.ref}`);
    console.log(`TREM_BASELINE=${result.baseline}`);
    console.log(`TREM_SCOPE_MIGRATIONS=${result.scopeMigrations.length}`);
    console.log(`TREM_SCOPE_EDGE_FUNCTIONS=${result.scopeEdgeFunctions.join(",")}`);
    if (result.pendingInProduction)
      console.log(`TREM_PENDING_IN_PRODUCTION=${result.pendingInProduction.join(",")}`);
    for (const note of result.notes) console.log(`note: ${note}`);
    if (args.includes("--suggest")) {
      console.log("suggested migrations:");
      for (const file of result.suggestedMigrations) console.log(`  ${file}`);
      console.log("suggested edgeFunctions:");
      for (const name of result.suggestedEdgeFunctions) console.log(`  ${name}`);
    }
    for (const error of result.errors) console.error(`NO_GO: ${error}`);
    console.log(result.ok ? "TREM_SCOPE_MATCHES" : "TREM_SCOPE_MISMATCH");
  }
  process.exit(result.ok ? 0 : 1);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main();
