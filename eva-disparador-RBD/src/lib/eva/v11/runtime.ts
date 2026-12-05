export const EVA_V11_CAPABILITIES = [
  "*",
  "executive.read",
  "org.read",
  "org.manage",
  "hr.read",
  "hr.manage",
  "hr.compensation.read",
  "hr.compensation.manage",
  "hr.payroll.manage",
  "goals.read",
  "goals.manage",
  "sales.workspace.read",
  "sales.claim",
  "sales.followup.manage",
  "sales.proposal.manage",
  "sales.pipeline.manage",
  "sales.discount.approve",
  "sales.credit.manage",
  "finance.management.read",
  "finance.management.manage",
  "finance.dre.read",
  "finance.centers.read",
  "finance.centers.manage",
  "finance.units.read",
  "finance.units.manage",
  "finance.payables.manage",
  "finance.receivables.read",
  "finance.debt.read",
  "finance.debt.manage",
  "finance.cash.read",
  "finance.budget.read",
  "finance.budget.manage",
  "finance.planning.read",
  "finance.planning.manage",
  "finance.closing.manage",
  "finance.payout.manage",
  "franchise.read.all",
  "franchise.manage",
  "franchise.own.read",
  "franchise.finance.own.read",
  "franchise.finance.own.manage",
  "franchise.bi.own.read",
  "bi.executive.read",
  "bi.finance.read",
  "legal.tenders.read",
  "legal.tenders.manage",
  "legal.tenders.commission.manage",
  "integrations.read",
  "integrations.salvy.manage",
  "product.mobipedidos.launch",
  "orchestration.read",
  "academy.learn",
  "academy.team.read",
  "academy.franchise.read",
  "academy.company.read",
  "academy.content.propose",
  "academy.content.publish",
  // Encerrar pelo CRM o pronto atendimento na fila (20261031232910).
  "clinic.pa.cancel",
] as const;

export type EvaV11Capability = (typeof EVA_V11_CAPABILITIES)[number];

export const EVA_V11_FEATURE_FLAGS = [
  "eva.seller_workspace",
  "eva.executive_management",
  "eva.team_management",
  "eva.hr",
  "eva.goals",
  "eva.franchise_management",
  "eva.executive_bi",
  "eva.finance_management",
  "eva.finance_dre",
  "eva.finance_centers",
  "eva.finance_units",
  "eva.finance_debt",
  "eva.finance_cash",
  "eva.finance_budget",
  "eva.finance_planning",
  "eva.franchise_workspace",
  "eva.franchise_finance",
  "eva.franchise_bi",
  "eva.legal_tenders",
  "eva.queue_kernel",
  "eva.voice_transcription",
  "eva.integrations_center",
  "eva.orchestration_center",
  "eva.clevel_unified_shell",
  "eva.diretoria_historico_acoes",
  "eva.conversation_insights",
  "eva.franquia_equipe",
  "eva.agentes_editor_natural",
  "eva.blacklist_eva",
  "eva.flow_painel_passo",
  "eva.flow_editar_natural",
  "eva.flow_galeria_modelos",
  "eva.flow_teste_numero",
  "eva.api_manager",
  "eva.vender_v1",
  "eva.vender_campo",
  "eva.produtos_instancias",
  "eva.login_unico_contexto",
] as const;

export type EvaV11FeatureFlag = (typeof EVA_V11_FEATURE_FLAGS)[number];

export type EvaV11RuntimeContext = {
  userId: string;
  empresaId: string;
  roles: string[];
  positionKeys: string[];
  capabilities: string[];
  businessUnitIds: string[];
  primaryBusinessUnitId: string | null;
  featureFlags: Partial<Record<EvaV11FeatureFlag, boolean>> & Record<string, boolean>;
  ownerCLevel?: boolean;
  degraded?: boolean;
};

export function hasEvaV11Capability(
  context: EvaV11RuntimeContext | null | undefined,
  required?: string,
) {
  if (!required) return true;
  if (!context) return false;
  if (context.capabilities.includes("*") || context.capabilities.includes(required)) return true;
  return (
    context.roles.includes("c_level") &&
    ["academy.company.read", "academy.content.propose", "academy.content.publish"].includes(
      required,
    )
  );
}

export function hasEvaV11Flag(context: EvaV11RuntimeContext | null | undefined, flag: string) {
  return Boolean(context?.featureFlags?.[flag]);
}
