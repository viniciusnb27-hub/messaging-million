import { FLUXO_NODE_CATALOG, resumoDoNo } from "./node-catalog";
import type {
  FluxoGraph,
  FluxoGraphNode,
  FluxoLeadFicticio,
  FluxoNodeConfigMap,
  FluxoSimulacaoPasso,
} from "./types";

/**
 * Simulação sem efeito, feita na própria tela: percorre o grafo a partir do gatilho com um lead
 * fictício e lista os passos. É o mesmo contrato de `eva_flow_simulate`; a W1 pode trocar pela
 * RPC sem mudar a tela.
 */
export function simularLocalmente(
  graph: FluxoGraph,
  lead: FluxoLeadFicticio,
  limite = 60,
): FluxoSimulacaoPasso[] {
  const porId = new Map(graph.nodes.map((n) => [n.id, n]));
  const inicio = graph.nodes.find((n) => n.type === "gatilho");
  const passos: FluxoSimulacaoPasso[] = [];
  if (!inicio) return passos;

  let atual: FluxoGraphNode | undefined = inicio;
  let horas = 0;
  const visitas = new Map<string, number>();
  while (atual && passos.length < limite) {
    const vezes = (visitas.get(atual.id) ?? 0) + 1;
    visitas.set(atual.id, vezes);
    if (vezes > 3) {
      passos.push(
        passo(
          passos.length + 1,
          atual,
          "Parou aqui: o fluxo voltou ao mesmo ponto 3 vezes.",
          horas,
        ),
      );
      break;
    }
    const saidas = graph.edges.filter((e) => e.source === atual!.id);
    let proximoId: string | undefined;
    let descricao: string;

    if (atual.type === "condicao") {
      const resultado = avaliarCondicao(atual.config as FluxoNodeConfigMap["condicao"], lead);
      descricao = `${resumoDoNo(atual)}? ${resultado ? "Sim" : "Não"}`;
      proximoId = saidas.find((e) => e.condition === (resultado ? "sim" : "nao"))?.target;
    } else {
      descricao = descricaoDoPasso(atual, lead);
      proximoId = saidas[0]?.target;
    }
    if (atual.type === "espera") {
      const cfg = atual.config as FluxoNodeConfigMap["espera"];
      horas += (cfg.dias ?? 0) * 24 + (cfg.horas ?? 0);
    }
    passos.push(passo(passos.length + 1, atual, descricao, horas));
    if (atual.type === "fim") break;
    atual = proximoId ? porId.get(proximoId) : undefined;
  }
  return passos;
}

function passo(
  ordem: number,
  node: FluxoGraphNode,
  descricao: string,
  horas: number,
): FluxoSimulacaoPasso {
  return {
    ordem,
    horas_acumuladas: horas,
    node_id: node.id,
    type: node.type,
    label: node.label,
    descricao,
    efeito_externo: FLUXO_NODE_CATALOG[node.type].efeitoExterno,
  };
}

function descricaoDoPasso(node: FluxoGraphNode, lead: FluxoLeadFicticio) {
  switch (node.type) {
    case "gatilho":
      return `${lead.nome} entra pelo gatilho "${resumoDoNo(node)}".`;
    case "agente":
      return `O agente conversa com ${lead.nome}: ${resumoDoNo(node)}.`;
    case "mensagem":
      return `Envia ${resumoDoNo(node)} para ${lead.nome}.`;
    case "espera":
      return `Aguarda ${resumoDoNo(node)}.`;
    case "etapa_crm":
      return `${resumoDoNo(node)} no funil.`;
    case "financeiro":
      return `${resumoDoNo(node)} para ${lead.nome}.`;
    case "humano":
      return `Passa para uma pessoa (${resumoDoNo(node)}) com o resumo da conversa.`;
    case "vendedor":
      return `Vendedor recebe o resumo e pré-monta a proposta (${resumoDoNo(node)}); ${lead.nome} paga no portal.`;
    case "fim":
      return `Fim: ${resumoDoNo(node)}.`;
    default:
      return resumoDoNo(node);
  }
}

export function avaliarCondicao(
  config: FluxoNodeConfigMap["condicao"],
  lead: FluxoLeadFicticio,
): boolean {
  const atual = (lead as Record<string, unknown>)[config.campo];
  const esperado = config.valor;
  const normal = (v: unknown) => (typeof v === "string" ? v.trim().toLowerCase() : v);
  switch (config.operador) {
    case "igual":
      return normal(atual) === normal(coerce(esperado, atual));
    case "diferente":
      return normal(atual) !== normal(coerce(esperado, atual));
    case "maior":
      return Number(atual) > Number(esperado);
    case "menor":
      return Number(atual) < Number(esperado);
    case "maior_igual":
      return Number(atual) >= Number(esperado);
    case "menor_igual":
      return Number(atual) <= Number(esperado);
    case "contem":
      return String(atual ?? "")
        .toLowerCase()
        .includes(String(esperado ?? "").toLowerCase());
    default:
      return false;
  }
}

/** "true"/"sim" viram booleano quando o campo do lead é booleano; números idem. */
function coerce(valor: unknown, referencia: unknown) {
  if (typeof referencia === "boolean" && typeof valor === "string") {
    return ["true", "sim", "1"].includes(valor.trim().toLowerCase());
  }
  if (typeof referencia === "number" && typeof valor === "string") return Number(valor);
  return valor;
}

export const LEAD_FICTICIO_PADRAO: FluxoLeadFicticio = {
  nome: "Maria (lead de teste)",
  status_cliente: "OPORTUNIDADE",
  etapa: "novo",
  produto: "mobimedical",
  vidas: 1,
  respondeu: true,
  pagou: false,
};

/** "agora", "após 1h", "após 3 dias e 2h". */
export function tempoPrevisto(horas: number) {
  if (horas <= 0) return "agora";
  const dias = Math.floor(horas / 24);
  const resto = Math.round(horas % 24);
  const partes = [];
  if (dias) partes.push(`${dias} ${dias === 1 ? "dia" : "dias"}`);
  if (resto) partes.push(`${resto}h`);
  return `após ${partes.join(" e ")}`;
}
