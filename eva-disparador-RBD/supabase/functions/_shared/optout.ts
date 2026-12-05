import { canonicalPhone } from "./phone.ts";

type SupabaseLike = any;

/** Rechecks the current tenant membership immediately before a provider boundary. */
export async function hasActiveCampaignMembership(
  service: SupabaseLike,
  empresaId: string,
  userId: string,
): Promise<boolean> {
  const { data, error } = await service
    .from("crm_empresa_members")
    .select("empresa_id")
    .eq("empresa_id", empresaId)
    .eq("user_id", userId)
    .eq("active", true)
    .maybeSingle();
  if (error) throw error;
  return Boolean(data);
}

const normalizeOptoutContent = (value: string) =>
  value
    .toLowerCase()
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/\s+/g, " ")
    .trim();

// Matching only: punctuation and emoji become spaces so "Sair.", "PARE!!" and
// "sair 🙏" read as one-word commands. The event key keeps the original form.
const optoutWords = (value: string) =>
  normalizeOptoutContent(value)
    .replace(/[^a-z0-9 ]+/g, " ")
    .replace(/\s+/g, " ")
    .trim();

const POLITE = "(?:por favor|pfv|pf|pls|obrigad[oa]|grat[oa])";
const STOP_COMMAND =
  "(?:sair|parar|pare|para|parem|stop|descadastrar|descadastra|descadastre|remover|cancelar|cancela|cancele|cancelem)";
const CANCEL_COMMAND = "(?:cancelar|cancela|cancele|cancelem)";

// Short commands ("sair", "pare", "cancelar") opt out only as the whole
// message, so "para mim", "sair de casa" or "cancelar a consulta" do not.
const BARE_STOP = new RegExp(`^(?:${POLITE} )?${STOP_COMMAND}(?: ${POLITE})?$`);
const BARE_CANCEL = new RegExp(`^(?:${POLITE} )?${CANCEL_COMMAND}(?: ${POLITE})?$`);

const OPTOUT_PATTERNS = [
  /^stop(?:\b|$)/,
  /^para[.!?\s]*$/,
  BARE_STOP,
  // "quero sair", "gostaria de sair da lista", "quero parar"; never "quero sair de casa".
  new RegExp(
    `^(?:eu )?(?:quero|queria|gostaria de|desejo|preciso) (?:sair|parar|descadastrar|ser removid[oa]|ser descadastrad[oa])(?: (?:da|dessa|desta|do|desse|deste) (?:lista|campanha|contato|grupo|conversa))?(?: ${POLITE})?$`,
  ),
  /\bpar(?:e|a|em|ar) de (?:me )?(?:enviar|mandar|enviarem|mandarem|receber)\b/,
  /\bpar(?:e|a|em) com (?:as |essas |estas )?mensage/,
  /\b(?:sair|remov\w*|tira|tirar|tire|tirem|exclu\w*|descadastr\w*) (?:da|dessa|desta|da sua|de sua) lista\b/,
  /\bcancel\w* (?:o |os |a |as |meu |minha )?(?:envio|mensage|inscricao|cadastro)/,
  /\bme (?:remov|exclu|descadastr)\w*/,
  // CRM-13: "remove meu número", "apaga meu contato", "tira meu telefone da lista"
  // as the whole request; never "tira meu número antigo e coloca o novo".
  new RegExp(
    `^(?:${POLITE} )?(?:pode |podem |favor )?(?:remov\\w*|tir[ae]\\w*|exclu\\w*|apag\\w*|delet\\w*|descadastr\\w*) (?:o |esse |este )?meu (?:numero|contato|telefone|whatsapp|zap)(?: (?:da|dessa|desta|da sua|de sua) lista| daqui| do (?:sistema|grupo|cadastro))?(?: ${POLITE})?$`,
  ),
  // "não me mande mais mensagens", "não me mandem mais nada"; never "não me manda mais áudio".
  /\bnao (?:me )?(?:mande|mandem|manda|envie|enviem|envia) mais (?:mensage\w*|nada|nenhuma mensage\w*)\b/,
  /^nao (?:me )?(?:mande|mandem|manda|envie|enviem|envia) mais$/,
  /\bnao quero receber\b/,
  /\bnao quero mais (?:receber\b|mensage|contato\b)/,
  /\bnao desejo receber\b/,
  // "me tira da lista", "me tira daqui"; never "me tira uma dúvida" or
  // "me tira do sério". "Me bloqueia" only as the whole message, never
  // "me bloqueia não, quero saber mais".
  /\bme tira (?:da|dessa|desta|do|desse|deste) (?:lista|contato|grupo|conversa|campanha)\b/,
  /\bme tira daqui\b/,
  /^me tira$/,
  new RegExp(`^(?:${POLITE} )?(?:pode )?me bloqueia(?: ${POLITE})?$`),
  // Lack of interest opts out only as the whole message or about the messages
  // themselves: "não tenho interesse no plano familiar" and "dispenso o cartão"
  // are part of the sale and stay with the agent.
  new RegExp(
    `^(?:nao )?(?:eu )?(?:nao tenho (?:mais )?(?:nenhum )?interesse|sem interesse|nao me interessa|dispenso)(?: (?:nao|mais|obrigad[oa]|no momento|agora|${POLITE}))*$`,
  ),
  /\bnao tenho (?:mais )?interesse em (?:receber|mensage|contato)/,
  /\bdispenso (?:o contato|as mensagens|o envio|os envios)\b/,
];

// Reclamação ou ameaça de denúncia ("vou denunciar", "isso é spam", "vou chamar o Procon"):
// também encerra o contato na hora e conta como sinal de reputação do chip (o banco lê o motivo
// "Reclamação..." no registro de descadastro para pausar o chip que concentra denúncias).
const COMPLAINT_PATTERNS = [
  /\bdenunci\w*/,
  /\bspam\w*/,
  /\b(?:anpd|procon)\b/,
  /\bvou (?:te |lhe |voces |vcs )?(?:reportar|bloquear)\b/,
];

export const COMPLAINT_REASON = "Reclamação ou denúncia recebida.";
export const OPTOUT_REASON = "Solicitação de não receber comunicações.";

export function isComplaintMessage(value: string | null | undefined): boolean {
  const message = optoutWords(value ?? "");
  if (!message) return false;
  return COMPLAINT_PATTERNS.some((pattern) => pattern.test(message));
}

export function isInboundOptoutRequest(value: string | null | undefined): boolean {
  const message = optoutWords(value ?? "");
  if (!message) return false;
  return (
    OPTOUT_PATTERNS.some((pattern) => pattern.test(message)) ||
    COMPLAINT_PATTERNS.some((pattern) => pattern.test(message))
  );
}

// Polite refusals close an AI sales conversation only as the whole message
// ("não quero", "não, obrigado", "não preciso, obrigada"). Inside a sentence
// they are part of the sale: "não quero gastar muito, quanto custa?",
// "não precisa mandar áudio", "não preciso de plano para a família".
const REFUSAL =
  "(?:nao quero|nao preciso|nao precisa|nao desejo|nao necessito|nao obrigad[oa]|obrigad[oa] mas nao)";
const BARE_REFUSAL = new RegExp(
  `^(?:nao )?${REFUSAL}(?: (?:nao|mais|mesmo|obrigad[oa]|${POLITE}))*$`,
);
const NOT_OUR_INTEREST = /\bnao (?:e|eh) do (?:meu|nosso) interesse\b/;

/**
 * Deterministic end of an AI sales conversation: an explicit opt-out, or a
 * polite refusal sent as the whole message. Anything else goes to the agent.
 */
export function isConversationDisinterest(value: string | null | undefined): boolean {
  if (isInboundOptoutRequest(value)) return true;
  const message = optoutWords(value ?? "");
  return Boolean(message) && (BARE_REFUSAL.test(message) || NOT_OUR_INTEREST.test(message));
}

/**
 * A bare "cancelar" from a patient with a scheduled appointment is about the
 * appointment, not about marketing consent. Callers check this before opting
 * the contact out so the appointment flow can handle it.
 */
export function isBareCancelRequest(value: string | null | undefined): boolean {
  return BARE_CANCEL.test(optoutWords(value ?? ""));
}

export async function hasScheduledAppointment(
  supabase: SupabaseLike,
  conversationId: string,
): Promise<boolean> {
  const { data, error } = await supabase
    .from("appointments")
    .select("id")
    .eq("conversation_id", conversationId)
    .eq("status", "scheduled")
    .gt("start_time", new Date().toISOString())
    .limit(1);
  if (error) throw error;
  return (data ?? []).length > 0;
}

export async function inboundOptoutEventKey(
  empresaId: string,
  conversationId: string,
  content: string,
): Promise<string> {
  const input = new TextEncoder().encode(
    `${empresaId}:${conversationId}:${normalizeOptoutContent(content)}`,
  );
  const digest = await crypto.subtle.digest("SHA-256", input);
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export async function persistInboundOptout(
  supabase: SupabaseLike,
  input: {
    empresaId: string;
    conversationId: string;
    destination: string;
    content: string;
    source: string;
  },
) {
  const destination = canonicalPhone(input.destination);
  if (!destination) throw new Error("Inbound opt-out destination is invalid.");
  const { data, error } = await supabase.rpc("eva_record_inbound_optout", {
    p_empresa_id: input.empresaId,
    p_conversation_id: input.conversationId,
    p_destination: destination,
    p_reason: isComplaintMessage(input.content) ? COMPLAINT_REASON : OPTOUT_REASON,
    p_source: input.source,
    p_event_key: await inboundOptoutEventKey(input.empresaId, input.conversationId, input.content),
  });
  if (error) throw error;
  return data as { recorded: boolean } | null;
}

/**
 * Opt-out sent to a chip without an agent ("Sem atendente"): there is no
 * conversation, so the database resolves the tenant from the chip. LGPD
 * requires the request to be recorded even when nobody answers it.
 */
export async function persistUnroutedInboundOptout(
  supabase: SupabaseLike,
  input: { deviceId: string; destination: string; content: string; source: string },
) {
  const destination = canonicalPhone(input.destination);
  if (!destination) throw new Error("Inbound opt-out destination is invalid.");
  const { data, error } = await supabase.rpc("eva_record_unrouted_inbound_optout", {
    p_device_id: input.deviceId,
    p_destination: destination,
    p_reason: isComplaintMessage(input.content) ? COMPLAINT_REASON : OPTOUT_REASON,
    p_source: input.source,
    p_event_key: await inboundOptoutEventKey(
      `device:${input.deviceId}`,
      destination,
      input.content,
    ),
  });
  if (error) throw error;
  return data as { recorded: boolean; reason?: string } | null;
}
