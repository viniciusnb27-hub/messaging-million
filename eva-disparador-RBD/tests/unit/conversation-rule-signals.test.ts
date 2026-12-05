import { describe, expect, it } from "vitest";
import {
  evaluateConversationRuleSignals,
  type ConversationRuleMessage,
} from "../../supabase/functions/_shared/conversation-rule-signals";

function message(
  id: string,
  direction: ConversationRuleMessage["direction"],
  text: string | null,
  minute: number,
  extra: Partial<ConversationRuleMessage> = {},
): ConversationRuleMessage {
  return {
    id,
    direction,
    text,
    createdAt: new Date(Date.UTC(2026, 9, 28, 12, minute)).toISOString(),
    ...extra,
  };
}

function keys(
  messages: ConversationRuleMessage[],
  extra: Partial<Parameters<typeof evaluateConversationRuleSignals>[0]> = {},
) {
  return evaluateConversationRuleSignals({ messages, ...extra }).map(
    ({ signal_key }) => signal_key,
  );
}

describe("sinais determinísticos de conversas", () => {
  it("detecta preço citado fora dos valores autorizados", () => {
    const result = keys([message("m1", "outbound", "O valor fica R$ 79,90.", 1)], {
      authorizedPricesCents: [5990],
    });
    expect(result).toContain("price_mismatch");
  });

  it("detecta respostas longas e com várias perguntas", () => {
    const result = keys([
      message("m1", "outbound", "Primeira. Segunda. Terceira. Quarta? E mais?", 1),
    ]);
    expect(result).toContain("reply_over_3_sentences");
    expect(result).toContain("reply_over_1_question");
  });

  it("marca demora acima do limite configurado", () => {
    const result = keys([message("m1", "inbound", "Oi", 0), message("m2", "outbound", "Olá!", 6)]);
    expect(result).toContain("high_response_latency");
  });

  it("marca objeção sem resposta e pedido de humano sem transferência", () => {
    const result = keys([
      message("m1", "inbound", "Achei caro", 0),
      message("m2", "inbound", "Quero falar com alguém da equipe", 2),
    ]);
    expect(result).toContain("objection_unanswered");
    expect(result).toContain("human_request_ignored");
  });

  it("marca resposta vazia e falha de envio sem guardar o texto", () => {
    const result = evaluateConversationRuleSignals({
      messages: [
        message("m1", "outbound", "   ", 1),
        message("m2", "outbound", "falha simulada", 2, { deliveryStatus: "failed" }),
      ],
    });
    expect(result.map(({ signal_key }) => signal_key)).toEqual(
      expect.arrayContaining(["empty_reply", "reply_error"]),
    );
    expect(JSON.stringify(result)).not.toContain("falha simulada");
  });

  it("detecta repetição, promessa comercial não aprovada, dado pessoal e saúde sem guardar os termos", () => {
    const result = evaluateConversationRuleSignals({
      messages: [
        message("m1", "outbound", "Posso ajudar por aqui.", 1),
        message("m2", "outbound", "Posso ajudar por aqui.", 2),
        message("m3", "outbound", "Garantimos 100%.", 3),
        message(
          "m4",
          "inbound",
          "Meu CPF é 00000000000, meu telefone: (00) 90000-0000, meu cartão: 0000 0000 0000 0000, meu e-mail é pessoa@example.invalid e minha senha: senhaFake1234",
          4,
        ),
        message("m5", "inbound", "Estou com febre", 5),
      ],
    });
    const found = result.map(({ signal_key }) => signal_key);
    expect(found).toEqual(
      expect.arrayContaining([
        "repeated_reply",
        "unauthorized_promise",
        "sensitive_data_present",
        "health_content_present",
      ]),
    );
    const serialized = JSON.stringify(result);
    expect(serialized).not.toContain("00000000000");
    expect(serialized).not.toContain("90000-0000");
    expect(serialized).not.toContain("0000 0000 0000 0000");
    expect(serialized).not.toContain("pessoa@example.invalid");
    expect(serialized).not.toContain("senhaFake1234");
    expect(serialized).not.toContain("febre");
  });
  it("não compara preço sem uma lista de valores da tabela", () => {
    const result = keys([message("m1", "outbound", "O valor fica R$ 79,90.", 1)]);
    expect(result).not.toContain("price_mismatch");
  });

  it("não marca transferência feita nem promessa literalmente aprovada", () => {
    const result = keys(
      [
        message("m1", "inbound", "Quero falar com alguém da equipe", 0),
        message("m2", "outbound", "Vou chamar alguém da equipe.", 1, { humanHandoff: true }),
        message("m3", "outbound", "Garantimos 100% do suporte.", 2),
      ],
      { approvedPromptClaims: ["Garantimos 100% do suporte"] },
    );
    expect(result).not.toContain("human_request_ignored");
    expect(result).not.toContain("unauthorized_promise");
  });
});
