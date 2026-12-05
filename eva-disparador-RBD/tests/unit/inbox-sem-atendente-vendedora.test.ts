import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { mostraSemAtendente } from "@/lib/eva/unrouted-inbound";

describe("Inbox: painel Sem atendente", () => {
  it("aparece para a operação, inclusive a vendedora da franquia (o banco filtra)", () => {
    expect(mostraSemAtendente({ isClient: false })).toBe(true);
  });

  it("não aparece no acesso de cliente", () => {
    expect(mostraSemAtendente({ isClient: true })).toBe(false);
  });

  it("o Inbox não esconde mais o painel da vendedora da franquia", () => {
    const source = readFileSync("src/pages/InboxPage.tsx", "utf8");
    expect(source).toContain("mostraSemAtendente({ isClient }) ? <UnroutedInboundPanel");
    expect(source).not.toMatch(/!vendedorFranquia \? <UnroutedInboundPanel/);
  });
});
