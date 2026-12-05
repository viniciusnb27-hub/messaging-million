// /admin/integracoes: one status vocabulary for every integration kept for the
// 19/10 launch. The browser only ever sees ok/erro, an HTTP status and a fixed
// reason code from integration-connection-check; never a credential or payload.

export type IntegrationConnectionProvider = "uazapi" | "salvy" | "lsx" | "resend";

export type IntegrationConnectionResult = {
  ok: boolean;
  provider: IntegrationConnectionProvider;
  state: "verified" | "error" | "not_configured";
  status: number | null;
  reason: string;
  checkedAt: string;
  externalEffects: false;
};

export type IntegrationLastEvent = { at: string | null; available: boolean };
export type IntegrationLastEvents = {
  generatedAt: string;
  events: Record<"asaas" | IntegrationConnectionProvider, IntegrationLastEvent>;
  externalEffects: false;
};

export type IntegrationStatusTone = "success" | "danger" | "neutral" | "warning";
export type IntegrationStatus = { label: string; tone: IntegrationStatusTone };

export const RUNBOOK_PATH = "/sistema/manual?aba=documentacao";

export const INTEGRATION_CONNECTIONS: ReadonlyArray<{
  provider: IntegrationConnectionProvider;
  name: string;
  purpose: string;
  webhookLabel: string;
}> = [
  {
    provider: "uazapi",
    name: "WhatsApp (UAZAPI)",
    purpose: "Envio e recebimento das mensagens da Eva e dos vendedores.",
    webhookLabel: "Última mensagem em conversa desta empresa",
  },
  {
    provider: "salvy",
    name: "Salvy (números de telefone)",
    purpose: "Compra e inventário de números para chips de WhatsApp.",
    webhookLabel: "Último aviso recebido da Salvy",
  },
  {
    provider: "lsx",
    name: "MobiMedical / LSX (clínica)",
    purpose: "Cadastro do paciente, agenda e pronto atendimento na clínica.",
    webhookLabel: "Último aviso de consulta concluída",
  },
  {
    provider: "resend",
    name: "Resend (e-mail)",
    purpose: "E-mails de campanha e relatórios.",
    webhookLabel: "Último evento de entrega de e-mail",
  },
];

const REASONS: Record<string, string> = {
  authenticated: "Chave aceita pelo provedor.",
  authenticated_send_only_key: "Chave aceita (só permite enviar e-mail, como deve ser).",
  credential_rejected: "O provedor recusou a chave cadastrada. Cadastre uma chave nova.",
  provider_rate_limited: "O provedor pediu para esperar. Tente de novo em alguns minutos.",
  provider_unavailable: "O provedor está fora do ar ou instável agora.",
  provider_unreachable: "A Eva não conseguiu falar com o provedor (rede ou tempo esgotado).",
  provider_unexpected_status: "Resposta inesperada do provedor. Fale com a equipe técnica.",
  uazapi_not_configured: "A chave de acesso da UAZAPI ainda não foi cadastrada.",
  salvy_not_configured: "A chave de acesso da Salvy ainda não foi cadastrada.",
  lsx_not_configured: "A chave de acesso da clínica ainda não foi cadastrada.",
  resend_not_configured: "A chave de acesso do Resend ainda não foi cadastrada.",
};

export function integrationReasonText(reason: string | undefined): string {
  return (reason && REASONS[reason]) || "Resultado sem explicação. Fale com a equipe técnica.";
}

export function integrationConnectionStatus(
  result: Pick<IntegrationConnectionResult, "state"> | undefined,
): IntegrationStatus {
  if (!result) return { label: "Não verificado", tone: "neutral" };
  if (result.state === "verified") return { label: "Verificado", tone: "success" };
  if (result.state === "not_configured") return { label: "Desligado", tone: "warning" };
  return { label: "Erro", tone: "danger" };
}

export function formatLastEvent(event: IntegrationLastEvent | undefined): string {
  if (!event || !event.available) return "Leitura indisponível";
  if (!event.at) return "Nenhum evento recebido ainda";
  const date = new Date(event.at);
  return Number.isNaN(date.getTime())
    ? "Leitura indisponível"
    : date.toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" });
}

/** The function answers 424 with the same shape when the provider says no. */
export function isIntegrationConnectionResult(
  value: unknown,
  provider: IntegrationConnectionProvider,
): value is IntegrationConnectionResult {
  const item = value as Partial<IntegrationConnectionResult> | null;
  return (
    !!item &&
    item.provider === provider &&
    typeof item.ok === "boolean" &&
    ["verified", "error", "not_configured"].includes(String(item.state)) &&
    typeof item.reason === "string" &&
    item.externalEffects === false
  );
}
