import { describe, expect, it } from "vitest";
import { createRpcFluxosDataSource } from "@/lib/eva/fluxos/data-source";
import { normalizarGraph } from "@/lib/eva/fluxos/graph-utils";
import { resumoDoNo } from "@/lib/eva/fluxos/node-catalog";
import type { FluxoGraphNode } from "@/lib/eva/fluxos/types";

// Respostas copiadas das RPCs reais (banco local da integração W6): o adaptador da tela tem que
// entender o formato do banco, não só o do contrato.
function fonteCom(respostas: Record<string, unknown>) {
  const chamadas: { fn: string; args: Record<string, unknown> }[] = [];
  const fonte = createRpcFluxosDataSource(async (fn, args) => {
    chamadas.push({ fn, args });
    return { data: respostas[fn] ?? null, error: null };
  });
  return { fonte, chamadas };
}

describe("adaptador das RPCs reais de fluxos", () => {
  it("lista os fluxos no formato do banco (camelCase)", async () => {
    const { fonte } = fonteCom({
      eva_flows_list: [
        {
          id: "f1",
          kind: "SISTEMA",
          name: "Venda",
          status: "PUBLICADO",
          empresaId: "e1",
          productKey: "MOBIMEDICAL",
          currentVersionId: "v1",
          createdAt: "2026-10-27T01:50:50+00:00",
        },
      ],
    });
    const [f] = await fonte.listarFluxos("e1");
    expect(f).toMatchObject({
      id: "f1",
      empresa_id: "e1",
      kind: "SISTEMA",
      status: "PUBLICADO",
      product_key: "MOBIMEDICAL",
      current_version_id: "v1",
    });
  });

  it("abre o fluxo com o rascunho, o publicado e o histórico de versões", async () => {
    const graph = { nodes: [{ id: "g", type: "gatilho", label: "G", config: {} }], edges: [] };
    const { fonte } = fonteCom({
      eva_flow_get: {
        id: "f1",
        kind: "CUSTOM",
        name: "Reativar",
        status: "RASCUNHO",
        empresaId: "e1",
        draft: { id: "v2", version: 2, graph, note: "n", createdAt: "2026-10-27T02:00:00+00:00" },
        published: null,
        versions: [
          {
            id: "v2",
            version: 2,
            note: "n",
            createdAt: "2026-10-27T02:00:00+00:00",
            publicada: false,
          },
          {
            id: "v1",
            version: 1,
            note: "Versão inicial",
            graph,
            createdAt: "2026-10-27T01:00:00+00:00",
          },
        ],
      },
    });
    const d = await fonte.obterFluxo("f1");
    expect(d.versions.map((v) => v.version)).toEqual([2, 1]);
    expect(d.versions[0].graph.nodes).toHaveLength(1);
    expect(d.versions[1].graph.nodes).toHaveLength(1);
    expect(d.versions[0].flow_id).toBe("f1");
  });

  it("salvar rascunho devolve a versão nova com o desenho enviado", async () => {
    const { fonte, chamadas } = fonteCom({
      eva_flow_save_draft: { ok: true, version: 3, versionId: "v3" },
    });
    const graph = normalizarGraph({
      nodes: [{ id: "g", type: "gatilho", label: "G", config: {} }],
      edges: [],
      settings: { sai_quando: ["pagou"] },
    });
    const v = await fonte.salvarRascunho("f1", graph, "nota");
    expect(v).toMatchObject({ id: "v3", version: 3, flow_id: "f1", note: "nota" });
    expect(chamadas[0].args.p_graph).toMatchObject({ settings: { sai_quando: ["pagou"] } });
    expect(v.graph.settings?.sai_quando).toEqual(["pagou"]);
  });

  it("contadores: lista por nó e por seta viram mapas; conversão de % para 0 a 1", async () => {
    const { fonte } = fonteCom({
      eva_flow_live_counts: {
        atualizadoEm: "2026-10-27T02:00:00+00:00",
        nodes: [{ nodeId: "a", agora: 4, passaram: 9, bloqueados: 0 }],
        edges: [{ edgeId: "e1", source: "a", target: "b", passaram: 3, conversao: 33.3 }],
      },
    });
    const c = await fonte.contagensAoVivo("f1", { nodes: [], edges: [] });
    expect(c.nodes.a.leads).toBe(4);
    expect(c.edges.e1.total).toBe(3);
    expect(c.edges.e1.conversao).toBeCloseTo(0.333, 3);
    expect(c.generated_at).toBe("2026-10-27T02:00:00+00:00");
  });

  it("simulação: passos do banco com nó, motivo, bloqueio e agente de cada passo", async () => {
    const { fonte } = fonteCom({
      eva_flow_simulate: {
        steps: [
          {
            ordem: 1,
            nodeId: "g",
            type: "gatilho",
            label: "Lead",
            status: "OK",
            motivo: "Lead",
            horasDesdeInicio: 0,
          },
          {
            ordem: 2,
            nodeId: "a1",
            type: "agente",
            label: "Qualifica",
            status: "OK",
            motivo: "Passaria a conversa para o agente Qualificador, com o objetivo: Qualificar.",
            horasDesdeInicio: 0,
          },
          {
            ordem: 3,
            nodeId: "m",
            type: "mensagem",
            label: "Msg",
            status: "BLOQUEADO",
            motivo: "Cliente cancelado não recebe mensagem.",
            horasDesdeInicio: 1448.9,
          },
        ],
      },
    });
    const passos = await fonte.simular(
      "f1",
      "v1",
      { nodes: [], edges: [] },
      {
        nome: "Maria",
        status_cliente: "OPORTUNIDADE",
        etapa: "NOVO_LEAD",
        produto: "MOBIMEDICAL",
        vidas: 1,
        respondeu: false,
        pagou: false,
      },
    );
    expect(passos.map((p) => p.node_id)).toEqual(["g", "a1", "m"]);
    expect(passos[1].descricao).toContain("agente Qualificador");
    expect(passos[1].efeito_externo).toBe(false);
    expect(passos[2].descricao).toBe("Bloqueado: Cliente cancelado não recebe mensagem.");
    expect(passos[2].efeito_externo).toBe(false);
    expect(passos[2].horas_acumuladas).toBeCloseTo(1448.9);
  });

  it("execuções: busca por fluxo e traduz o status do banco", async () => {
    const { fonte, chamadas } = fonteCom({
      eva_flows_list: [{ id: "f9", kind: "CUSTOM", name: "Reativar" }],
      eva_flow_runs_list: [
        {
          id: "r1",
          lead: "Maria",
          status: "ATIVO",
          nodeId: "e",
          inicio: "2026-10-27T01:00:00Z",
          atualizado: "2026-10-27T01:05:00Z",
        },
        { id: "r2", lead: "Ana", status: "CONCLUIDO", nodeId: "f", inicio: "2026-10-26T01:00:00Z" },
      ],
    });
    const lista = await fonte.listarExecucoes("e1");
    expect(chamadas.find((c) => c.fn === "eva_flow_runs_list")?.args).toMatchObject({
      p_flow: "f9",
    });
    expect(lista.map((r) => [r.lead_ref, r.status, r.flow_name])).toEqual([
      ["Maria", "EM_ANDAMENTO", "Reativar"],
      ["Ana", "CONCLUIDA", "Reativar"],
    ]);
  });

  it("supervisor, resultados e clientes do nó no formato do banco", async () => {
    const { fonte } = fonteCom({
      eva_supervisor_problemas: {
        ligado: true,
        total: 1,
        problemas: [
          {
            id: "p1",
            checagem: "LEAD_PARADO",
            titulo: "Lead parado",
            severidade: "ERROR",
            problema: "Parado há 3 dias",
            sugestao: "Mover a etapa",
            detectado_em: "2026-10-27T01:00:00Z",
          },
        ],
      },
      eva_flow_results: {
        janelaDias: 30,
        entradas: 10,
        vendas: 2,
        receitaCentavos: 11980,
        custoIaCentavos: 40,
        tempoMedioHorasAteVenda: 5.5,
      },
      eva_flow_node_leads: {
        itens: [{ leadId: "l1", nome: "Maria", etapa: "Novo lead", desde: "2026-10-27T01:00:00Z" }],
        total: 1,
      },
    });
    const [p] = await fonte.problemasDoSupervisor("e1");
    expect(p).toMatchObject({
      id: "p1",
      severidade: "alta",
      descricao: "Parado há 3 dias",
      tipo: "LEAD_PARADO",
    });
    const r = await fonte.resultadosDoFlow("f1");
    expect(r).toMatchObject({
      periodo_dias: 30,
      receita_cents: 11980,
      custo_ia_cents: 40,
      tempo_medio_venda_horas: 5.5,
    });
    const [c] = await fonte.clientesNoNo("f1", "n1");
    expect(c).toMatchObject({ id: "l1", nome: "Maria" });
  });
});

describe("desenho do fluxo", () => {
  it("guarda as saídas do vendedor, as configurações e o resto do desenho", () => {
    const g = normalizarGraph({
      nodes: [
        { id: "v", type: "vendedor", label: "Vendedor", config: { sla_horas: 2 } },
        { id: "p", type: "etapa_crm", label: "Proposta", config: { funnel_key: "PROPOSTA" } },
      ],
      edges: [{ id: "e1", source: "v", target: "p", condition: "proposta_enviada" }],
      settings: { sai_quando: ["pagou", "sair"] },
      lanes: [{ id: "VENDA" }],
    });
    expect(g.edges[0].condition).toBe("proposta_enviada");
    expect(g.settings?.sai_quando).toEqual(["pagou", "sair"]);
    expect((g as unknown as { lanes: unknown[] }).lanes).toHaveLength(1);
  });

  it("o nó de agente mostra o nome do agente ligado ao passo", () => {
    const no = {
      id: "a",
      type: "agente",
      label: "Qualifica",
      position: { x: 0, y: 0 },
      config: { agent_id: "x", agent_name: "Qualificador", objetivo: "Qualificar" },
    } as FluxoGraphNode;
    expect(resumoDoNo(no)).toContain("Qualificador");
  });
});
