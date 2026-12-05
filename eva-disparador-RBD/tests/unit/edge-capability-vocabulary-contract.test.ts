import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { EVA_V11_CAPABILITIES } from "../../src/lib/eva/v11/runtime";

// Contrato estático: toda capacidade exigida por uma Edge (ou checada no
// front) tem de existir no vocabulário real. Antes, automind-warmup e
// chip-pipeline exigiam nomes V11 em eva_my_operations e davam 403 até para
// o dono (telas Aquecimento e Plano de chips).

const FUNCTIONS_DIR = "supabase/functions";
const MIGRATIONS_DIR = "supabase/migrations";

function walk(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return walk(path);
    return /\.(ts|tsx)$/.test(name) && !/\.test\.tsx?$/.test(name) ? [path] : [];
  });
}

function lastMigrationDefining(pattern: RegExp): string {
  const files = readdirSync(MIGRATIONS_DIR)
    .filter((name) => name.endsWith(".sql"))
    .sort();
  for (const name of files.reverse()) {
    const sql = readFileSync(join(MIGRATIONS_DIR, name), "utf8");
    if (pattern.test(sql)) return sql;
  }
  throw new Error(`nenhuma migration define ${pattern}`);
}

/** Lista branca final de public.eva_my_operations (vocabulário legado). */
function eva_my_operations_whitelist(): string[] {
  const sql = lastMigrationDefining(/create or replace function public\.eva_my_operations\(\)/i);
  const body = sql.slice(sql.search(/create or replace function public\.eva_my_operations\(\)/i));
  const match = body.match(/where capability in \(([\s\S]*?)\)/i);
  if (!match) throw new Error("lista branca de eva_my_operations não encontrada");
  return [...match[1].matchAll(/'([^']+)'/g)].map((m) => m[1]);
}

type Requirement = { file: string; capability: string | null; raw: string };

function edgeRequirements(): Requirement[] {
  const out: Requirement[] = [];
  for (const file of walk(FUNCTIONS_DIR)) {
    const source = readFileSync(file, "utf8");
    for (const call of source.matchAll(/(?<!function )requireEmpresaCapability\(([^;]*?)\)\s*;/g)) {
      const args = call[1].split(",").map((part) => part.trim());
      const third = args[2] ?? "";
      let capability: string | null = null;
      const literal = third.match(/^["'`]([^"'`$]+)["'`]$/);
      if (literal) capability = literal[1];
      else if (/^[A-Z][A-Z0-9_]*$/.test(third)) {
        const constant = source.match(new RegExp(`const ${third}\\s*=\\s*["']([^"']+)["']`));
        capability = constant ? constant[1] : null;
      }
      out.push({ file, capability, raw: third });
    }
  }
  return out;
}

// Lido do texto: o módulo da Edge importa dependências por https (Deno).
const LEGACY_EMPRESA_CAPABILITIES = (() => {
  const source = readFileSync(`${FUNCTIONS_DIR}/_shared/request-security.ts`, "utf8");
  const block = source.match(/LEGACY_EMPRESA_CAPABILITIES = \[([\s\S]*?)\] as const/);
  if (!block) throw new Error("LEGACY_EMPRESA_CAPABILITIES não encontrada");
  return [...block[1].matchAll(/"([^"]+)"/g)].map((m) => m[1]);
})();
const legacy = new Set<string>(LEGACY_EMPRESA_CAPABILITIES);
const v11 = new Set<string>(EVA_V11_CAPABILITIES);
const known = (capability: string) =>
  capability.includes(":") ? legacy.has(capability) : v11.has(capability);

describe("vocabulário de capacidades das Edges", { timeout: 120_000 }, () => {
  it("a lista legada do helper é exatamente a lista branca de eva_my_operations", () => {
    expect([...LEGACY_EMPRESA_CAPABILITIES].sort()).toEqual(eva_my_operations_whitelist().sort());
  });

  it("encontra as Edges que exigem capacidade (sanidade do scanner)", () => {
    const files = new Set(edgeRequirements().map((item) => item.file.replace(/\\/g, "/")));
    for (const fn of ["automind-warmup", "chip-pipeline", "salvy-provisioning"]) {
      expect([...files].some((file) => file.includes(`/${fn}/`))).toBe(true);
    }
  });

  it("nenhuma Edge exige capacidade dinâmica ou fora do vocabulário", () => {
    const problems = edgeRequirements()
      .filter((item) => item.capability === null || !known(item.capability))
      .map((item) => `${item.file}: ${item.capability ?? `dinâmica (${item.raw})`}`);
    expect(problems).toEqual([]);
  });

  it("nomes V11 são conferidos em eva_my_runtime_context, nomes legados em eva_my_operations", () => {
    const source = readFileSync(`${FUNCTIONS_DIR}/_shared/request-security.ts`, "utf8");
    const helper = source.slice(source.indexOf("export async function requireEmpresaCapability("));
    expect(helper).toContain('client.rpc("eva_my_runtime_context"');
    expect(helper).toContain('client.rpc("eva_my_operations")');
    expect(helper).toContain('capabilities.includes("*")');
    expect(helper).toContain("runtime.empresaId !== empresaId");
  });

  it("toda capacidade V11 exigida por Edge também é a que as RPCs conferem", () => {
    const sql = readdirSync(MIGRATIONS_DIR)
      .filter((name) => name.endsWith(".sql"))
      .map((name) => readFileSync(join(MIGRATIONS_DIR, name), "utf8"))
      .join("\n");
    const dotted = new Set(
      edgeRequirements()
        .map((item) => item.capability)
        .filter((cap): cap is string => Boolean(cap) && !cap!.includes(":")),
    );
    for (const capability of dotted) {
      if (capability === "product.mobipedidos.launch") continue; // gate só na Edge e no front
      expect(sql, capability).toContain(`'${capability}'`);
    }
  });
});

describe("vocabulário de capacidades checadas no front", { timeout: 120_000 }, () => {
  it("toda capacidade literal do front existe no vocabulário", () => {
    const problems: string[] = [];
    for (const file of walk("src")) {
      const source = readFileSync(file, "utf8");
      const patterns = [
        /hasEvaV11Capability\([^,()]+,\s*["']([^"']+)["']\)/g,
        /\bcan\([^,()]+,\s*["']([^"']+)["']\)/g,
      ];
      // Descritores de navegação e de módulo. Em src/lib/eva/public-data,
      // "capability" é a consulta pedida (CNPJ, CEP), não uma permissão.
      if (/(c-level-spaces|c-level-navigation|[\\/]v11[\\/]modules)\.ts$/.test(file)) {
        patterns.push(/\bcapability:\s*["']([^"']+)["']/g);
      }
      for (const pattern of patterns) {
        for (const match of source.matchAll(pattern)) {
          if (!known(match[1])) problems.push(`${file}: ${match[1]}`);
        }
      }
    }
    expect(problems).toEqual([]);
  });
});

describe("Diretoria no vocabulário V11 (migration 20261026800000)", () => {
  const sql = readFileSync(
    `${MIGRATIONS_DIR}/20261026800000_eva_telas_capacidades_diretoria.sql`,
    "utf8",
  );

  it("concede as leituras da Diretoria a c_level membro ativo, sem curinga", () => {
    for (const capability of [
      "executive.read",
      "org.read",
      "bi.executive.read",
      "integrations.read",
      "campaigns:manage",
    ]) {
      expect(sql).toContain(`'${capability}'`);
    }
    expect(sql).toContain("role::text='c_level'");
    expect(sql).toContain("private.eva_is_member(p_empresa_id, p_user_id)");
    // Gasto com chips: só c_level E admin globais (decisão do dono, 26/10).
    const salvy = sql.slice(sql.indexOf("union all select 'integrations.salvy.manage'"));
    expect(salvy).toMatch(/role::text='c_level'[\s\S]*role::text='admin'/);
    expect(sql).not.toMatch(/union all select '\*'/);
  });

  it("não concede nada novo a vendedor, franqueado, supervisor ou operador", () => {
    const added = sql.slice(sql.indexOf("-- F1 26/10: Diretoria"), sql.indexOf("), template_caps"));
    expect(added).not.toMatch(/seller|franchise_manager|supervisor|sales_manager|operator|client/);
  });
});

describe("Diretoria opera chips como o dono (migration 20261026800100)", () => {
  const sql = readFileSync(
    `${MIGRATIONS_DIR}/20261026800100_eva_telas_diretoria_gasto_chips.sql`,
    "utf8",
  );

  it("as Edges de gasto com chips perguntam ao banco, não ao ownerCLevel", () => {
    for (const fn of ["chip-pipeline", "automind-warmup", "salvy-provisioning"]) {
      const source = readFileSync(`${FUNCTIONS_DIR}/${fn}/index.ts`, "utf8");
      expect(source, fn).toContain('rpc("eva_my_chip_management"');
      expect(source, fn).not.toContain("ownerCLevel !== true");
    }
  });

  it("a trava exige c_level E admin globais ou o dono, e troca só o trecho exato", () => {
    expect(sql).toMatch(/r\.role::text = 'c_level'[\s\S]*r\.role::text = 'admin'/);
    expect(sql).toContain("private.eva_is_c_level_owner(p_user_id)");
    expect(sql).toContain("telas_chip_patch_mismatch");
    expect(sql).toContain("telas_chip_patch_security_changed");
  });
});
