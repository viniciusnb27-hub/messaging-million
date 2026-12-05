import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

// Contrato de código da migration do trem "vender" (o comportamento com banco está em
// supabase/tests/database/eva_venda_trem_vender.test.sql): as duas funções de venda que
// cruzavam conversa e cliente pelos 8 últimos dígitos passam pelo casamento atrás da flag
// eva.telefone_completo_venda, e a chave do número é o número completo normalizado.
const migration = readFileSync(
  "supabase/migrations/20261109130000_eva_venda_trem_vender.sql",
  "utf8",
);

function fn(name: string) {
  const start = migration.indexOf(`function ${name}`);
  expect(start).toBeGreaterThan(-1);
  const end = migration.indexOf("\nrevoke all on function", start);
  return migration.slice(start, end);
}

describe("casamento de telefone da venda", () => {
  it("contexto e candidatos não comparam mais só os 8 últimos dígitos", () => {
    for (const name of [
      "public.eva_venda_autonoma_context",
      "private.eva_venda_autonoma_candidates",
    ]) {
      const body = fn(name);
      expect(body).toContain("private.eva_venda_phone_match(");
      // O que sobra de right(...,8) é só a trava de tamanho do número, nunca a comparação.
      expect(body).not.toMatch(/right\([^)]*\)[^)]*, 8\)\s*=\s*right\(/);
    }
  });

  it("flag desligada mantém os 8 dígitos; ligada exige a chave completa igual", () => {
    const body = fn("private.eva_venda_phone_match");
    expect(body).toContain("eva.telefone_completo_venda");
    expect(body).toMatch(
      /not private\.eva_patient_plan_flag\(p_empresa, 'eva\.telefone_completo_venda'\)/,
    );
    expect(body).toContain("private.eva_venda_phone_key(p_a) = private.eva_venda_phone_key(p_b)");
  });

  it("a chave só existe com DDD (12 a 13 dígitos) e usa o nono dígito do celular", () => {
    const body = fn("private.eva_venda_phone_key");
    expect(body).toContain("between 12 and 13");
    expect(body).toContain("eva_br_mobile_ninth_digit");
  });
});
