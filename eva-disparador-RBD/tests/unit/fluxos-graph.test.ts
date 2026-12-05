import { describe, expect, it, vi } from "vitest";
import {
  createExemploFluxosDataSource,
  createFluxosDataSourceComRecuo,
  createRpcFluxosDataSource,
  normalizarDetalhe,
  rpcAindaNaoExiste,
} from "@/lib/eva/fluxos/data-source";
import {
  atualizarNo,
  formatarConversao,
  graphsIguais,
  normalizarGraph,
  removerNo,
  temErro,
  validarGraph,
} from "@/lib/eva/fluxos/graph-utils";
import { criarNo, regrasDoNo, resumoDoNo } from "@/lib/eva/fluxos/node-catalog";
import {
  calorPorNo,
  compararGraphs,
  ordemDeLeitura,
  organizarAutomaticamente,
} from "@/lib/eva/fluxos/layout";
import { GRAFO_COBRANCA, GRAFO_VENDA } from "@/lib/eva/fluxos/sample-data";
import { LEAD_FICTICIO_PADRAO, simularLocalmente } from "@/lib/eva/fluxos/simulador-local";
import { FLUXO_NODE_TYPES } from "@/lib/eva/fluxos/types";
import { validarNo } from "@/lib/eva/fluxos/validacao";
import {
  graphParaMotor,
  vendedorParaEditor,
  vendedorParaMotor,
} from "@/lib/eva/fluxos/vendedor-motor";

describe("normalizarGraph", () => {
  it("aceita o jsonb do banco e guarda as saídas do nó e descarta nós fora do contrato", () => {
    const graph = normalizarGraph({
      nodes: [
        { id: "a", type: "gatilho", label: "Lead novo", position: { x: "10", y: 20 }, config: {} },
        { id: "b", type: "inexistente", label: "x", position: { x: 0, y: 0 } },
        { id: "c", type: "fim", position: {}, regras: ["cortesia_30_dias", 42], trilho: "venda" },
      ],
      edges: [
        { id: "e1", source: "a", target: "c", condition: "talvez" },
        { source: "a", target: "b" },
      ],
      trilhos: [{ key: "venda", label: "Venda", x: 0, width: 10 }],
    });
    expect(graph.nodes.map((n) => n.id)).toEqual(["a", "c"]);
    expect(graph.nodes[0].position).toEqual({ x: 10, y: 20 });
    expect(graph.nodes[1].label).toBe("fim");
    expect(graph.nodes[1].regras).toEqual(["cortesia_30_dias"]);
    expect(graph.nodes[1].trilho).toBe("venda");
    expect(graph.edges).toEqual([{ id: "e1", source: "a", target: "c", condition: "talvez" }]);
    expect(graph.trilhos?.[0].width).toBe(120);
  });

  it("devolve vazio para lixo", () => {
    expect(normalizarGraph(null)).toEqual({ nodes: [], edges: [] });
    expect(normalizarGraph("x")).toEqual({ nodes: [], edges: [] });
  });
});

describe("validarGraph", () => {
  it("os Flows de exemplo publicáveis não têm erro", () => {
    expect(temErro(validarGraph(GRAFO_VENDA))).toBe(false);
    expect(temErro(validarGraph(GRAFO_COBRANCA))).toBe(false);
  });

  it("exige um gatilho e as duas saídas da condição", () => {
    const problemas = validarGraph({
      nodes: [
        criarNo("condicao", { x: 0, y: 0 }, { id: "c", label: "Pagou?" }),
        criarNo("fim", { x: 0, y: 0 }, { id: "f" }),
      ],
      edges: [{ id: "e", source: "c", target: "f", condition: "sim" }],
    });
    expect(problemas.map((p) => p.mensagem)).toEqual(
      expect.arrayContaining([
        "O fluxo precisa de um gatilho para começar.",
        'A condição "Pagou?" precisa das saídas sim e não.',
      ]),
    );
    expect(temErro(problemas)).toBe(true);
  });
});

describe("edição do grafo", () => {
  it("atualizar mescla a configuração e remover apaga as ligações", () => {
    const base = GRAFO_COBRANCA;
    const editado = atualizarNo(base, "espera-10d", { config: { dias: 7 } });
    expect(editado.nodes.find((n) => n.id === "espera-10d")?.config).toEqual({ dias: 7 });
    expect(graphsIguais(base, editado)).toBe(false);
    expect(graphsIguais(base, { ...base })).toBe(true);

    const semLembrete = removerNo(base, "lembrete");
    expect(semLembrete.nodes.some((n) => n.id === "lembrete")).toBe(false);
    expect(semLembrete.edges.some((e) => e.source === "lembrete" || e.target === "lembrete")).toBe(
      false,
    );
  });

  it("formata a conversão como percentual", () => {
    expect(formatarConversao(0.643)).toBe("64%");
    expect(formatarConversao(null)).toBeNull();
    expect(formatarConversao(2)).toBe("100%");
  });
});

describe("catálogo de nós", () => {
  it("todo tipo tem configuração padrão e resumo em PT-BR", () => {
    for (const type of FLUXO_NODE_TYPES) {
      const node = criarNo(type, { x: 0, y: 0 });
      expect(node.type).toBe(type);
      expect(resumoDoNo(node)).toBeTruthy();
    }
  });

  it("a leitura da resposta (intencao) sobrevive ao abrir e salvar o desenho", () => {
    const g = normalizarGraph({
      nodes: [
        {
          id: "a",
          type: "intencao",
          label: "Lê",
          position: { x: 0, y: 0 },
          config: { aguardar_horas: 12 },
        },
        {
          id: "b",
          type: "fim",
          label: "Fim",
          position: { x: 1, y: 0 },
          config: { resultado: "concluido" },
        },
      ],
      edges: [{ id: "e1", source: "a", target: "b", condition: "sem_resposta" }],
    });
    expect(g.nodes.map((n) => n.type)).toEqual(["intencao", "fim"]);
    expect(g.edges[0].condition).toBe("sem_resposta");
    expect(validarNo("intencao", { aguardar_horas: 12 })).toEqual({});
    expect(validarNo("intencao", { aguardar_horas: 500 }).aguardar_horas).toBeTruthy();
  });

  it("o vendedor do editor (objeto) e o do motor (lista) se traduzem nos dois sentidos", () => {
    const doEditor = {
      criterios: {
        b2b_5_mais: true,
        pediu_humano: true,
        objecao_voltas: 3,
        revenda_franquia: false,
      },
      sla_horas: 2,
      sla_acao: "diretoria",
    };
    const motor = vendedorParaMotor(doEditor);
    expect(motor.criterios).toEqual([
      { tipo: "b2b_vidas" },
      { tipo: "pediu_humano" },
      { tipo: "objecao_voltas", valor: 3 },
    ]);
    expect(motor.sla_destino).toBe("diretoria");
    expect(motor).not.toHaveProperty("sla_acao");
    // idempotente: o que já é do motor passa igual
    expect(vendedorParaMotor(motor).criterios).toEqual(motor.criterios);
    const volta = vendedorParaEditor(motor);
    expect(volta.criterios).toEqual({ b2b_5_mais: true, pediu_humano: true, objecao_voltas: 3 });
    expect(volta.sla_acao).toBe("diretoria");
    // abrir um desenho vindo do banco já entrega o formato do editor
    const g = normalizarGraph({
      nodes: [
        {
          id: "v",
          type: "vendedor",
          label: "V",
          position: { x: 0, y: 0 },
          config: { criterios: [{ tipo: "pediu_humano" }], sla_destino: "eva", sla_horas: 2 },
        },
      ],
      edges: [],
    });
    expect((g.nodes[0].config as Record<string, unknown>).criterios).toEqual({
      pediu_humano: true,
    });
    expect(graphParaMotor(g).nodes[0].config).toMatchObject({
      criterios: [{ tipo: "pediu_humano" }],
      sla_destino: "eva",
    });
  });

  it("declara as regras do Flow no nó em que valem", () => {
    expect(regrasDoNo({ type: "mensagem" })).toEqual(
      expect.arrayContaining(["janela_envio", "optout_todos_chips", "cancelado_nao_recebe"]),
    );
    expect(regrasDoNo({ type: "financeiro", regras: ["carencia_10_dias"] })).toContain(
      "isentos_nao_cobrados",
    );
    expect(regrasDoNo({ type: "vendedor" })).toContain("vendedor_so_premonta");
    // Sem repetição quando o nó declara uma regra que o tipo já traz.
    expect(regrasDoNo({ type: "financeiro", regras: ["isentos_nao_cobrados"] })).toHaveLength(4);
  });
});

describe("simularLocalmente", () => {
  it("segue o caminho sim/não com o lead fictício, sem efeito", () => {
    const pagou = simularLocalmente(GRAFO_VENDA, {
      ...LEAD_FICTICIO_PADRAO,
      pagou: true,
      vidas: 1,
    });
    expect(pagou.map((p) => p.node_id)).toEqual([
      "gatilho",
      "agente-venda",
      "cond-b2b",
      "etapa-proposta",
      "link",
      "cond-pagou",
      "ativa-lsx",
      "boas-vindas",
      "fim-ganho",
    ]);
    expect(pagou.find((p) => p.node_id === "boas-vindas")?.efeito_externo).toBe(true);

    const b2b = simularLocalmente(GRAFO_VENDA, {
      ...LEAD_FICTICIO_PADRAO,
      vidas: 12,
      pagou: false,
    });
    expect(b2b.map((p) => p.node_id)).toContain("vendedor");
    expect(b2b.at(-1)?.node_id).toBe("fim-perdido");
  });

  it("sem gatilho não acontece nada", () => {
    expect(simularLocalmente({ nodes: [], edges: [] }, LEAD_FICTICIO_PADRAO)).toEqual([]);
  });
});

describe("fonte de dados", () => {
  it("o exemplo salva versões e publica", async () => {
    const fonte = createExemploFluxosDataSource();
    const lista = await fonte.listarFluxos("x");
    expect(lista.map((f) => f.name)).toContain("Venda MobiMedical");
    const detalhe = await fonte.obterFluxo("flow-venda");
    expect(detalhe.versions[0].version).toBe(3);
    const nova = await fonte.salvarRascunho("flow-venda", GRAFO_VENDA, "teste");
    expect(nova.version).toBe(4);
    await fonte.publicar("flow-venda", nova.id);
    expect((await fonte.obterFluxo("flow-venda")).flow.current_version_id).toBe(nova.id);
    const contagens = await fonte.contagensAoVivo("flow-venda", GRAFO_VENDA);
    expect(contagens.nodes["agente-venda"].leads).toBe(31);
    expect(contagens.edges.e1.conversao).not.toBeNull();
    expect((await fonte.problemasDoSupervisor("x")).length).toBeGreaterThan(0);
  });

  it("o adaptador RPC chama as funções do contrato", async () => {
    const rpc = vi.fn(async (fn: string) => {
      if (fn === "eva_flows_list")
        return {
          data: [{ id: "f1", name: "Venda", kind: "SISTEMA", status: "PUBLICADO" }],
          error: null,
        };
      if (fn === "eva_flow_get")
        return {
          data: {
            flow: { id: "f1", name: "Venda" },
            versions: [{ id: "v1", flow_id: "f1", version: 1, graph: GRAFO_COBRANCA }],
          },
          error: null,
        };
      return { data: null, error: null };
    });
    const fonte = createRpcFluxosDataSource(rpc);
    const lista = await fonte.listarFluxos("emp");
    expect(rpc).toHaveBeenCalledWith("eva_flows_list", { p_empresa: "emp" });
    expect(lista[0]).toMatchObject({ id: "f1", kind: "SISTEMA", status: "PUBLICADO" });
    const detalhe = await fonte.obterFluxo("f1");
    expect(detalhe.versions[0].graph.nodes.length).toBe(GRAFO_COBRANCA.nodes.length);
    await fonte.salvarRascunho("f1", GRAFO_COBRANCA, "n");
    expect(rpc).toHaveBeenCalledWith("eva_flow_save_draft", {
      p_flow: "f1",
      p_graph: GRAFO_COBRANCA,
      p_note: "n",
    });
    await fonte.publicar("f1", "v1");
    expect(rpc).toHaveBeenCalledWith("eva_flow_publish", { p_flow: "f1", p_version: "v1" });
  });

  it("normaliza o detalhe plano e ordena versões da mais nova para a mais velha", () => {
    const detalhe = normalizarDetalhe({
      id: "f",
      name: "x",
      versions: [
        { id: "a", version: 1 },
        { id: "b", version: 2 },
      ],
    });
    expect(detalhe.flow.id).toBe("f");
    expect(detalhe.versions.map((v) => v.id)).toEqual(["b", "a"]);
  });

  it("recua para o exemplo quando a RPC ainda não existe e avisa", async () => {
    const rpc = createRpcFluxosDataSource(async () => ({
      data: null,
      error: {
        message: "Could not find the function public.eva_flows_list in the schema cache",
        code: "PGRST202",
      },
    }));
    const onRecuo = vi.fn();
    const fonte = createFluxosDataSourceComRecuo(rpc, createExemploFluxosDataSource(), onRecuo);
    const lista = await fonte.listarFluxos("emp");
    expect(lista.length).toBe(3);
    expect(onRecuo).toHaveBeenCalledWith("exemplo");
    expect(rpcAindaNaoExiste({ code: "42883" })).toBe(true);
    expect(rpcAindaNaoExiste({ message: "permission denied" })).toBe(false);
  });

  it("outros erros da RPC não recuam", async () => {
    const rpc = createRpcFluxosDataSource(async () => ({
      data: null,
      error: { message: "permission denied for function eva_flows_list", code: "42501" },
    }));
    const fonte = createFluxosDataSourceComRecuo(rpc, createExemploFluxosDataSource(), vi.fn());
    await expect(fonte.listarFluxos("emp")).rejects.toThrow(/permission denied/);
  });
});

describe("layout e comparação", () => {
  it("organiza em camadas da esquerda para a direita a partir do gatilho", () => {
    const organizado = organizarAutomaticamente(GRAFO_VENDA);
    const x = (id: string) => organizado.nodes.find((n) => n.id === id)!.position.x;
    expect(x("gatilho")).toBeLessThan(x("agente-venda"));
    expect(x("agente-venda")).toBeLessThan(x("cond-b2b"));
    expect(x("cond-pagou")).toBeLessThan(x("ativa-lsx"));
    expect(organizado.nodes.length).toBe(GRAFO_VENDA.nodes.length);
    expect(organizado.edges).toEqual(GRAFO_VENDA.edges);
  });

  it("compara duas versões e diz o que mudou", () => {
    const depois = removerNo(
      atualizarNo(GRAFO_COBRANCA, "espera-10d", { config: { dias: 7 } }),
      "lembrete",
    );
    const diff = compararGraphs(GRAFO_COBRANCA, depois);
    expect(diff.nos_removidos.map((n) => n.id)).toEqual(["lembrete"]);
    expect(diff.nos_alterados.map((d) => d.depois.id)).toEqual(["espera-10d"]);
    expect(diff.ligacoes_removidas.length).toBe(2);
    expect(compararGraphs(GRAFO_COBRANCA, GRAFO_COBRANCA).nos_alterados).toEqual([]);
  });

  it("ordem de leitura começa no gatilho e cobre todos os nós", () => {
    const ordem = ordemDeLeitura(GRAFO_VENDA).map((n) => n.id);
    expect(ordem[0]).toBe("gatilho");
    expect(ordem[1]).toBe("agente-venda");
    expect(new Set(ordem).size).toBe(GRAFO_VENDA.nodes.length);
  });

  it("mapa de calor aponta onde mais gente trava", () => {
    const calor = calorPorNo(GRAFO_VENDA, {
      "agente-venda": { leads: 31 },
      "espera-72h": { leads: 20 },
      "fim-ganho": { leads: 99 },
      gatilho: { leads: 48 },
    });
    expect(calor["agente-venda"]).toBe(2);
    expect(calor["espera-72h"]).toBe(1);
    expect(calor["fim-ganho"]).toBeUndefined();
    expect(calor.gatilho).toBeUndefined();
  });
});
