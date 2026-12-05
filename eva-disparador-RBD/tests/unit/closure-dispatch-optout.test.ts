import {
  hasScheduledAppointment,
  isBareCancelRequest,
  isConversationDisinterest,
  isInboundOptoutRequest,
} from "../../supabase/functions/_shared/optout.ts";
import { describe, expect, it } from "vitest";

describe("inbound opt-out classifier", () => {
  it.each(["PARA", "para!", "Pare de enviar mensagens", "não quero receber novidades", "STOP"])(
    "recognizes an explicit opt-out: %s",
    (message) => expect(isInboundOptoutRequest(message)).toBe(true),
  );

  it.each([
    "SAIR",
    "sair.",
    "Sair",
    " sair!! ",
    "Sair 🙏",
    "sair por favor",
    "por favor, sair",
    "PARAR",
    "Pare",
    "PARE!",
    "parem",
    "CANCELAR",
    "Cancelar.",
    "cancela",
    "quero sair",
    "Quero sair da lista",
    "eu quero sair",
    "gostaria de sair",
    "quero parar",
    "pare de mandar",
    "Pare de me mandar mensagem",
    "parem de enviar isso",
    "para de mandar mensagem",
    "quero parar de receber",
    "pare com essas mensagens",
    "me tira dessa lista",
    "me remove",
    "me descadastra por favor",
    "cancelar envio",
    "não quero mais receber",
    "não quero mais mensagens",
    "descadastrar",
    "me tira daqui",
    "me bloqueia",
    "me tira do grupo",
    "Me tira",
    "Não tenho interesse",
    "não tenho interesse, obrigado",
    "Sem interesse.",
    "não me interessa",
    "Dispenso",
    "dispenso, obrigada",
    "não tenho interesse em receber mensagens",
    "dispenso o contato",
    "não quero mais contato",
    // CRM-13 (G5): explicit removal of the number.
    "Remove meu número",
    "remova meu número por favor",
    "pode tirar meu número da lista",
    "Apaga meu contato",
    "exclui meu telefone do sistema",
    "não me mande mais mensagens",
    "Não me mandem mais",
    "não me envie mais nada",
  ])("recognizes a short pilot opt-out command: %s", (message) =>
    expect(isInboundOptoutRequest(message)).toBe(true),
  );

  it.each([
    "Para amanhã está bom",
    "Para mim está ótimo",
    "para a clínica, por favor",
    "para mim",
    "Para quem é o plano?",
    "sair de casa",
    "vou sair agora, falo depois",
    "posso sair às 18h?",
    "quero sair de casa mais cedo",
    "Preciso parar no mercado",
    "para receber o desconto o que faço?",
    "quero cancelar minha consulta",
    "cancelar a consulta de amanhã",
    "como faço para cancelar se não gostar?",
    "o motoboy vai parar aqui",
    // Opt-out deixa a empresa inteira sem contato: frases de venda não podem cair aqui.
    "Me tira uma dúvida",
    "me tira uma dúvida, o plano cobre dentista?",
    "Dispenso o cartão, quero só o app",
    "Não tenho interesse no plano familiar",
    "não tenho interesse no individual, só no empresarial",
    "sem interesse em dependentes, só eu",
    "Sem interesse em plano anual, só mensal",
    "Não me interessa o odonto, só telemedicina",
    "Me bloqueia não, quero saber mais",
    "me tira do sério esse preço",
    "Dispenso o cartão, prefiro pix",
    "tira meu número antigo e coloca o novo",
    "atualiza meu número",
    "meu número mudou",
    "remove meu dependente do plano",
    "não me manda mais áudio, só texto",
    "",
  ])("does not suppress an ordinary conversational phrase: %s", (message) =>
    expect(isInboundOptoutRequest(message)).toBe(false),
  );
});

describe("AI sales conversation disinterest", () => {
  it.each([
    "Não quero",
    "não quero, obrigado",
    "Não, obrigado.",
    "nao obrigada",
    "Obrigado, mas não",
    "não preciso",
    "Não preciso não",
    "não precisa, obrigada",
    "não quero mais",
    "Não desejo",
    "Isso não é do meu interesse",
    "Não tenho interesse",
    "sem interesse",
    "Dispenso",
    "SAIR",
    "pare de mandar mensagem",
  ])("ends the conversation: %s", (message) =>
    expect(isConversationDisinterest(message)).toBe(true),
  );

  it.each([
    "não quero gastar muito, quanto custa?",
    "Não quero plano familiar, só pra mim",
    "não preciso de dependentes",
    "não precisa mandar áudio, pode escrever",
    "não quero ficar sem médico à noite",
    "Não, obrigado, já tenho plano. Mas quanto custa?",
    "não desejo pagar por boleto, tem pix?",
    "não necessito de especialista, só clínico",
    "para mim",
    "quero cancelar minha consulta",
    "",
  ])("keeps a sales sentence with the agent: %s", (message) =>
    expect(isConversationDisinterest(message)).toBe(false),
  );
});

describe("bare cancel vs appointment flow", () => {
  it.each(["CANCELAR", "cancelar.", "Cancela por favor"])("flags a bare cancel: %s", (message) =>
    expect(isBareCancelRequest(message)).toBe(true),
  );

  it.each(["SAIR", "pare", "cancelar envio", "quero sair"])("is not a bare cancel: %s", (message) =>
    expect(isBareCancelRequest(message)).toBe(false),
  );

  it("looks up only future scheduled appointments of the conversation", async () => {
    const filters: string[] = [];
    const builder: any = {
      select: () => builder,
      eq: (column: string, value: unknown) => (filters.push(`${column}=${value}`), builder),
      gt: (column: string) => (filters.push(`${column}>now`), builder),
      limit: async () => ({ data: [{ id: "appt-1" }], error: null }),
    };
    const supabase = { from: (table: string) => (filters.push(table), builder) };

    await expect(hasScheduledAppointment(supabase, "conv-1")).resolves.toBe(true);
    expect(filters).toEqual([
      "appointments",
      "conversation_id=conv-1",
      "status=scheduled",
      "start_time>now",
    ]);
  });
});
