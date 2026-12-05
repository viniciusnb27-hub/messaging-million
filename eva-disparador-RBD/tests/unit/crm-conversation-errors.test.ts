import { describe, expect, it } from "vitest";
import {
  describeConversationControlError,
  describeRpcError,
  describeSendMessageError,
} from "@/lib/eva/conversation-errors";

function functionsError(status: number, body?: unknown) {
  return {
    message: "Edge Function returned a non-2xx status code",
    context: new Response(body === undefined ? "" : JSON.stringify(body), { status }),
  };
}

describe("CRM conversation errors in Portuguese", () => {
  it("never shows the raw Functions client text", async () => {
    for (const status of [400, 401, 403, 404, 409, 423, 429, 500, 502]) {
      const text = await describeSendMessageError(functionsError(status));
      expect(text).not.toMatch(/Edge Function|non-2xx/);
      expect(text.length).toBeGreaterThan(10);
    }
  });

  it("keeps the Portuguese refusal the server already sends", async () => {
    const text = await describeSendMessageError(
      functionsError(403, {
        error: "Atendimento humano autorizado é obrigatório para enviar mensagens.",
      }),
    );
    expect(text).toBe("Atendimento humano autorizado é obrigatório para enviar mensagens.");
  });

  it("translates English API texts by status", async () => {
    expect(
      await describeSendMessageError(
        functionsError(404, { error: "Conversation or device not found" }),
      ),
    ).toBe("Conversa ou aparelho de WhatsApp não encontrado. Atualize a página.");
    expect(
      await describeSendMessageError(functionsError(423, { error: "external_effect_disabled" })),
    ).toMatch(/desligado/);
  });

  it("falls back when the error has no HTTP response (offline)", async () => {
    expect(await describeSendMessageError({ message: "Failed to fetch" })).toMatch(
      /Não foi possível enviar/,
    );
    expect(await describeSendMessageError(null)).toMatch(/Não foi possível enviar/);
  });

  it("explains takeover and return refusals", () => {
    expect(
      describeConversationControlError(
        { code: "42501", message: "Conversation is not authorized for this actor" },
        "takeover",
      ),
    ).toMatch(/não tem acesso/);
    expect(
      describeConversationControlError(
        {
          code: "42501",
          message: "Only the current human owner can return this conversation to EVA",
        },
        "return",
      ),
    ).toBe("Só quem assumiu o atendimento pode devolver a conversa para a EVA.");
    expect(
      describeConversationControlError({ message: 'invalid SQLSTATE code "409"' }, "return"),
    ).toMatch(/Não foi possível devolver/);
  });

  it("hides English RPC texts but keeps Portuguese ones", () => {
    expect(describeRpcError({ message: "Target conversation is already bound" }, "Falhou.")).toBe(
      "Falhou.",
    );
    expect(describeRpcError({ message: "Lead não encontrado" }, "Falhou.")).toBe(
      "Lead não encontrado",
    );
  });
});
