import { describe, expect, it, vi } from "vitest";
import {
  consultaReminderText,
  consultaReplyFor,
  detectConsultaIntent,
  resolveConsultaReply,
} from "../../supabase/functions/_shared/whatsapp-consulta.ts";

describe("consulta pelo WhatsApp: pedido", () => {
  it.each([
    "quero uma consulta",
    "Oi, preciso de uma consulta com médico agora",
    "queria falar com um médico por videochamada",
  ])("reconhece o pedido: %s", (message) => {
    expect(detectConsultaIntent(message)).toBe("pedir");
  });

  it.each(["manda o link de novo", "não recebi o link da consulta", "pode reenviar o link?"])(
    "reconhece o reenvio: %s",
    (message) => {
      expect(detectConsultaIntent(message)).toBe("reenviar");
    },
  );

  it.each(["oi", "quanto custa o plano?", "", null, undefined, "x".repeat(400)])(
    "ignora o que não é consulta: %s",
    (message) => {
      expect(detectConsultaIntent(message as string)).toBeNull();
    },
  );
});

describe("consulta pelo WhatsApp: especialista", () => {
  it.each([
    "gostaria de marcar uma consulta",
    "quero agendar com um dermatologista",
    "preciso de um psicólogo",
  ])("consulta agendada e paga: %s", (message) => {
    expect(detectConsultaIntent(message)).toBe("especialista");
  });
});

describe("consulta pelo WhatsApp: resposta por cobertura", () => {
  it("plano e degustação liberam o link da vídeo", () => {
    expect(consultaReplyFor({ decision: "COBERTA" })?.forceVideoLink).toBe(true);
    const trial = consultaReplyFor({ decision: "DEGUSTACAO" });
    expect(trial?.forceVideoLink).toBe(true);
    expect(trial?.text).toContain("grátis");
  });

  it("consulta paga mostra o preço da tabela única e não libera o link", () => {
    const reply = consultaReplyFor({
      decision: "PAGA",
      nonSubscriberCents: 14990,
      subscriberCents: 9990,
    });
    expect(reply?.forceVideoLink).toBe(false);
    expect(reply?.text).toContain("R$ 149,90");
    expect(reply?.text).toContain("R$ 99,90");
  });

  it.each(["HUMANO", "REGULARIZAR", "CANCELADO"] as const)("%s nunca libera o link", (decision) => {
    expect(consultaReplyFor({ decision })?.forceVideoLink).toBe(false);
  });

  it("sem cadastro e desligado não mudam a resposta", () => {
    expect(consultaReplyFor({ decision: "SEM_CADASTRO" })).toBeNull();
    expect(consultaReplyFor({ decision: "DESLIGADO" })).toBeNull();
  });

  it("o lembrete leva o link sozinho na linha", () => {
    expect(consultaReminderText("https://x.test/v/1").split("\n")).toContain("https://x.test/v/1");
  });
});

describe("consulta pelo WhatsApp: resolução com o banco", () => {
  const svc = (result: unknown) => ({ rpc: async () => result });

  it("cobertura coberta pede o link da vídeo", async () => {
    const out = await resolveConsultaReply(svc({ data: { decision: "COBERTA" } }), "c1", "pedir");
    expect(out?.forceVideoLink).toBe(true);
    expect(out?.decision).toBe("COBERTA");
  });

  it("flag desligada, erro e resposta vazia não mudam nada", async () => {
    expect(
      await resolveConsultaReply(svc({ data: { decision: "DESLIGADO" } }), "c1", "pedir"),
    ).toBeNull();
    expect(await resolveConsultaReply(svc({ data: null, error: {} }), "c1", "pedir")).toBeNull();
    expect(await resolveConsultaReply(svc(undefined), "c1", "pedir")).toBeNull();
    expect(
      await resolveConsultaReply(
        {
          rpc: async () => {
            throw new Error("x");
          },
        },
        "c1",
        "reenviar",
      ),
    ).toBeNull();
  });

  it("reenvio devolve o link da sessão ativa", async () => {
    const out = await resolveConsultaReply(
      svc({ data: { outcome: "ACTIVE", sessionUrl: "https://v.test/1" } }),
      "c1",
      "reenviar",
    );
    expect(out?.text).toContain("https://v.test/1");
    expect(out?.forceVideoLink).toBe(false);
  });
});

describe("consulta pelo WhatsApp: 24 horas", () => {
  it("às 3h da manhã a consulta e a 1ª grátis saem na hora, sem esperar horário comercial", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-10-27T06:00:00Z")); // 03:00 em São Paulo
    try {
      expect(detectConsultaIntent("quero uma consulta")).toBe("pedir");
      for (const decision of ["COBERTA", "DEGUSTACAO"] as const) {
        const out = await resolveConsultaReply(
          { rpc: async () => ({ data: { decision } }) },
          "c1",
          "pedir",
        );
        expect(out?.forceVideoLink).toBe(true);
      }
      const resend = await resolveConsultaReply(
        { rpc: async () => ({ data: { outcome: "ACTIVE", sessionUrl: "https://v.test/1" } }) },
        "c1",
        "reenviar",
      );
      expect(resend?.text).toContain("https://v.test/1");
    } finally {
      vi.useRealTimers();
    }
  });
});
