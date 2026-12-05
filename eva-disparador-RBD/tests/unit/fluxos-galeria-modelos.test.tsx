import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FluxoGaleriaModelos } from "@/components/eva/fluxos/FluxoGaleriaModelos";
import { createRpcFluxosDataSource, normalizarModelo } from "@/lib/eva/fluxos/data-source";

afterEach(cleanup);

const bruto = {
  key: "carrinho_pix_nao_gerado",
  nome: "Carrinho: PIX não gerado",
  categoria: "Cobrança",
  paraQueServe: "Lembra quem escolheu o plano e não gerou o PIX.",
  resultadoEsperado: "Mais pagamentos no primeiro dia.",
  quandoUsar: "Quando o lead passa do prazo.",
  diferenciais: {
    regras_travadas: ["SAIR vale em todos os chips", "janela de envio das 8h às 20h"],
  },
  graph: {
    nodes: [
      {
        id: "gat",
        type: "gatilho",
        label: "Carrinho: PIX não gerado",
        position: { x: 0, y: 0 },
        config: { event: "crm.stage.deadline_exceeded" },
      },
      {
        id: "m1",
        type: "mensagem",
        label: "Primeiro lembrete",
        position: { x: 280, y: 0 },
        config: { texto: "Oi, {{nome}}! Responda SAIR para parar.", exige_whatsapp_validado: true },
      },
    ],
    edges: [{ id: "e", source: "gat", target: "m1" }],
  },
};

describe("Galeria de modelos", () => {
  it("normaliza nome, objetivo, gatilho, mensagens e travas", () => {
    const m = normalizarModelo(bruto);
    expect(m.objetivo).toBe("Mais pagamentos no primeiro dia.");
    expect(m.gatilho).toBe("Carrinho: PIX não gerado");
    expect(m.mensagens).toEqual([
      { id: "m1", label: "Primeiro lembrete", texto: "Oi, {{nome}}! Responda SAIR para parar." },
    ]);
    expect(m.travas).toContain("SAIR vale em todos os chips");
  });

  it("mostra o cartão com o texto de cada mensagem e usa o modelo no clique", () => {
    const usar = vi.fn();
    render(
      <FluxoGaleriaModelos
        open
        onOpenChange={() => undefined}
        modelos={[normalizarModelo(bruto)]}
        carregando={false}
        erro={false}
        usando={null}
        onUsar={usar}
      />,
    );
    const cartao = screen.getByTestId("fluxo-modelo");
    expect(cartao).toHaveTextContent("Carrinho: PIX não gerado");
    expect(cartao).toHaveTextContent("Objetivo: Mais pagamentos no primeiro dia.");
    expect(cartao).toHaveTextContent("Gatilho: Carrinho: PIX não gerado");
    expect(cartao).toHaveTextContent("Oi, {{nome}}! Responda SAIR para parar.");
    expect(cartao).toHaveTextContent("Travas: SAIR vale em todos os chips");
    fireEvent.click(screen.getByTestId("fluxo-modelo-usar"));
    expect(usar).toHaveBeenCalledWith(expect.objectContaining({ key: "carrinho_pix_nao_gerado" }));
  });

  it("a fonte RPC usa só as RPCs de leitura da galeria e a de cópia em rascunho", async () => {
    const rpc = vi.fn(async (fn: string) =>
      fn === "eva_flow_templates"
        ? { data: [bruto], error: null }
        : { data: { flowId: "f1", name: "Carrinho", status: "RASCUNHO" }, error: null },
    );
    const fonte = createRpcFluxosDataSource(rpc);
    expect((await fonte.listarModelos("emp")).map((m) => m.key)).toEqual([
      "carrinho_pix_nao_gerado",
    ]);
    expect(await fonte.usarModelo("emp", "carrinho_pix_nao_gerado")).toEqual({
      id: "f1",
      name: "Carrinho",
    });
    expect(rpc.mock.calls.map((c) => c[0])).toEqual([
      "eva_flow_templates",
      "eva_flow_template_use",
    ]);
  });
});
