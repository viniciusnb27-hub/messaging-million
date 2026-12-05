import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import type { RevendaShareStatement, RevendaTeamPerformance } from "@/lib/eva/revenda-client";
import { describeRevendaError } from "@/lib/eva/revenda-client";
import {
  currentPeriodMonth,
  formatRateBps,
  isReassignableLeadStatus,
  formatCentsForInput,
  parseMoneyToCents,
  summarizeShareStatement,
  summarizeTeamPerformance,
} from "@/lib/eva/revenda-share-view";

const migration = readFileSync(
  "supabase/migrations/20261019130200_eva_revenda_team_leads_share_statement.sql",
  "utf8",
);
const revendaPage = readFileSync("src/pages/v11/FranquiaRevendaV11Page.tsx", "utf8");
const financePage = readFileSync("src/pages/v11/FranchiseFinanceV11Page.tsx", "utf8");
const managementPage = readFileSync("src/pages/v11/RevendaManagementV11Page.tsx", "utf8");

function statement(
  overrides: Partial<RevendaShareStatement["totals"]> = {},
): RevendaShareStatement {
  return {
    businessUnitId: "unit",
    periodMonth: "2026-10-01",
    shareBps: 3000,
    references: {
      taxRateBps: 1550,
      taxVersion: "simples-anexo-v-20261016",
      taxRegimeDetail: "Anexo V, faixa 1",
      lsxCostPerLifeCents: 690,
      lsxVersion: "lsx-20261016-v1",
      lsxTierCode: "UNDER_500",
    },
    lines: [],
    totals: {
      receivedCents: 9980,
      taxCents: 1546,
      lsxCents: 2070,
      baseCents: 6364,
      shareCents: 1910,
      frozenShareCents: 0,
      previewShareCents: 1910,
      linesWithoutShare: 0,
      payments: 2,
      ...overrides,
    },
    payout: { status: "paused", reason: "FRANCHISE_SHARE_BASIS_PENDING_NF_LSX" },
    mode: "statement",
    externalEffects: false,
  };
}

describe("franchise share statement view", () => {
  it("never shows money as available while the payout is paused", () => {
    const summary = summarizeShareStatement(statement());
    expect(summary.shareCents).toBe(1910);
    expect(summary.availableCents).toBe(0);
    expect(summary.formula).toBe("30% × (recebido − imposto de 15,5% − R$ 6,90 por vida (LSX))");
  });

  it("says when a reference is missing instead of inventing one", () => {
    const data = statement();
    data.references.taxRateBps = null;
    data.references.lsxCostPerLifeCents = null;
    expect(summarizeShareStatement(data).formula).toBe(
      "Aguardando a gestão aprovar o imposto e o custo LSX de referência para calcular os 30%.",
    );
    const onlyTax = statement();
    onlyTax.references.lsxCostPerLifeCents = null;
    expect(summarizeShareStatement(onlyTax).formula).toContain("Aguardando a gestão");
    expect(formatRateBps(1550)).toBe("15,5%");
  });

  it("uses the São Paulo month", () => {
    expect(currentPeriodMonth(new Date("2026-11-01T02:00:00Z"))).toBe("2026-10-01");
    expect(currentPeriodMonth(new Date("2026-11-01T04:00:00Z"))).toBe("2026-11-01");
  });
});

describe("franchise team view", () => {
  it("sums the month numbers of the team", () => {
    const performance: RevendaTeamPerformance = {
      businessUnitId: "unit",
      periodMonth: "2026-10-01",
      unassignedOpenLeads: 2,
      sellers: [
        {
          userId: "a",
          name: "A",
          active: true,
          openLeads: 3,
          newLeadsInMonth: 1,
          convertedLeads: 1,
          contractsInMonth: 1,
          paidContractsInMonth: 1,
          receivedInMonthCents: 3990,
        },
        {
          userId: "b",
          name: "B",
          active: false,
          openLeads: 1,
          newLeadsInMonth: 0,
          convertedLeads: 0,
          contractsInMonth: 0,
          paidContractsInMonth: 0,
          receivedInMonthCents: 0,
        },
      ],
    };
    expect(summarizeTeamPerformance(performance)).toEqual({
      activeSellers: 1,
      inactiveSellers: 1,
      openLeads: 4,
      unassignedOpenLeads: 2,
      paidContractsInMonth: 1,
      receivedInMonthCents: 3990,
    });
  });

  it("reads goals typed in Brazilian money format", () => {
    expect(parseMoneyToCents("5.000,00")).toBe(500000);
    expect(parseMoneyToCents("150")).toBe(15000);
    expect(parseMoneyToCents("12,5")).toBe(1250);
    expect(parseMoneyToCents("abc")).toBeNull();
    expect(parseMoneyToCents("5000.50")).toBe(500050);
    expect(parseMoneyToCents("R$ 1.234,56")).toBe(123456);
  });

  it("reads back the goal it pre-fills, never multiplying it by 100", () => {
    for (const cents of [500000, 123456, 99, 0, 10000000]) {
      expect(parseMoneyToCents(formatCentsForInput(cents))).toBe(cents);
    }
  });

  it("lets only open leads move", () => {
    expect(isReassignableLeadStatus("active")).toBe(true);
    expect(isReassignableLeadStatus("qualified")).toBe(true);
    expect(isReassignableLeadStatus("converted")).toBe(false);
    expect(isReassignableLeadStatus(null)).toBe(false);
  });

  it("translates server refusals into plain Portuguese", () => {
    expect(describeRevendaError(new Error("revenda_contract_type_required"))).toContain(
      "CLT ou MEI",
    );
    expect(describeRevendaError(new Error("algo inesperado"))).toBe("algo inesperado");
    expect(describeRevendaError(new Error("revenda_not_ready_for_sales"))).toContain(
      "liberada para vender",
    );
    expect(describeRevendaError(new Error("Sem acesso a unidade"))).toBe(
      "Seu usuário não tem acesso a esta franquia.",
    );
    expect(describeRevendaError(new Error("some_unknown_code"))).toBe(
      "Não foi possível concluir a ação.",
    );
  });
});

describe("franchise team and share migration contract", () => {
  it("keeps every new RPC closed to anon and service_role and open only to signed-in users", () => {
    for (const signature of [
      "public.eva_revenda_team_candidates(uuid,uuid)",
      "public.eva_revenda_team_member_set(uuid,uuid,uuid,boolean,text,text,text)",
      "public.eva_revenda_seller_goal_set(uuid,uuid,uuid,date,bigint,text,text)",
      "public.eva_revenda_seller_commission_statement(uuid,uuid,date)",
      "public.eva_seller_commission_preview(uuid,date)",
      "public.eva_revenda_reassign_lead(uuid,uuid,uuid,uuid,text,text)",
      "public.eva_revenda_team_performance(uuid,uuid,date)",
      "public.eva_revenda_share_statement(uuid,uuid,date)",
    ]) {
      expect(migration).toContain(
        `revoke all on function ${signature} from public,anon,service_role;`,
      );
      expect(migration).toContain(`grant execute on function ${signature} to authenticated;`);
    }
  });

  it("does not unpause posting, close, wallet credit or payout", () => {
    for (const fn of [
      "eva_finance_post_franchise_share",
      "eva_franchise_calculate_month_close",
      "eva_franchise_submit_month_close",
      "eva_franchise_submit_invoice",
      "eva_finance_block_unverified_franchise_wallet_credit",
      "eva_finance_block_unverified_franchise_payout",
    ]) {
      expect(migration).not.toContain(`function private.${fn}`);
      expect(migration).not.toContain(`function public.${fn}`);
    }
    expect(migration).not.toContain("insert into public.eva_finance_wallet_entries");
    expect(migration).not.toContain("insert into public.eva_finance_payouts");
    expect(migration).toContain("'payout',jsonb_build_object('status','paused'");
  });

  it("keeps the frozen share formula and only adds the offer fallback for lives", () => {
    expect(migration).toContain(
      "v_tax := round(v_receivable.gross_amount_cents*v_tax_ref.rate_bps/10000.0)::bigint;",
    );
    expect(migration).toContain("v_lsx := v_lives::bigint*v_ref.cost_per_life_cents;");
    expect(migration).toContain("v_share := round(v_base*3000/10000.0)::bigint;");
    expect(migration).toContain("on conflict(business_unit_id,payment_id) do nothing");
    expect(migration).toContain("on terms.offer_id=c.offer_id and terms.empresa_id=c.empresa_id");
  });

  it("attributes only leads a seller registers for themselves, never server inserts", () => {
    expect(migration).toContain(
      "if auth.uid() is null or new.assigned_seller_id is distinct from auth.uid()",
    );
    expect(migration).toContain("if v_count<>1 then return new; end if;");
  });

  it("lets only the owner or the unit leader manage the team, with CLT or MEI", () => {
    expect(migration).toContain("v_unit.franchise_owner_user_id=v_actor");
    expect(migration).toContain("revenda_contract_type_required");
    expect(migration).toContain("check (contract_type in ('CLT','MEI'))");
  });

  it("wraps the AI handoff without rewriting its production body", () => {
    expect(migration).toContain(
      "alter function public.create_crm_lead_for_transfer(uuid) rename to create_crm_lead_for_transfer_pipeline_rr;",
    );
    expect(migration).toContain("create_crm_lead_for_transfer has an unexpected signature");
    expect(migration).toContain(
      "grant execute on function public.create_crm_lead_for_transfer(uuid) to service_role;",
    );
    expect(migration).toContain("and u.revenda_sales_ready");
  });

  it("computes the seller commission as one monthly value in thirds, CLT above goal", () => {
    expect(migration).toContain(
      "case when c.billing_interval='annual' then 1 else 3 end as installment_count",
    );
    expect(migration).toContain(
      "when i.cancel_month is not null and i.due_month>=i.cancel_month then 'cancelled'",
    );
    expect(migration).toContain(
      "then greatest(0,least(r.monthly_value,r.production_before+r.monthly_value-r.sale_goal_cents))",
    );
    expect(migration).not.toContain("insert into public.eva_finance_commissions");
  });
});

describe("franchise screens", () => {
  it("wire the new team, lead and statement actions", () => {
    expect(revendaPage).toContain("useReassignRevendaLead");
    expect(revendaPage).toContain("FranchiseTeamPanel");
    expect(revendaPage).toContain("FranchiseSellerCommissionCard");
    expect(revendaPage).toContain("FranchiseShareStatementCard");
    expect(financePage).toContain("FranchiseShareStatementCard");
    expect(managementPage).toContain("RevendaAddSellerDialog");
    expect(revendaPage).toContain("o cliente aceita e paga no portal");
    expect(revendaPage).not.toContain("gera a cobrança (PIX)");
  });

  it("drops the finance cards that always showed zero or a fake status", () => {
    expect(financePage).not.toContain("debtBalanceCents");
    expect(financePage).not.toContain("Não verificados");
  });
});
