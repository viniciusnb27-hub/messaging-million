// Normalização de telefone alinhada com a RPC find_blast_agent_for_reply.
// Regra: remove tudo que não é dígito; se começar com 55 e tiver 12 dígitos
// de celular antigo (55 + DDD + 6-9 + 7 dígitos), insere o 9 após o DDD. Fixo
// (2-5) fica com 12 dígitos: com o 9 viraria o celular de outra pessoa (CRM-03).
// Isso garante casamento entre número do disparo e número da conversa recebida.
export function normalizePhone(input: string | null | undefined): string {
  const digits = String(input ?? "").replace(/\D/g, "");
  if (/^55\d{2}[6-9]\d{7}$/.test(digits)) {
    return digits.slice(0, 4) + "9" + digits.slice(4);
  }
  return digits;
}
