import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const legacyMigration = readFileSync(
  "supabase/migrations/20260809193000_eva_finance_v11_unified_core.sql",
  "utf8",
);
const gateMigration = readFileSync(
  "supabase/migrations/20261015065849_eva_franchise_share_verified_basis_gate.sql",
  "utf8",
);
const approvalsPage = readFileSync(
  "src/pages/v11/finance-operation/FinanceOperationPage.tsx",
  "utf8",
);
const closePage = readFileSync("src/pages/v11/FinanceMonthCloseControlV11Page.tsx", "utf8");
const franchiseHomePage = readFileSync("src/pages/v11/FranchiseHomeV11Page.tsx", "utf8");
const franchiseFinancePage = readFileSync("src/pages/v11/FranchiseFinanceV11Page.tsx", "utf8");
const autoModulePage = readFileSync("src/pages/v11/AutoModuleV11Page.tsx", "utf8");
const drePage = readFileSync("src/pages/v11/DreV11Page.tsx", "utf8");
const executivePage = readFileSync("src/pages/v11/ExecutiveBiV11Page.tsx", "utf8");
const financeManagementPage = readFileSync(
  "src/pages/v11/finance-workspace/FinanceManagementV11Page.tsx",
  "utf8",
);
const financeOverviewPage = readFileSync(
  "src/pages/v11/finance-workspace/FinanceOverviewV11Page.tsx",
  "utf8",
);
const financeBudgetPage = readFileSync(
  "src/pages/v11/finance-workspace/FinanceBudgetV11Page.tsx",
  "utf8",
);
const pendingNotice = readFileSync(
  "src/components/eva/FranchiseShareBasisPendingNotice.tsx",
  "utf8",
);

describe("franchise share verified-basis gate", () => {
  it("closes the legacy 30% accrual and month-close calculation until NF/LSX evidence is verified", () => {
    expect(legacyMigration).toContain(
      "round(greatest(v_receivable.net_amount_cents,0)*3000/10000.0)",
    );
    expect(legacyMigration).toContain(
      "private.eva_finance_apply_franchise_close_approval(v_request)",
    );
    expect(gateMigration).toMatch(
      /create or replace function private\.eva_franchise_accrue_share_for_payment\(p_payment_id uuid\)[\s\S]*?begin\s+return null;/,
    );
    expect(gateMigration).toContain(
      "create or replace function private.eva_finance_post_franchise_share(",
    );
    expect(gateMigration).toContain("'reason','FRANCHISE_SHARE_BASIS_PENDING_NF_LSX'");
    expect(gateMigration).not.toContain("insert into private.eva_finance_management_entries");
    expect(gateMigration).toContain(
      "create or replace function public.eva_franchise_calculate_month_close(",
    );
    expect(gateMigration).toContain(
      "create or replace function public.eva_franchise_submit_month_close(",
    );
    expect(gateMigration).toContain(
      "create or replace function public.eva_franchise_submit_invoice(",
    );
    expect(gateMigration.match(/FRANCHISE_SHARE_BASIS_PENDING_NF_LSX/g)).toHaveLength(7);
    expect(gateMigration).toContain("using errcode='P0001'");
  });

  it("prevents franchise wallet credits, releases, and payout records while preserving other approval kinds", () => {
    expect(gateMigration).toContain("new.source_franchise_closing_id is not null");
    expect(gateMigration).toContain("new.status in ('available','withdrawn')");
    expect(gateMigration).toContain("public.eva_finance_wallet_entries");
    expect(gateMigration).toContain("public.eva_finance_payouts");
    expect(gateMigration).toContain("set status='rejected'");
    expect(gateMigration).toContain("status in ('pending_approval','available')");
    expect(gateMigration).toContain("status in ('requested','approved')");
    expect(legacyMigration).toContain("if v_request.kind='receipt' then");
    expect(legacyMigration).toContain("elsif v_request.kind='expense' then");
    expect(legacyMigration).toContain(
      "else\n    v_subject_id:=private.eva_finance_apply_franchise_close_approval(v_request);",
    );
  });

  it("excludes legacy franchise-share entries from DRE aggregates without changing the immutable ledger", () => {
    expect(gateMigration).toContain("if new.source_entity_type='eva_franchise_share' then");
    expect(gateMigration).toContain("where entry.source_entity_type='eva_franchise_share'");
    expect(gateMigration).toContain("create or replace function public.eva_budget_vs_actual(");
    expect(gateMigration).toContain(
      "entry.source_entity_type is distinct from 'eva_franchise_share'",
    );
    expect(gateMigration).toContain("'franchiseShareBasisStatus', 'pending_verified_nf_lsx_basis'");
    expect(gateMigration).toContain(
      "signed_cents=aggregate.signed_cents-franchise_share_projection.signed_cents",
    );
    expect(gateMigration).toContain(
      "entry_count=greatest(aggregate.entry_count-franchise_share_projection.entry_count,0)",
    );
    expect(gateMigration).not.toContain("update private.eva_finance_management_entries");
    expect(gateMigration).not.toContain("delete from private.eva_finance_management_entries");
    expect(gateMigration).toContain("'dataQualityStatus', 'attention'");
    expect(gateMigration).toContain("'franchiseShareBasisStatus', 'pending_verified_nf_lsx_basis'");
    expect(gateMigration).toContain("'shareAccruedCents', null");
    expect(gateMigration).toContain("'sharePaidCents', null");
    expect(gateMigration).toContain("create or replace function public.eva_unit_360(");
    expect(gateMigration).toContain(
      "create or replace function public.eva_franchise_management_summary(",
    );
    expect(gateMigration).toContain(
      "create or replace function public.eva_business_units_summary(",
    );
    expect(gateMigration).toContain("'externalShareBps', null");
  });

  it("shows a pending verified basis and removes the franchise approval action", () => {
    expect(approvalsPage).toContain(
      "Base pendente de verificação: NF MobiMedical emitida e reconciliada",
    );
    expect(approvalsPage).toContain('item.kind !== "franchise_close"');
    expect(approvalsPage).toContain('"Base não verificada"');
    expect(closePage).toContain("participação de franquia de 30% está fora de operação");
    expect(closePage).toContain("aprovação e liberação permanecem bloqueadas");
  });

  it("masks unverified share amounts and labels DRE values as partial", () => {
    expect(franchiseHomePage).toContain('value="30% do lucro"');
    expect(franchiseHomePage).toContain("crédito e repasse pausados");
    expect(franchiseHomePage).not.toContain("formatMoneyCents(view.sharePendingCents)");
    expect(franchiseHomePage).not.toContain("formatMoneyCents(view.share.accruedCents)");
    expect(franchiseHomePage).not.toContain("formatMoneyCents(view.share.paidCents)");
    expect(franchiseFinancePage).not.toContain("formatMoneyCents(data.shareAccruedCents)");
    expect(franchiseFinancePage).not.toContain("formatMoneyCents(data.sharePaidCents)");
    expect(autoModulePage).toContain("function isPendingFranchiseShareKey(key: string)");
    expect(autoModulePage).toContain(
      'return /share/i.test(key) || key.toLowerCase() === "monthlyclosings";',
    );
    expect(drePage).toContain("Share de franquia pendente");
    expect(drePage).toContain('label="Resultado gerencial parcial"');
    expect(drePage).not.toContain('tone={data.managementResultCents >= 0 ? "success"');
    expect(executivePage).toContain("Base de revenda pendente");
    expect(executivePage).not.toContain('tone={data.dre.managementResultCents >= 0 ? "success"');
    expect(financeManagementPage).toContain('label="Resultado gerencial parcial"');
    expect(financeManagementPage).not.toContain('tone={margin >= 30 ? "success"');
    expect(financeOverviewPage).toContain('label="Resultado gerencial parcial"');
    expect(financeOverviewPage).not.toContain('tone={margin >= 30 ? "success"');
    expect(financeBudgetPage).toContain("FranchiseShareBasisPendingNotice");
    expect(financeBudgetPage).toContain('label={basisPending ? "Realizado parcial" : "Realizado"}');
    expect(financeBudgetPage).toContain('label={basisPending ? "Variação parcial" : "Variação"}');
    expect(financeBudgetPage).toContain('tone={basisPending ? "neutral"');
    expect(pendingNotice).toContain("referências aprovadas de imposto e de custo LSX");
    expect(pendingNotice).toContain("o repasse continuam pausados");
    expect(pendingNotice).toContain("NF da");
    expect(pendingNotice).toContain("não representam lucro");
  });
});
