// Primeiro passo do processamento de uma mensagem recebida (inbound.ts), antes de gravar e
// antes de qualquer IA: com a flag eva.whatsapp_cadastro_chat ligada, CPF, PIN, código e
// data de nascimento saem do texto. Flag desligada (ou banco sem a migration): o texto passa
// intacto, como sempre.
import { canonicalPhone } from "./phone.ts";
import { expectedSensitiveKind } from "./whatsapp-chat-registration.ts";
import { classifySensitiveInbound, type SealedInput } from "./whatsapp-chat-sensitive.ts";

type RpcClient = {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: unknown }>;
};

export type InboundInterception = {
  content: string;
  sealed: SealedInput | null;
  /** A chat registration session is in progress for this contact. */
  sessionActive: boolean;
};

export async function interceptSensitiveInbound(
  supabase: RpcClient,
  input: { deviceId: string; contactNumber: string; content: string },
): Promise<InboundInterception> {
  const passthrough = { content: input.content, sealed: null, sessionActive: false };
  if (!input.content) return passthrough;
  const { data, error } = await supabase.rpc("eva_whatsapp_chat_intercept_context", {
    p_device_id: input.deviceId,
    p_contact: canonicalPhone(input.contactNumber),
  });
  if (error) {
    // Function not deployed yet: nothing to protect beyond today's behavior.
    if ((error as { code?: unknown }).code === "PGRST202") return passthrough;
    // Otherwise fail closed: the webhook answers non-2xx and the provider retries, so a
    // secret is never stored just because the flag could not be read.
    throw new Error("whatsapp_chat_intercept_unavailable");
  }
  const context = data as { enabled?: unknown; active?: unknown; step?: unknown } | null;
  if (context?.enabled !== true) return passthrough;
  const active = context.active === true;
  const classified = classifySensitiveInbound(
    input.content,
    active ? expectedSensitiveKind(typeof context.step === "string" ? context.step : null) : null,
  );
  return { content: classified.content, sealed: classified.sealed, sessionActive: active };
}
