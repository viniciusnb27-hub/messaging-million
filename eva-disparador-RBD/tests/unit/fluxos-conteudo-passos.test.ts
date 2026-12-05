import { describe, expect, it } from "vitest";
import { carregarConteudoDosPassos, previaDoTexto } from "@/lib/eva/fluxos/conteudo-passos";

const rpc = { rpc: async () => ({ data: { body: "Oi {{nome}}, tudo bem?" }, error: null }) };
const cliente = {
  from: () => ({
    select: () => ({
      in: async () => ({
        data: [{ id: "a1", name: "Luna Vendas", status: "active", llm_model: "gpt-6-luna" }],
      }),
    }),
  }),
};

describe("conteúdo dos passos", () => {
  it("mostra o texto do binding e o agente com modelo", async () => {
    const r = await carregarConteudoDosPassos(rpc, cliente, "e1", [
      {
        id: "m1",
        type: "mensagem",
        config: { binding: { kind: "regua_texto", template_key: "D0" } },
      },
      { id: "m2", type: "mensagem", config: { texto: "Olá {{nome}}" } },
      { id: "g1", type: "agente", config: { agent_id: "a1" } },
    ]);
    expect(r.m1.texto).toBe("Oi {nome}, tudo bem?");
    expect(r.m2.texto).toBe("Olá {nome}");
    expect(r.g1.agente).toMatchObject({ nome: "Luna Vendas", modelo: "gpt-6-luna", ativo: true });
  });

  it("prévia não corta variável no meio", () => {
    expect(previaDoTexto("abc {nome} def", 7)).toBe("abc…");
    expect(previaDoTexto("curto")).toBe("curto");
  });
});
