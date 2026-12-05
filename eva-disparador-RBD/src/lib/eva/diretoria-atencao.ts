import { evaRpc } from "@/integrations/supabase/rpc";

/**
 * Contagens de atenção da Diretoria (public.eva_diretoria_atencao): cortesia, degustação,
 * carência, notas fiscais e chips aquecendo. Só números, sem dado pessoal. Leitura apenas.
 */
export type DiretoriaAtencao = {
  generatedAt: string | null;
  courtesy: { active: number; ending7d: number; paidExternally: number; alertsOpen: number };
  trial: { active: number; waitingPortal: number; identityReview: number };
  overdue: { graceDays: number; inGrace: number; suspended: number };
  nfse: { error: number; pending: number; issuedMonth: number };
  chips: { warming: number; active: number; quarantine: number };
  dataQualityOpen: number;
  /** Alertas abertos da conciliação de hora em hora (Asaas × contratos × LSX). */
  financeReconciliation: { open: number; blocking: number; errors: number };
};

const rec = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};

const num = (value: unknown): number => {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
};

export function parseDiretoriaAtencao(raw: unknown): DiretoriaAtencao {
  const root = rec(raw);
  const courtesy = rec(root.courtesy);
  const trial = rec(root.trial);
  const overdue = rec(root.overdue);
  const nfse = rec(root.nfse);
  const chips = rec(root.chips);
  const reconciliation = rec(root.finance_reconciliation);
  return {
    generatedAt: typeof root.generated_at === "string" ? root.generated_at : null,
    courtesy: {
      active: num(courtesy.active),
      ending7d: num(courtesy.ending_7d),
      paidExternally: num(courtesy.paid_externally),
      alertsOpen: num(courtesy.alerts_open),
    },
    trial: {
      active: num(trial.active),
      waitingPortal: num(trial.waiting_portal),
      identityReview: num(trial.identity_review),
    },
    overdue: {
      graceDays: num(overdue.grace_days) || 10,
      inGrace: num(overdue.in_grace),
      suspended: num(overdue.suspended),
    },
    nfse: {
      error: num(nfse.error),
      pending: num(nfse.pending),
      issuedMonth: num(nfse.issued_month),
    },
    chips: {
      warming: num(chips.warming),
      active: num(chips.active),
      quarantine: num(chips.quarantine),
    },
    // Os alertas da conciliação já têm item próprio: não entram de novo em "pendências de dados".
    dataQualityOpen: Math.max(num(root.data_quality_open) - num(reconciliation.open), 0),
    financeReconciliation: {
      open: num(reconciliation.open),
      blocking: num(reconciliation.blocking),
      errors: num(reconciliation.errors),
    },
  };
}

export async function fetchDiretoriaAtencao(empresaId: string): Promise<DiretoriaAtencao> {
  const { data, error } = await evaRpc("eva_diretoria_atencao", { p_empresa_id: empresaId });
  if (error) throw new Error(error.message);
  return parseDiretoriaAtencao(data);
}
