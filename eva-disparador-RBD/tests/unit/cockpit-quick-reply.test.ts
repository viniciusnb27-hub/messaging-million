import { describe, expect, it } from "vitest";
import {
  applyQuickReply,
  detectSlashQuery,
  filterQuickReplies,
} from "@/components/eva/vender/QuickReplyPopover";
import type { QuickReply } from "@/lib/eva/seller-tools-client";

const make = (id: string, title: string, body: string, active = true): QuickReply => ({
  id,
  teamId: null,
  title,
  body,
  active,
});

describe("respostas rápidas: comando /", () => {
  it("só abre com / no começo ou depois de espaço", () => {
    expect(detectSlashQuery("/")).toBe("");
    expect(detectSlashQuery("/pre")).toBe("pre");
    expect(detectSlashQuery("Oi! /pre")).toBe("pre");
    expect(detectSlashQuery("Oi,\n/pre")).toBe("pre");
    expect(detectSlashQuery("www.site.com/pre")).toBeNull();
    expect(detectSlashQuery("/pre depois")).toBeNull();
    expect(detectSlashQuery("sem barra")).toBeNull();
  });

  it("filtra por título ou texto, ignora acento e maiúscula, e esconde as inativas", () => {
    const list = [
      make("1", "Olá", "Bom dia"),
      make("2", "Preço", "Plano individual"),
      make("3", "Antiga", "Texto velho", false),
    ];
    expect(filterQuickReplies(list, "").map((item) => item.id)).toEqual(["1", "2"]);
    expect(filterQuickReplies(list, "ola").map((item) => item.id)).toEqual(["1"]);
    expect(filterQuickReplies(list, "INDIVIDUAL").map((item) => item.id)).toEqual(["2"]);
    expect(filterQuickReplies(list, "antiga")).toEqual([]);
  });

  it("troca só o /comando final pelo texto e mantém o resto", () => {
    expect(applyQuickReply("/pre", { body: "Plano X" })).toBe("Plano X");
    expect(applyQuickReply("Oi, Ana! /pre", { body: "Plano X" })).toBe("Oi, Ana! Plano X");
    expect(applyQuickReply("sem comando", { body: "Plano X" })).toBe("sem comando");
  });
});
