import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

// Decisões do dono de 26/10 que já estavam no código: o teste trava o comportamento.
const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

describe("item 3: cortesia de 30 dias", () => {
  it("o banco e a tela da Diretoria usam 30 dias por padrão", () => {
    expect(read("supabase/migrations/20261026200100_eva_clinic_courtesy_diretoria.sql")).toMatch(
      /function public\.eva_clinic_courtesy_set\([^)]*p_days integer default 30\)/,
    );
    expect(read("src/components/eva/ClinicCourtesyToggle.tsx")).toContain('useState("30")');
    expect(read("src/lib/eva/clinic-courtesy.ts")).toMatch(/reason: string,\n\s+days = 30,/);
  });
});

describe("item 4: nota fiscal na entrada do dinheiro", () => {
  it("a regra do #865 está na main e na documentação", () => {
    const sql = read("supabase/migrations/20261026650000_eva_financeiro_rodada_final.sql");
    expect(sql).toMatch(
      /function private\.eva_nfse_payer_eligible[\s\S]*not in \('CORTESIA', 'DEGUSTACAO', 'DEPENDENTE'\)/,
    );
    expect(sql).toMatch(/and private\.eva_nfse_payer_eligible\(p\.empresa_id/);
    for (const doc of [
      "docs/operations/nfse-brasilnfe.md",
      "docs/empresa/financeiro.md",
      "docs/operations/como-ligar-funcoes-desligadas.md",
    ])
      expect(read(doc)).toMatch(/atrasou depois/);
  });
});

describe("item 5: repasse da franquia no plano anual", () => {
  const sql = read("supabase/migrations/20261026751000_eva_franquia_repasse_anual_12_meses.sql");
  it("desconta 12 meses de LSX no PIX anual e 1 mês nos demais", () => {
    expect(sql).toMatch(/n\.legacy_source='eva_patient_plan_annual'\) then 12 else 1 end/);
    expect(sql).toContain(
      "v_lsx := v_lives::bigint*v_ref.cost_per_life_cents*private.eva_franchise_payment_lsx_months(p_payment_id);",
    );
    expect(sql).toContain(
      "pr.lives::bigint*pr.cost_per_life_cents*private.eva_franchise_payment_lsx_months(pr.payment_id)",
    );
  });
  it("não muda a regra de 30% de (recebido - imposto - custo LSX) nem dá grant", () => {
    expect(sql).not.toMatch(/3000|share_bps/);
    expect(sql).not.toMatch(/grant execute/i);
    expect(sql).not.toMatch(/security definer/i);
  });
});

describe("item 9: agente Miguel aposentado", () => {
  it("a tela não registra mais o Miguel e a migration só aposenta", () => {
    const sql = read("supabase/migrations/20261026752000_eva_agente_miguel_aposentado.sql");
    expect(sql).toMatch(/set lifecycle_status='RETIRED'/);
    expect(sql).toMatch(/where agent_key='eva_finance_miguel'/);
    expect(sql).not.toMatch(/^\s*delete\s+from/im);
    // Removido de vez em 26/10 (pedido 7): arquivo, teste e validador não citam mais o Miguel.
    expect(existsSync("src/lib/eva/finance-agent-miguel.ts")).toBe(false);
    expect(existsSync("tests/unit/finance-agent-miguel.test.ts")).toBe(false);
  });
});
