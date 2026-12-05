// MobiMedical / LSX como fornecedor (Integrações → ?i=lsx). A tela só lê o JSON da RPC
// eva_lsx_supplier_status (contagens, datas e códigos fixos, nunca dado de paciente) e liga ou
// desliga uma chave por vez com eva_lsx_supplier_set_flag (Diretoria, com motivo).
import { evaRpc } from "@/integrations/supabase/rpc";
import { CLIENT_STATUS_LABEL, isClientStatus } from "@/components/eva/ds/client-status";

export type LsxRoutineKey =
  | "status_autoapply"
  | "profile_mirror"
  | "patient_import"
  | "profile_import"
  | "courtesy_sync"
  | "trial_sync"
  | "daily_reconciliation";

export type LsxRoutine = {
  key: LsxRoutineKey;
  flagKey: string;
  enabled: boolean;
  flagUpdatedAt: string | null;
  lastRunAt: string | null;
  openFailures: number;
  pending: number;
};

export type LsxLivesRow = {
  eva: number;
  lsxActive: number;
  lsxInactive: number;
  lsxUnknown: number;
};

/** Próxima fatura da LSX: greatest(mínimo, vidas × valor por vida), vence no dia 25. */
export type LsxInvoice = {
  /** Mês de uso (AAAA-MM-01) que a fatura cobra. */
  competenceMonth: string;
  dueDate: string;
  dueDay: number;
  amountCents: number | null;
  variableCents: number | null;
  minimumCents: number | null;
  minimumApplied: boolean;
  posted: boolean;
  /** Status da conta a pagar do mês (pending, approved, paid, cancelled); null = ainda não gerada. */
  payableStatus: string | null;
};

export type LsxSupplierStatus = {
  empresaId: string;
  diretoria: boolean;
  generatedAt: string | null;
  routines: LsxRoutine[];
  lastSyncAt: string | null;
  lastImport: {
    mode: "DRY_RUN" | "APPLY";
    status: string;
    finishedAt: string | null;
    providerCount: number | null;
    missingCount: number | null;
    pagesRead: number;
  } | null;
  lives: {
    byStatus: Record<string, LsxLivesRow>;
    bound: number;
    evaActive: number;
    lsxActive: number;
    lsxInactive: number;
    lsxUnknown: number;
    divergent: number;
    truncated: boolean;
  };
  cost: {
    coveredLives: number;
    tier: {
      tierCode: string;
      minLives: number;
      maxLives: number | null;
      costPerLifeCents: number;
      effectiveFrom: string;
    } | null;
    estimatedMonthlyCents: number | null;
    /** Fatura mínima da LSX; null enquanto a Diretoria não cadastra o mínimo (flag desligada). */
    invoice: LsxInvoice | null;
  };
  reconciliation: { reportDate: string; generatedAt: string | null; lsxDivergences: number } | null;
  failures: Array<{ source: string; code: string; at: string | null }>;
};

const ROUTINE_KEYS: readonly LsxRoutineKey[] = [
  "status_autoapply",
  "profile_mirror",
  "patient_import",
  "profile_import",
  "courtesy_sync",
  "trial_sync",
  "daily_reconciliation",
];

const rec = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
const num = (value: unknown, fallback = 0): number => {
  const n = typeof value === "string" ? Number(value) : value;
  return typeof n === "number" && Number.isFinite(n) ? n : fallback;
};
const nullableNum = (value: unknown): number | null =>
  value === null || value === undefined ? null : num(value);
const text = (value: unknown): string | null =>
  typeof value === "string" && value.length > 0 ? value : null;

function parseInvoice(value: unknown): LsxInvoice | null {
  const raw = rec(value);
  const competenceMonth = text(raw.competenceMonth);
  const dueDate = text(raw.dueDate);
  if (!competenceMonth || !dueDate) return null;
  return {
    competenceMonth,
    dueDate,
    dueDay: num(raw.dueDay, 25),
    amountCents: nullableNum(raw.amountCents),
    variableCents: nullableNum(raw.variableCents),
    minimumCents: nullableNum(raw.minimumCents),
    minimumApplied: raw.minimumApplied === true,
    posted: raw.posted === true,
    payableStatus: text(raw.payableStatus),
  };
}

export async function refreshLsxInvoicePayables(empresaId: string) {
  const { error } = await evaRpc("eva_lsx_invoice_payables_refresh", {
    p_empresa_id: empresaId,
  });
  if (error) throw lsxSupplierError(error);
}

const PAYABLE_STATUS_LABEL: Record<string, string> = {
  pending: "Em contas a pagar",
  approved: "Aprovada em contas a pagar",
  paid: "Paga",
  cancelled: "Cancelada em contas a pagar",
};

export function payableStatusLabel(status: string | null): string {
  if (!status) return "Ainda não está em contas a pagar";
  return PAYABLE_STATUS_LABEL[status] ?? "Em contas a pagar";
}

export function parseLsxSupplierStatus(raw: unknown): LsxSupplierStatus {
  const root = rec(raw);
  const routines: LsxRoutine[] = [];
  for (const item of Array.isArray(root.routines) ? root.routines : []) {
    const r = rec(item);
    const key = r.key as LsxRoutineKey;
    const flagKey = text(r.flagKey);
    if (!ROUTINE_KEYS.includes(key) || !flagKey) continue;
    routines.push({
      key,
      flagKey,
      enabled: r.enabled === true,
      flagUpdatedAt: text(r.flagUpdatedAt),
      lastRunAt: text(r.lastRunAt),
      openFailures: num(r.openFailures),
      pending: num(r.pending),
    });
  }
  const livesRaw = rec(root.lives);
  const byStatus: Record<string, LsxLivesRow> = {};
  for (const [status, value] of Object.entries(rec(livesRaw.byStatus))) {
    const row = rec(value);
    byStatus[status] = {
      eva: num(row.eva),
      lsxActive: num(row.lsxActive),
      lsxInactive: num(row.lsxInactive),
      lsxUnknown: num(row.lsxUnknown),
    };
  }
  const costRaw = rec(root.cost);
  const tierRaw = costRaw.tier ? rec(costRaw.tier) : null;
  const importRaw = root.lastImport ? rec(root.lastImport) : null;
  const reconRaw = root.reconciliation ? rec(root.reconciliation) : null;
  return {
    empresaId: text(root.empresaId) ?? "",
    diretoria: root.diretoria === true,
    generatedAt: text(root.generatedAt),
    routines,
    lastSyncAt: text(root.lastSyncAt),
    lastImport: importRaw
      ? {
          mode: importRaw.mode === "APPLY" ? "APPLY" : "DRY_RUN",
          status: text(importRaw.status) ?? "",
          finishedAt: text(importRaw.finishedAt),
          providerCount: nullableNum(importRaw.providerCount),
          missingCount: nullableNum(importRaw.missingCount),
          pagesRead: num(importRaw.pagesRead),
        }
      : null,
    lives: {
      byStatus,
      bound: num(livesRaw.bound),
      evaActive: num(livesRaw.evaActive),
      lsxActive: num(livesRaw.lsxActive),
      lsxInactive: num(livesRaw.lsxInactive),
      lsxUnknown: num(livesRaw.lsxUnknown),
      divergent: num(livesRaw.divergent),
      truncated: livesRaw.truncated === true,
    },
    cost: {
      coveredLives: num(costRaw.coveredLives),
      tier: tierRaw
        ? {
            tierCode: text(tierRaw.tierCode) ?? "",
            minLives: num(tierRaw.minLives),
            maxLives: nullableNum(tierRaw.maxLives),
            costPerLifeCents: num(tierRaw.costPerLifeCents),
            effectiveFrom: text(tierRaw.effectiveFrom) ?? "",
          }
        : null,
      estimatedMonthlyCents: nullableNum(costRaw.estimatedMonthlyCents),
      invoice: parseInvoice(costRaw.invoice),
    },
    reconciliation: reconRaw
      ? {
          reportDate: text(reconRaw.reportDate) ?? "",
          generatedAt: text(reconRaw.generatedAt),
          lsxDivergences: num(reconRaw.lsxDivergences),
        }
      : null,
    failures: (Array.isArray(root.failures) ? root.failures : []).map((item) => {
      const f = rec(item);
      return { source: text(f.source) ?? "", code: text(f.code) ?? "", at: text(f.at) };
    }),
  };
}

// ── Textos (PT-BR simples, sem nome de variável) ────────────────────────────────────────

export const ROUTINE_INFO: Record<LsxRoutineKey, { title: string; description: string }> = {
  status_autoapply: {
    title: "Ativar e suspender sozinha",
    description:
      "Quando o status do cliente muda na Eva, a LSX ativa ou suspende o paciente em poucos minutos.",
  },
  profile_mirror: {
    title: "Espelhar nome, e-mail e telefone",
    description: "A Eva é a fonte do cadastro: o que muda aqui é copiado para a LSX.",
  },
  patient_import: {
    title: "Importar pacientes da LSX",
    description:
      "Traz os pacientes que já existem na LSX. Desligada, só simula e conta, sem gravar nada.",
  },
  profile_import: {
    title: "Trazer o cadastro na importação",
    description: "Na importação, aproveita nome, e-mail e telefone que a LSX já tem.",
  },
  courtesy_sync: {
    title: "Cortesia na LSX",
    description: "Liga e desliga a cortesia dos pacientes e avisa a LSX.",
  },
  trial_sync: {
    title: "Degustação na LSX",
    description: "Libera a consulta de degustação do paciente novo na LSX.",
  },
  daily_reconciliation: {
    title: "Conciliação diária",
    description:
      "Compara contratos, pagamentos e LSX todo dia e abre um alerta para cada diferença.",
  },
};

export const SPECIALTIES_ROUTINE = {
  title: "Especialidades, médicos e horários",
  description:
    "Vêm direto da LSX, em um só lugar, para o portal, o agente e a agenda. Sempre ligada: não tem chave.",
};

const FAILURE_SOURCE: Record<string, string> = {
  courtesy: "Cortesia",
  mirror: "Espelho do cadastro",
  import: "Importação",
  sync: "Ativação e suspensão",
};

const FAILURE_CODE: Record<string, string> = {
  sync_unknown: "Sem resposta da LSX; a Eva vai tentar de novo",
  courtesy_sync_failed: "Não foi possível avisar a LSX",
  profile_mirror_failed: "Não foi possível copiar o cadastro",
  import_failed: "A importação parou",
  lsx_unavailable: "A LSX está fora do ar ou instável",
  lsx_refused: "A LSX recusou o pedido",
  lsx_not_configured: "A chave de acesso da LSX não está cadastrada",
  provider_rate_limited: "A LSX pediu uma pausa",
  provider_unreachable: "A Eva não conseguiu falar com a LSX",
};

export function failureSourceLabel(source: string): string {
  return FAILURE_SOURCE[source] ?? "LSX";
}

/** Código fixo → frase em português; o que não conhecemos vira uma frase genérica. */
export function failureText(code: string): string {
  if (FAILURE_CODE[code]) return FAILURE_CODE[code];
  if (/refused|forbidden|denied/.test(code)) return "A LSX recusou o pedido";
  if (/unavailable|unreachable|timeout|rate_limited/.test(code)) return "A LSX não respondeu agora";
  return "Falha sem descrição conhecida";
}

export type RoutineState = { label: string; tone: "success" | "warning" | "danger" | "neutral" };

/** Estado em uma palavra: o que a pessoa precisa saber antes de mexer na chave. */
export function routineState(routine: LsxRoutine): RoutineState {
  if (!routine.enabled) {
    return routine.key === "patient_import"
      ? { label: "Só simulação", tone: "neutral" }
      : { label: "Desligada", tone: "neutral" };
  }
  if (routine.openFailures > 0) return { label: "Ligada, com falhas", tone: "danger" };
  if (routine.pending > 0) return { label: "Ligada, com fila", tone: "warning" };
  return { label: "Ligada", tone: "success" };
}

/** Linha da tabela de vidas: rótulo do status único (ou "Sem status"). */
export function livesStatusLabel(status: string): string {
  return isClientStatus(status) ? CLIENT_STATUS_LABEL[status] : "Sem status";
}

// ── Chamadas ─────────────────────────────────────────────────────────────────────────────
const ERRORS: Record<string, string> = {
  lsx_supplier_forbidden: "Você não tem acesso a esta tela.",
  ads_integrations_diretoria_required: "Só a Diretoria liga e desliga as rotinas da LSX.",
  ads_integrations_reason_required: "Escreva o motivo (pelo menos 5 letras).",
  lsx_supplier_unknown_flag: "Essa rotina não pode ser alterada por aqui.",
};

export function lsxSupplierError(error: { message?: string } | null): Error {
  const code = /(lsx_supplier|ads_integrations)_[a-z_]+/.exec(error?.message ?? "")?.[0] ?? "";
  return new Error(ERRORS[code] ?? "Não foi possível concluir agora. Tente de novo.");
}

export async function fetchLsxSupplierStatus(empresaId: string): Promise<LsxSupplierStatus> {
  const { data, error } = await evaRpc("eva_lsx_supplier_status", { p_empresa_id: empresaId });
  if (error) throw lsxSupplierError(error);
  return parseLsxSupplierStatus(data);
}

/** Mínimo do contrato: 500 vidas × R$ 6,90 por vida. Só preenche o formulário; quem grava é a Diretoria. */
export const LSX_CONTRACT_MINIMUM_LIVES = 500;
export const LSX_CONTRACT_COST_PER_LIFE_CENTS = 690;
export const LSX_INVOICE_DUE_DAY = 25;

export async function setupLsxMinimumInvoice(input: {
  empresaId: string;
  monthlyMinimumCents: number;
  effectiveFrom: string;
  dueDay: number;
  reason: string;
}) {
  const { error } = await evaRpc("eva_lsx_minimum_invoice_setup", {
    p_empresa_id: input.empresaId,
    p_monthly_minimum_cents: input.monthlyMinimumCents,
    p_effective_from: input.effectiveFrom,
    p_due_day: input.dueDay,
    p_reason: input.reason.trim(),
  });
  if (error) throw lsxSupplierError(error);
}

/** "2026-10-01" → "outubro de 2026". */
export function invoiceMonthLabel(competenceMonth: string): string {
  const [year, month] = competenceMonth.split("-").map(Number);
  if (!year || !month) return competenceMonth;
  return new Intl.DateTimeFormat("pt-BR", {
    month: "long",
    year: "numeric",
    timeZone: "UTC",
  }).format(new Date(Date.UTC(year, month - 1, 1)));
}

/** "2026-11-25" → "25/11/2026". */
export function invoiceDueLabel(dueDate: string): string {
  const [year, month, day] = dueDate.split("-");
  return year && month && day ? `${day}/${month}/${year}` : dueDate;
}

export async function setLsxRoutineFlag(input: {
  empresaId: string;
  flagKey: string;
  enabled: boolean;
  reason: string;
}) {
  const { error } = await evaRpc("eva_lsx_supplier_set_flag", {
    p_empresa_id: input.empresaId,
    p_flag_key: input.flagKey,
    p_enabled: input.enabled,
    p_reason: input.reason.trim(),
  });
  if (error) throw lsxSupplierError(error);
}
