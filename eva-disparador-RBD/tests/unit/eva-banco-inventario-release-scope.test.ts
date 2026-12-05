import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const scope = "eva_banco_inventario_20261026";
const migration = "20261026744000_eva_banco_deprecar_ajustes_de_uso_unico.sql";
const helpers = [
  "eva_cleanup_test_data_20261019",
  "eva_undo_cleanup_test_data_20261019",
  "eva_crm_phone_identity_backfill_20261019",
  "eva_customer_identity_backfill_20261021",
  "eva_customer_conversation_merge_20261021",
  "eva_chip_pool_apply_reserve_20261025",
];

describe("Inventário do banco de 26/10: ajustes de uso único marcados como obsoletos", () => {
  const sql = read(`supabase/migrations/${migration}`);
  // Tira os comentários de linha para olhar só o que a migration executa.
  const code = sql.replace(/--.*$/gm, "");

  it("fica na faixa 74 do trem 22 (renumerada de 680000) e depois da última migration aplicada", () => {
    expect(migration.startsWith("2026102674")).toBe(true);
    expect(migration > "20261026730000_").toBe(true);
  });

  it("só comenta funções: nenhum DROP, GRANT, REVOKE, ALTER nem escrita de dados", () => {
    expect(code).toMatch(/comment on function/i);
    for (const proibido of [
      /\bdrop\b/i,
      /\bgrant\b/i,
      /\brevoke\b/i,
      /\balter\b/i,
      /\binsert\b/i,
      /\bupdate\b/i,
      /\bdelete\b/i,
      /\btruncate\b/i,
      /create\s+(or\s+replace\s+)?function/i,
    ])
      expect(code).not.toMatch(proibido);
  });

  it("marca exatamente os seis ajustes do inventário, só no schema private", () => {
    for (const nome of helpers) expect(code).toContain(`'${nome}'`);
    expect(code).toContain("n.nspname = 'private'");
    expect((code.match(/'eva_[a-z_]+_2026\d{4}'/g) ?? []).length).toBe(helpers.length);
  });

  it("está no pacote PR156 e o texto da marca está em português", () => {
    const pacote = JSON.parse(
      read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    expect(pacote.domains[scope]).toMatchObject({
      migrationsPrefix: ["20261026744000"],
      edgeFunctions: [],
      externalEffects: false,
    });
    expect(sql).toContain("OBSOLETA (banco, 26/10/2026)");
  });
});
