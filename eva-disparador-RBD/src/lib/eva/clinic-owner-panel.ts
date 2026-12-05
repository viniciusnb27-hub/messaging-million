import type { ClinicReadiness } from "@/lib/eva/clinic-admin";
import type { DiretoriaAtencao } from "@/lib/eva/diretoria-atencao";

/** Uso da clínica no mês (public.eva_clinic_uso_mes): só contagens, sem dado pessoal. */
export type ClinicUsage = {
  consultationsDone: number;
  consultationsCanceled: number;
  livesWithConsultation: number;
  activeLives: number;
  freeGranted: number;
  freeUsed: number;
  freeUnused: number;
  flags: { clinicTrial: boolean; clinicTrialSignup: boolean };
};

const num = (value: unknown): number => {
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed > 0 ? Math.floor(parsed) : 0;
};

export function parseClinicUsage(raw: unknown): ClinicUsage {
  const root = (raw && typeof raw === "object" ? raw : {}) as Record<string, unknown>;
  const flags = (root.flags && typeof root.flags === "object" ? root.flags : {}) as Record<
    string,
    unknown
  >;
  return {
    consultationsDone: num(root.consultationsDone),
    consultationsCanceled: num(root.consultationsCanceled),
    livesWithConsultation: num(root.livesWithConsultation),
    activeLives: num(root.activeLives),
    freeGranted: num(root.freeGranted),
    freeUsed: num(root.freeUsed),
    freeUnused: num(root.freeUnused),
    flags: {
      clinicTrial: flags.clinicTrial === true,
      clinicTrialSignup: flags.clinicTrialSignup === true,
    },
  };
}

/** Consultas por vida ativa no mês, com uma casa decimal; null quando não há vidas. */
export function consultationsPerLife(usage: ClinicUsage): string | null {
  if (usage.activeLives <= 0) return null;
  return (usage.consultationsDone / usage.activeLives).toLocaleString("pt-BR", {
    minimumFractionDigits: 1,
    maximumFractionDigits: 1,
  });
}

/** Cada etapa da prontidão com o que significa e onde acertar (linguagem do dono). */
export const READINESS_STEPS: ReadonlyArray<{
  key: string;
  label: string;
  explanation: string;
  ready: (data: ClinicReadiness) => boolean;
}> = [
  {
    key: "config",
    label: "Configuração ACTIVE",
    explanation:
      "A conexão com a clínica ainda não está ligada em modo Ativo. Em Integrações, ative a conexão da MobiMedical.",
    ready: (data) =>
      data.config?.present === true &&
      data.config.enabled === true &&
      data.config.effectMode === "ACTIVE",
  },
  {
    key: "agent",
    label: "Agente da unidade",
    explanation:
      "É o agente de atendimento (o número de WhatsApp) que representa esta unidade perante a clínica. Sem ele, os pacientes não são atendidos por aqui. Escolha o agente em Integrações.",
    ready: (data) => data.agentScopeValid === true,
  },
  {
    key: "credential",
    label: "Credencial configurada",
    explanation:
      "É a chave de acesso que autoriza a EVA a falar com a MobiMedical. Ela não aparece nesta tela por segurança. Cadastre ou confira a chave em Integrações.",
    ready: (data) => data.credentialConfigured === true,
  },
  {
    key: "effects",
    label: "Efeitos clínicos habilitados",
    explanation:
      "Enquanto estiver desligado, a EVA só simula: nenhuma consulta real é criada na clínica. Quem liga é o dono, em Integrações.",
    ready: (data) => data.realEffectsEnabled === true,
  },
  {
    key: "lsx",
    label: "Sincronização com a LSX",
    explanation:
      "Mantém o cadastro e a situação financeira dos pacientes iguais na LSX. Confira em Integrações.",
    ready: (data) => data.financialSync?.enabled === true,
  },
  {
    key: "return",
    label: "Retorno aprovado",
    explanation:
      "O endereço para onde a clínica devolve o paciente depois da consulta ainda não foi aprovado. Confira em Integrações.",
    ready: (data) => data.approvedReturnOrigin === true,
  },
  {
    key: "provider",
    label: "Provedor aprovado",
    explanation:
      "O endereço do serviço da clínica ainda não está na lista aprovada. Confira em Integrações.",
    ready: (data) => data.providerBaseApproved === true,
  },
];

export type OwnerAction = {
  id: string;
  title: string;
  detail: string;
  href: string;
  tone: "warning" | "danger";
};

const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;

export function pendingReadinessSteps(data: ClinicReadiness | null | undefined) {
  return data ? READINESS_STEPS.filter((step) => !step.ready(data)) : [];
}

/** Lista única do que exige ação do dono. Só informa; nunca liga nada. */
export function buildOwnerActions(input: {
  readiness: ClinicReadiness | null | undefined;
  usage: ClinicUsage | null | undefined;
  atencao: DiretoriaAtencao | null | undefined;
  chipsDown: number;
}): OwnerAction[] {
  const items: OwnerAction[] = [];
  for (const step of pendingReadinessSteps(input.readiness)) {
    items.push({
      id: `ready-${step.key}`,
      title: `${step.label}: pendente`,
      detail: step.explanation,
      href: "/integracoes",
      tone: "warning",
    });
  }
  if (input.usage && !input.usage.flags.clinicTrial) {
    items.push({
      id: "flag-trial",
      title: "Consulta grátis desligada",
      detail:
        "A degustação (primeira consulta grátis, flag eva.clinic_trial) está desligada para esta empresa. Nenhum paciente recebe consulta grátis até você decidir ligar. Esta tela só informa.",
      href: "/integracoes",
      tone: "warning",
    });
  }
  if (input.usage && !input.usage.flags.clinicTrialSignup) {
    items.push({
      id: "flag-trial-signup",
      title: "Consulta grátis no cadastro do portal desligada",
      detail:
        "A primeira consulta grátis ao terminar o cadastro no portal (flag eva.clinic_trial_signup) está desligada. Esta tela só informa; a decisão de ligar é sua.",
      href: "/integracoes",
      tone: "warning",
    });
  }
  const late = (input.atencao?.overdue.inGrace ?? 0) + (input.atencao?.overdue.suspended ?? 0);
  if (late > 0) {
    items.push({
      id: "pix-vencidos",
      title: plural(late, "PIX vencido sem pagamento", "PIX vencidos sem pagamento"),
      detail: "Contratos com cobrança em atraso. Veja quem deve e decida a cobrança no Financeiro.",
      href: "/financeiro",
      tone: (input.atencao?.overdue.suspended ?? 0) > 0 ? "danger" : "warning",
    });
  }
  if (input.chipsDown > 0) {
    items.push({
      id: "chip-desconectado",
      title: plural(input.chipsDown, "chip desconectado", "chips desconectados"),
      detail: "Número de WhatsApp fora do ar: o atendimento por ele não funciona até reconectar.",
      href: "/devices",
      tone: "danger",
    });
  }
  return items;
}

export const REQUEST_STATUS_LABEL: Record<string, string> = {
  AWAITING_PROVIDER_RECHECK: "Aguardando a clínica",
  AVAILABILITY_CONFIRMED: "Horário confirmado",
  COMMIT_PENDING: "Confirmando",
  CONFIRMED: "Confirmada",
  REJECTED: "Recusada",
  CANCELLED: "Cancelada pelo paciente",
  UNKNOWN: "Sem resposta da clínica",
};
