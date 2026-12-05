import { keepPreviousData, useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

/**
 * Bússola: fatos, decisões, metas, pendências, riscos e ideias da empresa.
 * As regras e o sigilo ficam no banco (`20261109100000_eva_bussola.sql`); aqui só há forma e rótulo.
 * Nenhum texto de registro pode ficar neste arquivo: tudo aqui vai para o navegador.
 */
const rpc = createRpcCaller("eva_bussola_rpc_failed");

export const FLAG_BUSSOLA = "eva.bussola_gestao";

export type BussolaKind = "fact" | "decision" | "goal" | "pending" | "risk" | "idea";
export type BussolaStatus = "proposed" | "active" | "superseded" | "archived";
export type BussolaVisibility = "owner" | "board" | "operations";
export type BussolaAccessLevel = BussolaVisibility;
export type BussolaTriageDecision = "now" | "after_gate" | "no";

export const BUSSOLA_KIND_LABEL: Record<BussolaKind, string> = {
  fact: "Fato",
  decision: "Decisão",
  goal: "Meta",
  pending: "Pendência",
  risk: "Risco",
  idea: "Ideia",
};

export const BUSSOLA_STATUS_LABEL: Record<BussolaStatus, string> = {
  proposed: "Proposto",
  active: "Vigente",
  superseded: "Substituído",
  archived: "Arquivado",
};

export const BUSSOLA_VISIBILITY_LABEL: Record<BussolaVisibility, string> = {
  owner: "Só o dono",
  board: "Diretoria",
  operations: "Operação",
};

export const BUSSOLA_STATE_LABEL: Record<string, string> = {
  open: "Aberta",
  in_progress: "Em andamento",
  done: "Feita",
  new: "Aguardando triagem",
  now: "Agora",
  after_gate: "Depois do portão",
  no: "Não",
};

export const BUSSOLA_TRIAGE_QUESTIONS = [
  { key: "goal", label: "Ajuda qual meta?" },
  { key: "gate", label: "É compatível com o portão atual?" },
  { key: "dependency", label: "Depende de qual pendência?" },
  { key: "cost", label: "Quanto custa e como medimos?" },
  { key: "whyNow", label: "Por que agora, e o que sai para ela entrar?" },
] as const;

export type BussolaTriageAnswers = Record<(typeof BUSSOLA_TRIAGE_QUESTIONS)[number]["key"], string>;

export type BussolaRecord = {
  id: string;
  kind: BussolaKind;
  title: string;
  body: string | null;
  status: BussolaStatus;
  state: string | null;
  stateReason: string | null;
  source: string | null;
  confirmedByName: string | null;
  confirmedAt: string | null;
  reviewOn: string | null;
  ownerUserId: string | null;
  ownerName: string | null;
  dueOn: string | null;
  visibility: BussolaVisibility;
  authorKind: "person" | "ai";
  updatedAt: string;
};

export type BussolaList = {
  accessLevel: BussolaAccessLevel;
  total: number;
  items: BussolaRecord[];
  counts: {
    openPendencies: number;
    overdue: number;
    proposed: number;
    ideasToTriage: number;
    staleFacts: number;
  };
  people: { id: string; name: string | null }[];
};

export type BussolaFilters = {
  kind?: BussolaKind;
  status?: BussolaStatus;
  owner?: string;
  overdue?: boolean;
  search?: string;
};

export type BussolaCreateInput = {
  kind: BussolaKind;
  title: string;
  body?: string;
  source?: string;
  visibility?: BussolaVisibility;
  owner?: string;
  dueOn?: string;
  reviewOn?: string;
};

/** O que falta para confirmar, na regra do banco. Vazio quando pode confirmar. */
export function bussolaConfirmMissing(
  record: Pick<BussolaRecord, "kind">,
  input: { source?: string; owner?: string; dueOn?: string },
) {
  const missing: string[] = [];
  if ((record.kind === "fact" || record.kind === "decision") && !input.source?.trim()) {
    missing.push("fonte");
  }
  if (record.kind === "pending") {
    if (!input.owner) missing.push("responsável");
    if (!input.dueOn) missing.push("prazo");
  }
  return missing;
}

export function bussolaTriageComplete(reason: string, answers: Partial<BussolaTriageAnswers>) {
  return (
    reason.trim().length > 0 &&
    BUSSOLA_TRIAGE_QUESTIONS.every((question) => (answers[question.key] ?? "").trim().length > 0)
  );
}

/** Traduz os códigos do banco para o que a pessoa pode fazer. */
export function bussolaErrorMessage(error: unknown) {
  const message = error instanceof Error ? error.message : "";
  if (message.includes("BUSSOLA-403")) return "Você não tem acesso a esta ação.";
  if (message.includes("BUSSOLA-404")) return "Registro não encontrado.";
  if (message.includes("eva_bussola_active_needs_proof")) {
    return "Para confirmar um fato ou uma decisão, informe a fonte.";
  }
  if (message.includes("eva_bussola_active_pending_needs_owner")) {
    return "Para confirmar uma pendência, informe responsável e prazo.";
  }
  if (message.includes("BUSSOLA-TRIAGE")) {
    return "Responda as 5 perguntas e diga o motivo da decisão.";
  }
  return "Não consegui salvar. Tente de novo.";
}

export function useBussolaList(empresaId: string | null | undefined, filters: BussolaFilters) {
  return useQuery({
    queryKey: ["bussola", empresaId ?? null, filters],
    enabled: Boolean(empresaId),
    placeholderData: keepPreviousData,
    queryFn: () =>
      rpc<BussolaList>("eva_bussola_list", {
        p_empresa: empresaId,
        p_kind: filters.kind ?? null,
        p_status: filters.status ?? null,
        p_owner: filters.owner ?? null,
        p_overdue: filters.overdue ?? false,
        p_search: filters.search?.trim() || null,
      }),
  });
}

function useBussolaMutation<I>(run: (input: I) => Promise<unknown>) {
  const client = useQueryClient();
  return useMutation({
    mutationFn: run,
    onSuccess: () => client.invalidateQueries({ queryKey: ["bussola"] }),
  });
}

export function useBussolaCreate(empresaId: string | null | undefined) {
  return useBussolaMutation((input: BussolaCreateInput) =>
    rpc<BussolaRecord>("eva_bussola_create", {
      p_empresa: empresaId,
      p_kind: input.kind,
      p_title: input.title,
      p_body: input.body || null,
      p_source: input.source || null,
      p_visibility: input.visibility ?? "board",
      p_owner: input.owner ?? null,
      p_due_on: input.dueOn || null,
      p_review_on: input.reviewOn || null,
    }),
  );
}

export function useBussolaConfirm(empresaId: string | null | undefined) {
  return useBussolaMutation(
    (input: { id: string; source?: string; owner?: string; dueOn?: string }) =>
      rpc<BussolaRecord>("eva_bussola_confirm", {
        p_empresa: empresaId,
        p_id: input.id,
        p_source: input.source || null,
        p_owner: input.owner ?? null,
        p_due_on: input.dueOn || null,
      }),
  );
}

export function useBussolaSetState(empresaId: string | null | undefined) {
  return useBussolaMutation((input: { id: string; state: "open" | "in_progress" | "done" }) =>
    rpc<BussolaRecord>("eva_bussola_set_state", {
      p_empresa: empresaId,
      p_id: input.id,
      p_state: input.state,
    }),
  );
}

export function useBussolaTriage(empresaId: string | null | undefined) {
  return useBussolaMutation(
    (input: {
      id: string;
      decision: BussolaTriageDecision;
      reason: string;
      answers: BussolaTriageAnswers;
    }) =>
      rpc<BussolaRecord>("eva_bussola_triage", {
        p_empresa: empresaId,
        p_id: input.id,
        p_decision: input.decision,
        p_reason: input.reason,
        p_answers: input.answers,
      }),
  );
}

export function useBussolaArchive(empresaId: string | null | undefined) {
  return useBussolaMutation((input: { id: string; reason: string }) =>
    rpc<BussolaRecord>("eva_bussola_archive", {
      p_empresa: empresaId,
      p_id: input.id,
      p_reason: input.reason,
    }),
  );
}
