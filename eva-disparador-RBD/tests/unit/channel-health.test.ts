import { describe, expect, it } from "vitest";
import {
  channelReasonLabel,
  parseChannelHealth,
  worstChannelStatus,
} from "@/lib/eva/channel-health";

const raw = {
  flag_ligada: true,
  aviso_externo_ligado: false,
  resumo: { ok: 1, atencao: 1, caido: 1 },
  canais: [
    {
      kind: "whatsapp",
      ref: "d1",
      label: "Aparelho A",
      status: "caido",
      motivo: "desconectado",
      empresa: "Yatta",
    },
    { kind: "email", ref: "resend", label: "E-mail", status: "atencao", motivo: "fila_atrasada" },
    { kind: "edge", ref: "fn", label: "Edge fn", status: "ok" },
    { kind: "desconhecido", ref: "x", label: "x", status: "ok" },
    { kind: "edge", ref: "y", label: "y", status: "quebrado" },
  ],
};

describe("channel-health", () => {
  it("lê canais válidos e descarta kind ou status desconhecido", () => {
    const h = parseChannelHealth(raw);
    expect(h?.rows).toHaveLength(3);
    expect(h?.flagOn).toBe(true);
    expect(h?.notifyOn).toBe(false);
    expect(h?.rows[0]).toMatchObject({ kind: "whatsapp", status: "caido", empresa: "Yatta" });
  });

  it("devolve null para formato inesperado", () => {
    expect(parseChannelHealth(null)).toBeNull();
    expect(parseChannelHealth({ canais: "x" })).toBeNull();
  });

  it("pior estado vem do resumo", () => {
    const h = parseChannelHealth(raw)!;
    expect(worstChannelStatus(h)).toBe("caido");
    expect(worstChannelStatus({ ...h, summary: { ok: 2, atencao: 1, caido: 0 } })).toBe("atencao");
    expect(worstChannelStatus({ ...h, summary: { ok: 2, atencao: 0, caido: 0 } })).toBe("ok");
  });

  it("traduz o motivo e mantém o código desconhecido", () => {
    expect(channelReasonLabel("desconectado")).toContain("QR");
    expect(channelReasonLabel("novo_motivo")).toBe("novo_motivo");
    expect(channelReasonLabel(null)).toBe("");
  });
});
