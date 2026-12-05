import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (file: string) => readFileSync(resolve(process.cwd(), file), "utf8");
const migration = read(
  "supabase/migrations/20261020200100_eva_finance_activation_readonly_authority.sql",
);
const runner = read("scripts/patient-finance-activation.mjs");

describe("preflight financeiro: autoridade do dono pela rota somente-leitura", () => {
  it("o runner usa a rota read-only com as três funções privadas", () => {
    expect(runner).toContain("/database/query/read-only");
    expect(runner).toContain("private.eva_profile_is_active(");
    expect(runner).toContain("private.eva_is_c_level_owner(");
    // Ordem (empresa uuid, capacidade text, usuário uuid): é a sobrecarga liberada.
    expect(runner).toMatch(
      /private\.eva_has_capability\('\$\{SCOPE\.empresaId\}'::uuid,'finance\.management\.manage','\$\{env\.ACTIVATION_OWNER_REFERENCE_ID\}'::uuid\)/,
    );
  });

  it("libera EXECUTE só para supabase_read_only_user nas assinaturas usadas", () => {
    const grants = [
      ...migration.matchAll(/grant\s+execute\s+on\s+function\s+([^;]+?)\s+to\s+(\w+)/gi),
    ];
    expect(grants.map(([, fn, role]) => [fn.replace(/\s+/g, " "), role])).toEqual([
      ["private.eva_profile_is_active(uuid)", "supabase_read_only_user"],
      ["private.eva_is_c_level_owner(uuid)", "supabase_read_only_user"],
      ["private.eva_has_capability(uuid, text, uuid)", "supabase_read_only_user"],
    ]);
  });

  it("é aditiva: sem revoke, sem DDL e sem tocar em anon/authenticated/service_role", () => {
    const code = migration.replace(/--.*$/gm, "");
    expect(code).not.toMatch(/\b(revoke|create|alter|drop|insert|update|delete)\b/i);
    expect(code).not.toMatch(/\b(anon|authenticated|service_role|public)\b/i);
    expect(code).toContain("pg_roles where rolname = 'supabase_read_only_user'");
  });
});
