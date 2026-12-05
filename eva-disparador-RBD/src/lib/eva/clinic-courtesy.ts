import { supabase } from "@/integrations/supabase/client";
import { evaRpc, type EvaRpcArgsParam, type EvaRpcName } from "@/integrations/supabase/rpc";

// "Cortesia 30 dias" MobiMedical (20261024270200), a Diretoria plan since
// 20261026200100. The database authorizes the C-Level, records every change in
// the courtesy ledger and never creates a charge; this module calls the RPCs,
// asks the Edge eva-clinic-courtesy-lsx-sync to apply the change in LSX at once,
// and parses what they return.

export type ClinicCourtesyStatus = "ATIVA" | "ENCERRADA" | "CONVERTIDA" | "CANCELADA";

export type ClinicCourtesy = {
  courtesyId: string;
  clientId: string;
  status: ClinicCourtesyStatus;
  /** ATIVA whose date passed reads ENCERRADA. */
  effectiveStatus: ClinicCourtesyStatus;
  expired: boolean;
  startsAt: string;
  endsAt: string;
  /** Last day of access (Sao Paulo), YYYY-MM-DD. */
  lastDay: string;
  reason: string;
  testAccount: boolean;
  closeReason: string | null;
  cpfMasked: string | null;
  /** "Paga por fora (sem cobrança pela Eva)": no end date, access kept (20261026490100). */
  paidExternally: boolean;
  /** Real last day after the Diretoria alert rule; null while paid externally or held for the alert. */
  effectiveLastDay: string | null;
  /** When the Diretoria was alerted about this end date (7 days before). */
  expiryAlertAt: string | null;
};

export type ClinicCourtesyClientRow = {
  clientId: string;
  financialStatus: string | null;
  billingMode: string | null;
  /** The live finance state comes from this 30-day courtesy. */
  courtesyGoverns: boolean;
  courtesy: ClinicCourtesy | null;
  lsx: ClinicCourtesyLsx | null;
};

/** Last LSX job of the client (only patients imported from LSX and not stamped yet). */
export type ClinicCourtesyLsx = {
  status: "READY" | "CLAIMED" | "VERIFIED" | "FAILED" | "REVIEW";
  active: boolean;
  code: string | null;
  updatedAt: string;
};

export type ClinicCourtesyDetail = {
  enabled: boolean;
  courtesy: ClinicCourtesy | null;
  financialStatus: string | null;
  ownPlan: boolean;
  lsx: ClinicCourtesyLsx | null;
  history: Array<{ action: string; statusAfter: string; reason: string; occurredAt: string }>;
};

const STATUSES: ClinicCourtesyStatus[] = ["ATIVA", "ENCERRADA", "CONVERTIDA", "CANCELADA"];
const isStatus = (value: unknown): value is ClinicCourtesyStatus =>
  typeof value === "string" && (STATUSES as string[]).includes(value);

type RpcResult = { data: unknown; error: unknown };

export class ClinicCourtesyError extends Error {}

async function invoke<N extends EvaRpcName>(
  name: N,
  ...rest: EvaRpcArgsParam<N>
): Promise<unknown> {
  const { data, error } = await evaRpc(name, ...rest);
  if (error) {
    const message =
      error &&
      typeof error === "object" &&
      typeof (error as { message?: unknown }).message === "string"
        ? (error as { message: string }).message
        : "rpc_failed";
    throw new ClinicCourtesyError(message);
  }
  return data;
}

export function parseClinicCourtesy(value: unknown): ClinicCourtesy | null {
  if (!value || typeof value !== "object") return null;
  const row = value as Record<string, unknown>;
  if (
    typeof row.courtesyId !== "string" ||
    typeof row.clientId !== "string" ||
    !isStatus(row.status) ||
    !isStatus(row.effectiveStatus) ||
    typeof row.endsAt !== "string" ||
    typeof row.lastDay !== "string" ||
    !/^\d{4}-\d{2}-\d{2}$/.test(row.lastDay)
  )
    return null;
  return {
    courtesyId: row.courtesyId,
    clientId: row.clientId,
    status: row.status,
    effectiveStatus: row.effectiveStatus,
    expired: row.expired === true,
    startsAt: typeof row.startsAt === "string" ? row.startsAt : "",
    endsAt: row.endsAt,
    lastDay: row.lastDay,
    reason: typeof row.reason === "string" ? row.reason : "",
    testAccount: row.testAccount === true,
    closeReason: typeof row.closeReason === "string" ? row.closeReason : null,
    cpfMasked:
      typeof row.cpfMasked === "string" && /^\*\*\*\.\*\*\*\.\*\*\*-\d{2}$/.test(row.cpfMasked)
        ? row.cpfMasked
        : null,
    paidExternally: row.paidExternally === true,
    effectiveLastDay:
      typeof row.effectiveLastDay === "string" && /^\d{4}-\d{2}-\d{2}$/.test(row.effectiveLastDay)
        ? row.effectiveLastDay
        : null,
    expiryAlertAt: typeof row.expiryAlertAt === "string" ? row.expiryAlertAt : null,
  };
}

const LSX_STATUSES = ["READY", "CLAIMED", "VERIFIED", "FAILED", "REVIEW"];

export function parseClinicCourtesyLsx(value: unknown): ClinicCourtesyLsx | null {
  if (!value || typeof value !== "object") return null;
  const row = value as Record<string, unknown>;
  if (typeof row.status !== "string" || !LSX_STATUSES.includes(row.status)) return null;
  return {
    status: row.status as ClinicCourtesyLsx["status"],
    active: row.active === true,
    code: typeof row.code === "string" ? row.code : null,
    updatedAt: typeof row.updatedAt === "string" ? row.updatedAt : "",
  };
}

/** The courtesy is on now (active and before its end). */
export function courtesyIsOn(courtesy: ClinicCourtesy | null | undefined) {
  return courtesy?.effectiveStatus === "ATIVA";
}

/** Last day of access: the effective end (alert rule) when known, else the nominal one. */
export function courtesyLastDay(courtesy: ClinicCourtesy) {
  return courtesy.effectiveLastDay ?? courtesy.lastDay;
}

/** "Cortesia até DD/MM", "Paga por fora (sem cobrança pela Eva)" or "Sem cortesia". */
export function courtesyStatusText(courtesy: ClinicCourtesy | null | undefined) {
  if (!courtesy || !courtesyIsOn(courtesy)) return "Sem cortesia";
  if (courtesy.paidExternally) return "Paga por fora (sem cobrança pela Eva)";
  return `Cortesia até ${courtesyDay(courtesyLastDay(courtesy))}`;
}

const LSX_CODE_TEXT: Record<string, string> = {
  lsx_suspension_manual_review: "inativar à mão na LSX",
  lsx_status_toggle_forbidden: "a LSX não deixou mudar o status",
  lsx_patient_dependent: "é dependente na LSX, revisar à mão",
  lsx_patient_not_found: "paciente não encontrado na LSX",
  lsx_patient_identity_drift: "CPF na LSX não confere",
  lsx_patient_marked_other_client: "paciente da LSX ligado a outro cliente",
};

/** One line about LSX for the Diretoria. */
export function lsxStatusText(lsx: ClinicCourtesyLsx | null | undefined) {
  if (!lsx) return null;
  const target = lsx.active ? "ativar" : "inativar";
  if (lsx.status === "VERIFIED") return lsx.active ? "Ativo na LSX" : "Inativo na LSX";
  if (lsx.status === "READY" || lsx.status === "CLAIMED") return `LSX: aguardando ${target}`;
  const why = (lsx.code && LSX_CODE_TEXT[lsx.code]) || lsx.code || "erro";
  return `LSX: não deu para ${target} (${why})`;
}

/** DD/MM of a YYYY-MM-DD day, without time-zone conversion. */
export function courtesyDay(day: string) {
  const [, month, date] = day.split("-");
  return `${date}/${month}`;
}

export type CourtesyBadge = {
  label: string;
  tone: "success" | "warning" | "neutral" | "danger" | "info";
};

/**
 * Finance badge for the client list: "Cortesia até DD/MM" is never shown as
 * "Pagante". A real payer (own plan or staff courtesy) keeps "Pagante".
 */
export function clinicCourtesyBadges(row: ClinicCourtesyClientRow | undefined): CourtesyBadge[] {
  if (!row) return [];
  const badges: CourtesyBadge[] = [];
  const courtesy = row.courtesy;
  if (courtesy && row.courtesyGoverns && row.financialStatus === "PAGANTE")
    badges.push({ label: courtesyStatusText(courtesy), tone: "info" });
  else if (row.financialStatus === "PAGANTE") badges.push({ label: "Pagante", tone: "success" });
  else if (row.financialStatus === "ATRASADO") badges.push({ label: "Em atraso", tone: "warning" });
  else if (courtesy?.effectiveStatus === "CONVERTIDA")
    badges.push({ label: "Cortesia convertida em cobrança", tone: "neutral" });
  else if (courtesy?.effectiveStatus === "ENCERRADA" || courtesy?.effectiveStatus === "CANCELADA")
    badges.push({
      label: `Cortesia encerrada em ${courtesyDay(courtesy.lastDay)}`,
      tone: "neutral",
    });
  if (courtesy?.testAccount) badges.push({ label: "Teste", tone: "warning" });
  return badges;
}

/** Courtesy and finance status of up to 500 clients; null when not the C-Level. */
export async function fetchClinicCourtesyClients(
  empresaId: string,
  clientIds: string[],
): Promise<Map<string, ClinicCourtesyClientRow> | null> {
  if (!clientIds.length) return new Map();
  const data = (await invoke("eva_clinic_courtesy_list", {
    p_empresa: empresaId,
    p_client_ids: clientIds.slice(0, 500),
  })) as Record<string, unknown> | null;
  if (!data || data.allowed !== true || !Array.isArray(data.clients)) return null;
  const rows = new Map<string, ClinicCourtesyClientRow>();
  for (const item of data.clients) {
    if (!item || typeof item !== "object") continue;
    const row = item as Record<string, unknown>;
    if (typeof row.clientId !== "string") continue;
    rows.set(row.clientId, {
      clientId: row.clientId,
      financialStatus: typeof row.financialStatus === "string" ? row.financialStatus : null,
      billingMode: typeof row.billingMode === "string" ? row.billingMode : null,
      courtesyGoverns: row.courtesyGoverns === true,
      courtesy: parseClinicCourtesy(row.courtesy),
      lsx: parseClinicCourtesyLsx(row.lsx),
    });
  }
  return rows;
}

export type ClinicCourtesyImported = ClinicCourtesyClientRow & { name: string };

/** Patients imported from LSX, for the batch action; null when not the Diretoria. */
export async function fetchClinicCourtesyImported(
  empresaId: string,
): Promise<ClinicCourtesyImported[] | null> {
  const data = (await invoke("eva_clinic_courtesy_imported", {
    p_empresa: empresaId,
  })) as Record<string, unknown> | null;
  if (!data || data.allowed !== true || !Array.isArray(data.clients)) return null;
  return data.clients.flatMap((item) => {
    if (!item || typeof item !== "object") return [];
    const row = item as Record<string, unknown>;
    if (typeof row.clientId !== "string") return [];
    return [
      {
        clientId: row.clientId,
        name: typeof row.name === "string" ? row.name : "Paciente",
        financialStatus: typeof row.financialStatus === "string" ? row.financialStatus : null,
        billingMode: typeof row.billingMode === "string" ? row.billingMode : null,
        courtesyGoverns: row.courtesyGoverns === true,
        courtesy: parseClinicCourtesy(row.courtesy),
        lsx: parseClinicCourtesyLsx(row.lsx),
      },
    ];
  });
}

export type ClinicCourtesySetOutcome =
  | "GRANTED"
  | "EXISTING"
  | "REVOKED"
  | "ALREADY_OFF"
  | "SKIPPED"
  | "NOT_FOUND";

export type ClinicCourtesySetResult = {
  results: Array<{
    clientId: string;
    outcome: ClinicCourtesySetOutcome;
    skipReason: string | null;
    lsx: string | null;
  }>;
  lsxQueued: number;
  /** true: applied in LSX now; false: LSX gates off (the worker applies later); null: not asked. */
  lsxApplied: boolean | null;
};

type FunctionsClient = {
  invoke(name: string, options: { body: unknown }): Promise<RpcResult>;
};

/** Asks the Edge to apply the queued courtesy changes in LSX now. Never throws. */
export async function syncClinicCourtesyLsx(): Promise<boolean | null> {
  try {
    const functions = (supabase as unknown as { functions?: FunctionsClient }).functions;
    if (!functions) return null;
    const { data, error } = await functions.invoke("eva-clinic-courtesy-lsx-sync", { body: {} });
    if (error) return null;
    return (data as { lsxEnabled?: unknown } | null)?.lsxEnabled === true;
  } catch {
    return null;
  }
}

/** Diretoria: turns the courtesy on (1 to 100 clients) or off (one client) and syncs LSX. */
export async function setClinicCourtesy(
  empresaId: string,
  clientIds: string[],
  enabled: boolean,
  reason: string,
  days = 30,
): Promise<ClinicCourtesySetResult> {
  const data = (await invoke("eva_clinic_courtesy_set", {
    p_empresa: empresaId,
    p_client_ids: clientIds,
    p_enabled: enabled,
    p_reason: reason,
    p_days: days,
  })) as Record<string, unknown> | null;
  const results = (Array.isArray(data?.results) ? data.results : []).flatMap((item) => {
    if (!item || typeof item !== "object") return [];
    const row = item as Record<string, unknown>;
    return typeof row.clientId === "string" && typeof row.outcome === "string"
      ? [
          {
            clientId: row.clientId,
            outcome: row.outcome as ClinicCourtesySetOutcome,
            skipReason: typeof row.skipReason === "string" ? row.skipReason : null,
            lsx: typeof row.lsx === "string" ? row.lsx : null,
          },
        ]
      : [];
  });
  const lsxQueued = typeof data?.lsxQueued === "number" ? data.lsxQueued : 0;
  const needsSync = lsxQueued > 0 || results.some((row) => row.lsx === "RECONCILIATION");
  return { results, lsxQueued, lsxApplied: needsSync ? await syncClinicCourtesyLsx() : null };
}

const SKIP_TEXT: Record<string, string> = {
  ALREADY_PAGANTE: "já paga um plano",
  ALREADY_ATRASADO: "tem plano em atraso",
  ALREADY_PENDING_CONTRACT: "tem contrato próprio aguardando pagamento",
};

/** Short summary of a set call for the Diretoria. */
export function clinicCourtesySetSummary(result: ClinicCourtesySetResult) {
  const count = (outcome: ClinicCourtesySetOutcome) =>
    result.results.filter((row) => row.outcome === outcome).length;
  const parts: string[] = [];
  if (count("GRANTED")) parts.push(`${count("GRANTED")} ativada(s)`);
  if (count("EXISTING")) parts.push(`${count("EXISTING")} já estava(m) ativa(s)`);
  if (count("REVOKED")) parts.push("cortesia desativada");
  if (count("ALREADY_OFF")) parts.push("já estava sem cortesia");
  for (const row of result.results.filter((item) => item.outcome === "SKIPPED"))
    parts.push(`não alterado: ${SKIP_TEXT[row.skipReason ?? ""] ?? "plano próprio"}`);
  if (result.lsxQueued > 0)
    parts.push(
      result.lsxApplied === true
        ? "LSX atualizada agora"
        : "LSX na fila: aplica assim que a integração com a LSX estiver ligada",
    );
  return parts.join(" · ") || "Nada mudou.";
}

/** One client's courtesy and history; null when not the C-Level. */
export async function fetchClinicCourtesyDetail(
  empresaId: string,
  clientId: string,
): Promise<ClinicCourtesyDetail | null> {
  const data = (await invoke("eva_clinic_courtesy_client", {
    p_empresa: empresaId,
    p_client_id: clientId,
  })) as Record<string, unknown> | null;
  if (!data || data.allowed !== true) return null;
  return {
    enabled: data.enabled === true,
    courtesy: parseClinicCourtesy(data.courtesy),
    financialStatus: typeof data.financialStatus === "string" ? data.financialStatus : null,
    ownPlan: data.ownPlan === true,
    lsx: parseClinicCourtesyLsx(data.lsx),
    history: Array.isArray(data.history)
      ? data.history.flatMap((item) => {
          if (!item || typeof item !== "object") return [];
          const entry = item as Record<string, unknown>;
          return typeof entry.action === "string" && typeof entry.occurredAt === "string"
            ? [
                {
                  action: entry.action,
                  statusAfter: typeof entry.statusAfter === "string" ? entry.statusAfter : "",
                  reason: typeof entry.reason === "string" ? entry.reason : "",
                  occurredAt: entry.occurredAt,
                },
              ]
            : [];
        })
      : [],
  };
}

export type ClinicCourtesyAction =
  | { kind: "paidExternally"; enabled: boolean; clientId: string; reason: string }
  | { kind: "close"; reason: string }
  | { kind: "extend"; days: number; reason: string }
  | { kind: "markTest"; isTest: boolean; reason: string }
  | { kind: "convert"; reason: string };

export async function runClinicCourtesyAction(
  empresaId: string,
  courtesyId: string,
  action: ClinicCourtesyAction,
) {
  const base = { p_empresa: empresaId, p_courtesy_id: courtesyId, p_reason: action.reason };
  switch (action.kind) {
    case "paidExternally":
      return await withLsxSync(
        invoke("eva_clinic_courtesy_paid_externally_set", {
          p_empresa: empresaId,
          p_client_id: action.clientId,
          p_enabled: action.enabled,
          p_reason: action.reason,
        }),
      );
    case "close":
      return await withLsxSync(
        invoke("eva_clinic_courtesy_close", { ...base, p_outcome: "ENCERRADA" }),
      );
    case "extend":
      return await withLsxSync(
        invoke("eva_clinic_courtesy_extend", { ...base, p_days: action.days }),
      );
    case "markTest":
      return await invoke("eva_clinic_courtesy_mark_test", { ...base, p_is_test: action.isTest });
    case "convert":
      return await withLsxSync(invoke("eva_clinic_courtesy_convert", base));
  }
}

/** Ending, converting or extending also changes LSX (20261026200100). */
async function withLsxSync(call: Promise<unknown>) {
  const data = await call;
  await syncClinicCourtesyLsx();
  return data;
}

const ERROR_TEXT: Record<string, string> = {
  clinic_courtesy_disabled: "A cortesia está desligada (flag eva.clinic_courtesy).",
  clinic_courtesy_not_active: "Esta cortesia já foi encerrada.",
  clinic_courtesy_test_account: "Conta marcada como teste não é convertida em cobrança.",
  clinic_courtesy_extension_limit: "A cortesia não pode passar de 1 ano.",
  clinic_courtesy_reason_required: "Escreva o motivo (3 a 500 caracteres).",
  clinic_courtesy_days_invalid: "Informe um prazo válido em dias.",
  clinic_courtesy_batch_revoke_forbidden: "Desative a cortesia de um paciente por vez.",
  clinic_courtesy_clients_invalid: "Escolha de 1 a 100 clientes.",
  clinic_courtesy_action_required: "Escolha a ação.",
  patient_principal_access_denied: "Somente a Diretoria liga ou desliga a cortesia.",
};

export function clinicCourtesyErrorText(error: unknown) {
  const message = error instanceof Error ? error.message : "";
  const code = Object.keys(ERROR_TEXT).find((key) => message.includes(key));
  return code ? ERROR_TEXT[code] : "Não foi possível concluir. Tente novamente.";
}
