import { normalizarGraph } from "./graph-utils";
import { graphParaMotor } from "./vendedor-motor";
import {
  EXECUCOES_EXEMPLO,
  RESULTADOS_EXEMPLO,
  clientesNoNoExemplo,
  FLUXOS_EXEMPLO,
  PROBLEMAS_EXEMPLO,
  VERSOES_EXEMPLO,
  contagensExemplo,
} from "./sample-data";
import { simularLocalmente } from "./simulador-local";
import type {
  FluxoClienteNoNo,
  FluxoModelo,
  FluxoPainelPasso,
  FluxoContagens,
  FluxoResultados,
  FluxoDetalhe,
  FluxoExecucao,
  FluxoGraph,
  FluxoLeadFicticio,
  FluxoResumo,
  FluxoSimulacaoPasso,
  FluxoVersao,
  SupervisorProblema,
} from "./types";

/**
 * Interface única entre a tela e os dados. Dois adaptadores:
 * - `createRpcFluxosDataSource`: as RPCs do contrato (W1) e `eva_supervisor_problemas` (W7);
 * - `createExemploFluxosDataSource`: dados de exemplo em memória, até o schema chegar.
 * `createFluxosDataSourceComRecuo` tenta a RPC e, se ela ainda não existir, usa o exemplo e avisa.
 */
export type FluxosOrigem = "rpc" | "exemplo";

export interface FluxosDataSource {
  listarFluxos(empresaId: string): Promise<FluxoResumo[]>;
  obterFluxo(flowId: string): Promise<FluxoDetalhe>;
  salvarRascunho(flowId: string, graph: FluxoGraph, note: string | null): Promise<FluxoVersao>;
  publicar(flowId: string, versionId: string): Promise<void>;
  pausar(flowId: string): Promise<void>;
  criarFluxo(empresaId: string, name: string, productKey: string | null): Promise<FluxoResumo>;
  simular(
    flowId: string,
    versionId: string | null,
    graph: FluxoGraph,
    lead: FluxoLeadFicticio,
  ): Promise<FluxoSimulacaoPasso[]>;
  contagensAoVivo(flowId: string, graph: FluxoGraph): Promise<FluxoContagens>;
  listarExecucoes(empresaId: string, flowId?: string | null): Promise<FluxoExecucao[]>;
  problemasDoSupervisor(empresaId: string): Promise<SupervisorProblema[]>;
  /** Item 14: aplica a sugestão do Supervisor (RPC `eva_supervisor_corrigir`). */
  corrigirProblema(problemaId: string): Promise<void>;
  /** Item 18: resultados do Flow (RPC `eva_flow_results`, dados da W4). */
  resultadosDoFlow(flowId: string): Promise<FluxoResultados | null>;
  /** Item 19: quem está num nó agora (RPC `eva_flow_node_leads`). */
  clientesNoNo(flowId: string, nodeId: string): Promise<FluxoClienteNoNo[]>;
  /** Painel por passo dos últimos 30 dias (RPC `eva_flow_step_panel`, atrás da flag). */
  painelPorPasso(flowId: string): Promise<Record<string, FluxoPainelPasso>>;
  /** Galeria de modelos prontos (RPC `eva_flow_templates`, atrás da flag). */
  listarModelos(empresaId: string): Promise<FluxoModelo[]>;
  /** Cria uma cópia em RASCUNHO do modelo (RPC `eva_flow_template_use`). Nada liga sozinho. */
  usarModelo(empresaId: string, key: string): Promise<{ id: string; name: string }>;
}

type RpcResult = { data: unknown; error: { message?: string; code?: string } | null };
export type RpcCaller = (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;

function asArray<T>(data: unknown): T[] {
  return Array.isArray(data) ? (data as T[]) : [];
}

function normalizarVersao(raw: unknown, flowId = ""): FluxoVersao {
  const v = (raw ?? {}) as Record<string, unknown>;
  const criadoPor = pick<unknown>(v, "created_by", "createdBy");
  return {
    id: String(v.id ?? ""),
    flow_id: String(pick(v, "flow_id", "flowId") ?? flowId),
    version: Number(v.version ?? 0),
    graph: normalizarGraph(v.graph),
    note: typeof v.note === "string" ? v.note : null,
    created_by: typeof criadoPor === "string" ? criadoPor : null,
    created_at: String(pick(v, "created_at", "createdAt") ?? new Date().toISOString()),
  };
}

function pick<T>(o: Record<string, unknown>, snake: string, camel: string): T | undefined {
  return (o[snake] ?? o[camel]) as T | undefined;
}

/** Aceita o formato do banco (camelCase, eva_flows_list) e o do contrato (snake_case). */
function normalizarResumo(raw: unknown): FluxoResumo {
  const f = (raw ?? {}) as Record<string, unknown>;
  const status = f.status;
  const current = pick<unknown>(f, "current_version_id", "currentVersionId");
  const criadoPor = pick<unknown>(f, "created_by", "createdBy");
  const produto = pick<unknown>(f, "product_key", "productKey");
  return {
    id: String(f.id ?? ""),
    empresa_id: String(pick(f, "empresa_id", "empresaId") ?? ""),
    product_key: typeof produto === "string" ? produto : null,
    name: String(f.name ?? "Flow sem nome"),
    kind: f.kind === "SISTEMA" ? "SISTEMA" : "CUSTOM",
    status: status === "PUBLICADO" || status === "PAUSADO" ? status : "RASCUNHO",
    current_version_id: typeof current === "string" ? current : null,
    created_by: typeof criadoPor === "string" ? criadoPor : null,
    created_at: String(pick(f, "created_at", "createdAt") ?? new Date().toISOString()),
  };
}

/** Aceita `{flow, versions}` ou um objeto plano com `versions` dentro. */
export function normalizarDetalhe(raw: unknown): FluxoDetalhe {
  const obj = (raw ?? {}) as {
    flow?: unknown;
    versions?: unknown;
    draft?: Record<string, unknown> | null;
    published?: Record<string, unknown> | null;
  };
  const flowRaw = obj.flow ?? obj;
  const flow = normalizarResumo(flowRaw);
  const versions = asArray<Record<string, unknown>>(obj.versions).map((v) => {
    // eva_flow_get traz o grafo do rascunho e do publicado; as outras versões vêm com grafo
    // quando o banco o entrega.
    const extra = [obj.draft, obj.published].find((d) => d && d.id === v.id);
    return normalizarVersao({ ...v, graph: v.graph ?? extra?.graph }, flow.id);
  });
  for (const d of [obj.draft, obj.published]) {
    if (d && d.id && !versions.some((v) => v.id === d.id))
      versions.push(normalizarVersao(d, flow.id));
  }
  versions.sort((a, b) => b.version - a.version);
  return { flow, versions };
}

/** Modelo da galeria a partir de `eva_flow_templates`: nome, objetivo, gatilho e o texto de cada mensagem. */
export function normalizarModelo(raw: Record<string, unknown>): FluxoModelo {
  const graph = normalizarGraph(raw.graph);
  const gatilho = graph.nodes.find((n) => n.type === "gatilho");
  const dif = (raw.diferenciais ?? {}) as { regras_travadas?: unknown };
  const texto = (v: unknown) => (typeof v === "string" ? v.trim() : "");
  return {
    key: String(raw.key ?? ""),
    nome: String(raw.nome ?? raw.key ?? "Modelo"),
    categoria: String(raw.categoria ?? ""),
    objetivo: texto(raw.resultadoEsperado) || texto(raw.paraQueServe),
    quandoUsar: texto(raw.quandoUsar),
    gatilho: gatilho ? gatilho.label : "",
    mensagens: graph.nodes
      .filter((n) => n.type === "mensagem")
      .map((n) => ({
        id: n.id,
        label: n.label,
        texto: texto((n.config as { texto?: unknown }).texto),
      })),
    travas: asArray<unknown>(dif.regras_travadas).filter((t): t is string => typeof t === "string"),
  };
}

export function createRpcFluxosDataSource(rpc: RpcCaller): FluxosDataSource {
  const call = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await rpc(fn, args);
    if (error) {
      const err = new Error(error.message || `${fn} falhou`) as Error & { code?: string };
      err.code = error.code;
      throw err;
    }
    return data;
  };
  return {
    async listarFluxos(empresaId) {
      return asArray(await call("eva_flows_list", { p_empresa: empresaId })).map(normalizarResumo);
    },
    async obterFluxo(flowId) {
      return normalizarDetalhe(await call("eva_flow_get", { p_flow: flowId }));
    },
    async salvarRascunho(flowId, graph, note) {
      const r = (await call("eva_flow_save_draft", {
        p_flow: flowId,
        p_graph: graphParaMotor(graph),
        p_note: note,
      })) as Record<string, unknown> | null;
      // O banco devolve só ids e o número da versão; o grafo salvo é o que enviamos.
      return normalizarVersao(
        {
          id: r?.versionId ?? r?.id,
          flow_id: flowId,
          version: r?.version,
          graph,
          note,
          created_at: new Date().toISOString(),
        },
        flowId,
      );
    },
    async publicar(flowId, versionId) {
      await call("eva_flow_publish", { p_flow: flowId, p_version: versionId });
    },
    async pausar(flowId) {
      await call("eva_flow_pause", { p_flow: flowId });
    },
    async criarFluxo(empresaId, name, productKey) {
      return normalizarResumo(
        await call("eva_flow_create", {
          p_empresa: empresaId,
          p_name: name,
          p_product: productKey,
        }),
      );
    },
    async simular(flowId, versionId, graph, lead) {
      if (!versionId) return simularLocalmente(graph, lead);
      const data = await call("eva_flow_simulate", {
        p_flow: flowId,
        p_version: versionId,
        p_lead_ficticio: lead,
      });
      const bruto = data as { steps?: unknown; passos?: unknown } | null;
      const passos = asArray<Record<string, unknown>>(bruto?.steps ?? bruto?.passos ?? data);
      return passos.map((p, index) => {
        const status = String(p.status ?? "OK");
        const tipo = (p.type ?? "fim") as FluxoSimulacaoPasso["type"];
        const motivo = String(p.motivo ?? p.descricao ?? "");
        return {
          ordem: Number(p.ordem ?? index + 1),
          node_id: String(p.nodeId ?? p.node_id ?? ""),
          type: tipo,
          label: String(p.label ?? ""),
          descricao: status === "BLOQUEADO" ? `Bloqueado: ${motivo}` : motivo,
          efeito_externo:
            typeof p.efeito_externo === "boolean"
              ? p.efeito_externo
              : status === "OK" &&
                (tipo === "mensagem" || tipo === "financeiro" || tipo === "humano"),
          horas_acumuladas: Number(p.horasDesdeInicio ?? p.horas_acumuladas ?? 0),
        };
      });
    },
    async contagensAoVivo(flowId) {
      const data = (await call("eva_flow_live_counts", { p_flow: flowId })) as {
        atualizadoEm?: string;
        generated_at?: string;
        nodes?: unknown;
        edges?: unknown;
      } | null;
      const nodes: FluxoContagens["nodes"] = {};
      const rawNodes = data?.nodes;
      if (Array.isArray(rawNodes)) {
        for (const n of rawNodes as Record<string, unknown>[]) {
          if (typeof n.nodeId === "string") {
            nodes[n.nodeId] = { leads: Number(n.agora ?? n.valor ?? 0) || 0 };
          }
        }
      } else if (rawNodes && typeof rawNodes === "object") {
        Object.assign(nodes, rawNodes);
      }
      const edges: FluxoContagens["edges"] = {};
      const rawEdges = data?.edges;
      if (Array.isArray(rawEdges)) {
        for (const e of rawEdges as Record<string, unknown>[]) {
          const id = e.edgeId ?? e.id;
          if (typeof id !== "string") continue;
          // O banco manda a conversão em % (0 a 100); a tela usa 0 a 1.
          const conv =
            e.conversao === null || e.conversao === undefined ? null : Number(e.conversao) / 100;
          edges[id] = { conversao: conv, total: Number(e.passaram ?? 0) || 0 };
        }
      } else if (rawEdges && typeof rawEdges === "object") {
        Object.assign(edges, rawEdges);
      }
      return {
        generated_at: String(data?.atualizadoEm ?? data?.generated_at ?? new Date().toISOString()),
        nodes,
        edges,
      };
    },
    async listarExecucoes(empresaId, flowId) {
      // eva_flow_runs_list é por fluxo; sem fluxo escolhido, junta os fluxos personalizados da empresa.
      const lista = asArray<Record<string, unknown>>(
        await call("eva_flows_list", { p_empresa: empresaId }),
      );
      const nomes = new Map(lista.map((f) => [String(f.id), String(f.name ?? "")]));
      const ids = flowId
        ? [flowId]
        : lista.filter((f) => f.kind === "CUSTOM").map((f) => String(f.id));
      const saida: FluxoExecucao[] = [];
      for (const id of ids) {
        const linhas = asArray<Record<string, unknown>>(
          await call("eva_flow_runs_list", { p_flow: id, p_status: null, p_limit: 50 }),
        );
        for (const r of linhas) {
          if (typeof r.lead_ref === "string") {
            saida.push(r as unknown as FluxoExecucao);
            continue;
          }
          const bruto = String(r.status ?? "");
          const status: FluxoExecucao["status"] =
            bruto === "ERRO" || bruto === "FALHA"
              ? "ERRO"
              : bruto === "CONCLUIDO" || bruto === "CONCLUIDA"
                ? "CONCLUIDA"
                : bruto === "AGUARDANDO_HUMANO"
                  ? "AGUARDANDO_HUMANO"
                  : "EM_ANDAMENTO";
          saida.push({
            id: String(r.id ?? ""),
            flow_id: id,
            flow_name: nomes.get(id) ?? "",
            lead_ref: String(r.lead ?? "Cliente"),
            status,
            current_node_id: typeof r.nodeId === "string" ? r.nodeId : null,
            current_node_label: typeof r.nodeId === "string" ? r.nodeId : null,
            started_at: String(r.inicio ?? ""),
            updated_at: String(r.atualizado ?? r.inicio ?? ""),
          });
        }
      }
      return saida;
    },
    async problemasDoSupervisor(empresaId) {
      const data = (await call("eva_supervisor_problemas", { p_empresa: empresaId })) as
        | { problemas?: unknown }
        | unknown[]
        | null;
      const sev = (x: unknown): SupervisorProblema["severidade"] =>
        x === "alta" || x === "BLOCKING" || x === "ERROR"
          ? "alta"
          : x === "media" || x === "WARNING"
            ? "media"
            : "baixa";
      const lista = Array.isArray(data)
        ? data
        : (data as { problemas?: unknown } | null)?.problemas;
      return asArray<Record<string, unknown>>(lista).map((p) => ({
        id: String(p.id ?? ""),
        flow_id: typeof p.flow_id === "string" ? p.flow_id : null,
        node_id: typeof p.node_id === "string" ? p.node_id : null,
        lead_ref: String(p.lead_ref ?? p.titulo ?? "Cliente"),
        tipo: String(p.tipo ?? p.checagem ?? ""),
        descricao: String(p.descricao ?? p.problema ?? ""),
        sugestao: typeof p.sugestao === "string" ? p.sugestao : null,
        severidade: sev(p.severidade),
        created_at: String(p.created_at ?? p.detectado_em ?? ""),
      }));
    },
    async corrigirProblema(problemaId) {
      await call("eva_supervisor_corrigir", { p_problema: problemaId });
    },
    async resultadosDoFlow(flowId) {
      const data = (await call("eva_flow_results", { p_flow: flowId })) as Record<
        string,
        unknown
      > | null;
      if (!data) return null;
      const tempo = pick<unknown>(data, "tempo_medio_venda_horas", "tempoMedioHorasAteVenda");
      return {
        periodo_dias: Number(pick(data, "periodo_dias", "janelaDias") ?? 30),
        entradas: Number(data.entradas ?? 0),
        vendas: Number(data.vendas ?? 0),
        receita_cents: Number(pick(data, "receita_cents", "receitaCentavos") ?? 0),
        custo_ia_cents: Number(pick(data, "custo_ia_cents", "custoIaCentavos") ?? 0),
        tempo_medio_venda_horas: tempo === null || tempo === undefined ? null : Number(tempo),
      };
    },
    async listarModelos(empresaId) {
      const data = await call("eva_flow_templates", { p_empresa: empresaId });
      return asArray<Record<string, unknown>>(data).map(normalizarModelo);
    },
    async usarModelo(empresaId, key) {
      const r = (await call("eva_flow_template_use", {
        p_empresa: empresaId,
        p_template: key,
      })) as { flowId?: unknown; name?: unknown } | null;
      if (!r || typeof r.flowId !== "string") throw new Error("modelo_sem_flow");
      return { id: r.flowId, name: String(r.name ?? "Flow") };
    },
    async painelPorPasso(flowId) {
      const data = (await call("eva_flow_step_panel", { p_flow: flowId, p_days: 30 })) as {
        passos?: unknown;
      } | null;
      const saida: Record<string, FluxoPainelPasso> = {};
      for (const p of asArray<Record<string, unknown>>(data?.passos)) {
        if (typeof p.nodeId !== "string") continue;
        saida[p.nodeId] = {
          agora: Number(p.agora ?? 0) || 0,
          enviadas: Number(p.enviadas ?? 0) || 0,
          respondidas: Number(p.respondidas ?? 0) || 0,
          sair: Number(p.sair ?? 0) || 0,
          compraram: Number(p.compraram ?? 0) || 0,
        };
      }
      return saida;
    },
    async clientesNoNo(flowId, nodeId) {
      const data = (await call("eva_flow_node_leads", { p_flow: flowId, p_node: nodeId })) as
        | { itens?: unknown }
        | unknown[]
        | null;
      const lista = Array.isArray(data) ? data : (data as { itens?: unknown } | null)?.itens;
      return asArray<Record<string, unknown>>(lista).map((c) =>
        typeof c.ficha_href === "string" || "status_cliente" in c
          ? (c as unknown as FluxoClienteNoNo)
          : {
              id: String(c.leadId ?? c.id ?? ""),
              nome: String(c.nome ?? "Cliente"),
              status_cliente: typeof c.etapa === "string" ? c.etapa : null,
              desde: String(c.desde ?? ""),
              ficha_href: c.leadId ? `/crm?lead=${String(c.leadId)}` : null,
            },
      );
    },
  };
}

/** Exemplo em memória: salvar cria versão, publicar muda o status, tudo some ao recarregar. */
export function createExemploFluxosDataSource(): FluxosDataSource {
  const fluxos = FLUXOS_EXEMPLO.map((f) => ({ ...f }));
  const versoes = VERSOES_EXEMPLO.map((v) => ({ ...v }));
  const problemas = PROBLEMAS_EXEMPLO.map((p) => ({ ...p }));
  const agora = () => new Date().toISOString();
  const achar = (flowId: string) => {
    const flow = fluxos.find((f) => f.id === flowId);
    if (!flow) throw new Error("Flow não encontrado");
    return flow;
  };
  return {
    async listarFluxos() {
      return fluxos.map((f) => ({ ...f }));
    },
    async obterFluxo(flowId) {
      const flow = achar(flowId);
      const versions = versoes
        .filter((v) => v.flow_id === flowId)
        .sort((a, b) => b.version - a.version);
      return { flow: { ...flow }, versions };
    },
    async salvarRascunho(flowId, graph, note) {
      const flow = achar(flowId);
      const ultima = Math.max(
        0,
        ...versoes.filter((v) => v.flow_id === flowId).map((v) => v.version),
      );
      const versao: FluxoVersao = {
        id: `${flowId}-v${ultima + 1}`,
        flow_id: flowId,
        version: ultima + 1,
        graph: normalizarGraph(graph),
        note,
        created_by: null,
        created_at: agora(),
      };
      versoes.push(versao);
      if (flow.status !== "PUBLICADO") flow.status = "RASCUNHO";
      return versao;
    },
    async publicar(flowId, versionId) {
      const flow = achar(flowId);
      flow.current_version_id = versionId;
      flow.status = "PUBLICADO";
    },
    async pausar(flowId) {
      achar(flowId).status = "PAUSADO";
    },
    async criarFluxo(empresaId, name, productKey) {
      const flow: FluxoResumo = {
        id: `flow-${Date.now().toString(36)}`,
        empresa_id: empresaId,
        product_key: productKey,
        name,
        kind: "CUSTOM",
        status: "RASCUNHO",
        current_version_id: null,
        created_by: null,
        created_at: agora(),
      };
      fluxos.push(flow);
      return { ...flow };
    },
    async simular(_flowId, _versionId, graph, lead) {
      return simularLocalmente(graph, lead);
    },
    async contagensAoVivo(flowId, graph) {
      return contagensExemplo(flowId, graph);
    },
    async listarExecucoes(_empresaId, flowId) {
      return EXECUCOES_EXEMPLO.filter((r) => !flowId || r.flow_id === flowId);
    },
    async problemasDoSupervisor() {
      return problemas;
    },
    async corrigirProblema(problemaId) {
      const i = problemas.findIndex((p) => p.id === problemaId);
      if (i >= 0) problemas.splice(i, 1);
    },
    async resultadosDoFlow(flowId) {
      return RESULTADOS_EXEMPLO[flowId] ?? null;
    },
    async clientesNoNo(flowId, nodeId) {
      return clientesNoNoExemplo(flowId, nodeId);
    },
    async painelPorPasso() {
      return {};
    },
    async listarModelos() {
      return [];
    },
    async usarModelo() {
      throw new Error("modelo_indisponivel_no_exemplo");
    },
  };
}

/** Erros que significam "a RPC ainda não existe no banco". */
export function rpcAindaNaoExiste(error: unknown) {
  const e = error as { message?: string; code?: string } | null;
  const code = e?.code ?? "";
  const msg = (e?.message ?? "").toLowerCase();
  return (
    code === "PGRST202" ||
    code === "42883" ||
    code === "42P01" ||
    msg.includes("could not find the function") ||
    msg.includes("does not exist") ||
    msg.includes("schema cache")
  );
}

/**
 * Tenta a RPC; quando ela não existe ainda (schema da W1 não publicado), passa a usar o exemplo
 * e avisa a tela por `onRecuo` para ela mostrar o selo "Dados de exemplo".
 */
export function createFluxosDataSourceComRecuo(
  rpc: FluxosDataSource,
  exemplo: FluxosDataSource,
  onRecuo: (origem: FluxosOrigem) => void,
): FluxosDataSource {
  let usandoExemplo = false;
  const escolher = <K extends keyof FluxosDataSource>(metodo: K): FluxosDataSource[K] =>
    (async (...args: unknown[]) => {
      if (usandoExemplo) {
        return (exemplo[metodo] as (...a: unknown[]) => Promise<unknown>)(...args);
      }
      try {
        return await (rpc[metodo] as (...a: unknown[]) => Promise<unknown>)(...args);
      } catch (error) {
        if (!rpcAindaNaoExiste(error)) throw error;
        usandoExemplo = true;
        onRecuo("exemplo");
        return (exemplo[metodo] as (...a: unknown[]) => Promise<unknown>)(...args);
      }
    }) as FluxosDataSource[K];

  return {
    listarFluxos: escolher("listarFluxos"),
    obterFluxo: escolher("obterFluxo"),
    salvarRascunho: escolher("salvarRascunho"),
    publicar: escolher("publicar"),
    pausar: escolher("pausar"),
    criarFluxo: escolher("criarFluxo"),
    simular: escolher("simular"),
    contagensAoVivo: escolher("contagensAoVivo"),
    listarExecucoes: escolher("listarExecucoes"),
    problemasDoSupervisor: escolher("problemasDoSupervisor"),
    corrigirProblema: escolher("corrigirProblema"),
    resultadosDoFlow: escolher("resultadosDoFlow"),
    clientesNoNo: escolher("clientesNoNo"),
    // Atrás de flag própria: se a RPC ainda não existe, o erro sobe para a tela, sem trocar tudo por exemplo.
    painelPorPasso: (flowId) => rpc.painelPorPasso(flowId),
    listarModelos: (empresaId) => rpc.listarModelos(empresaId),
    usarModelo: (empresaId, key) => rpc.usarModelo(empresaId, key),
  };
}
