import { describe, expect, it } from "vitest";
import { atendimentoAbasVisiveis, resolverAtendimentoAba } from "@/lib/eva/atendimento-abas";

describe("abas do Atendimento (/inbox)", () => {
  it("preserva quem via /logs e /transfers", () => {
    expect(atendimentoAbasVisiveis("c_level")).toEqual(["ao-vivo", "historico", "transferencias"]);
    expect(atendimentoAbasVisiveis("admin")).toEqual(["ao-vivo", "historico", "transferencias"]);
    expect(atendimentoAbasVisiveis("client")).toEqual(["ao-vivo", "transferencias"]);
  });

  it("vendedor e supervisor seguem só com o Inbox ao vivo", () => {
    expect(atendimentoAbasVisiveis("seller")).toEqual(["ao-vivo"]);
    expect(atendimentoAbasVisiveis("supervisor")).toEqual(["ao-vivo"]);
    expect(atendimentoAbasVisiveis(null)).toEqual(["ao-vivo"]);
  });

  it("aba pedida sem permissão ou desconhecida cai em Ao vivo", () => {
    const vendedor = atendimentoAbasVisiveis("seller");
    expect(resolverAtendimentoAba("historico", vendedor)).toBe("ao-vivo");
    expect(resolverAtendimentoAba("x", atendimentoAbasVisiveis("c_level"))).toBe("ao-vivo");
    expect(resolverAtendimentoAba("historico", atendimentoAbasVisiveis("c_level"))).toBe(
      "historico",
    );
  });
});
