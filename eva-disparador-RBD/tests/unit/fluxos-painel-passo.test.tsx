import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FluxoListaPassos } from "@/components/eva/fluxos/FluxoListaPassos";
import { createRpcFluxosDataSource } from "@/lib/eva/fluxos/data-source";
import type { FluxoGraph } from "@/lib/eva/fluxos/types";

afterEach(cleanup);

const graph: FluxoGraph = {
  nodes: [
    {
      id: "gat",
      type: "gatilho",
      label: "Entrou",
      position: { x: 0, y: 0 },
      config: { event: "x" },
    },
    {
      id: "m1",
      type: "mensagem",
      label: "Primeiro lembrete",
      position: { x: 200, y: 0 },
      config: { texto: "Oi {{nome}}, tudo bem? Responda SAIR para sair.", canal: "whatsapp" },
    },
  ] as FluxoGraph["nodes"],
  edges: [{ id: "e1", source: "gat", target: "m1" }],
};

describe("Painel por passo", () => {
  it("mostra os números na lista e abre os leads do passo ao clicar", () => {
    const abrir = vi.fn();
    render(
      <FluxoListaPassos
        graph={graph}
        selectedNodeId={null}
        errosPorNo={{}}
        painelPorNo={{ m1: { agora: 2, enviadas: 10, respondidas: 4, sair: 1, compraram: 3 } }}
        onAbrirClientes={abrir}
        onSelecionar={() => undefined}
        onAbrirEditor={() => undefined}
      />,
    );
    const painel = screen.getByTestId("fluxo-lista-painel");
    expect(painel).toHaveTextContent("2 agora");
    expect(painel).toHaveTextContent("10 saíram");
    expect(painel).toHaveTextContent("4 resp.");
    expect(painel).toHaveTextContent("1 SAIR");
    expect(painel).toHaveTextContent("3 compraram");
    fireEvent.click(painel);
    expect(abrir).toHaveBeenCalledWith("m1");
  });

  it("sem painel (flag desligada) a lista fica como antes", () => {
    render(
      <FluxoListaPassos
        graph={graph}
        selectedNodeId={null}
        errosPorNo={{}}
        onSelecionar={() => undefined}
        onAbrirEditor={() => undefined}
      />,
    );
    expect(screen.queryByTestId("fluxo-lista-painel")).toBeNull();
  });

  it("a fonte RPC lê eva_flow_step_panel e normaliza os números", async () => {
    const rpc = vi.fn(async () => ({
      data: {
        passos: [
          { nodeId: "m1", agora: 1, enviadas: "3", respondidas: 2, sair: 1, compraram: 1 },
          { agora: 9 },
        ],
      },
      error: null,
    }));
    const fonte = createRpcFluxosDataSource(rpc);
    const painel = await fonte.painelPorPasso("flow-1");
    expect(rpc).toHaveBeenCalledWith("eva_flow_step_panel", { p_flow: "flow-1", p_days: 30 });
    expect(painel).toEqual({
      m1: { agora: 1, enviadas: 3, respondidas: 2, sair: 1, compraram: 1 },
    });
  });
});
