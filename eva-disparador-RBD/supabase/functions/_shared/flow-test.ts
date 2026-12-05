// "Testar no meu WhatsApp" (flag eva.flow_teste_numero): roda o Flow em modo teste.
// Código puro (sem Deno nem rede) para provar no vitest as garantias do envio:
//   1. só sai para número da lista de destinos de teste da empresa (conferida no banco, antes de tudo);
//   2. nenhuma leitura ou escrita em lead, etapa, cobrança ou métrica: o lead é fictício e a única
//      dependência de dados é a lista de destinos e o aparelho da empresa;
//   3. esperas encurtadas: 1 dia vira 1 minuto, com teto de 10 minutos no total.

export type TestNode = {
  id: string;
  type: string;
  label?: string;
  config?: Record<string, unknown>;
};
export type TestGraph = {
  nodes: TestNode[];
  edges: { source: string; target: string; condition?: string }[];
};

export type TestStep = {
  nodeId: string;
  label: string;
  /** Segundos desde o início do teste até esta mensagem (já encurtado). */
  delaySeconds: number;
  /** Quanto a espera valeria de verdade, em minutos (só informativo). */
  realWaitMinutes: number;
  text: string;
};
export type TestPlan = { steps: TestStep[]; totalSeconds: number; shortened: boolean };

export const TEST_TOTAL_CAP_SECONDS = 600;
const MAX_STEPS = 30;
const MIN_WAIT_SECONDS = 2;
export const TEST_PREFIX = "[TESTE da EVA] ";

/** Lead fictício: nada aqui vem de um lead real. */
export const FICTIONAL_LEAD: Record<string, string> = {
  nome: "Cliente Teste",
  primeiro_nome: "Cliente",
  plano: "Plano de teste",
  valor: "R$ 0,00",
  link: "https://exemplo.test/pagamento-de-teste",
  vencimento: "01/01",
};

export function renderTestText(texto: string): string {
  const rendered = texto.replace(/\{\{\s*([a-z_0-9]+)\s*\}\}/gi, (_m, key: string) => {
    return FICTIONAL_LEAD[key.toLowerCase()] ?? "";
  });
  return `${TEST_PREFIX}${rendered}`.slice(0, 1200);
}

function waitMinutes(config: Record<string, unknown>): number {
  const horas = Number(config.horas);
  const dias = Number(config.dias);
  const minutos = Number(config.minutos);
  if (config.horas !== undefined && config.horas !== "" && Number.isFinite(horas))
    return horas * 60;
  if (config.dias !== undefined && config.dias !== "" && Number.isFinite(dias)) return dias * 1440;
  if (config.minutos !== undefined && Number.isFinite(minutos)) return minutos;
  return 0;
}

function nextNode(graph: TestGraph, node: TestNode): string | null {
  const saidas = graph.edges.filter((e) => e.source === node.id);
  if (!saidas.length) return null;
  if (node.type === "condicao" || node.type === "intencao") {
    // Lead fictício: ainda não pagou nem respondeu, então segue pelo "nao".
    return (saidas.find((e) => e.condition === "nao") ?? saidas[0]).target;
  }
  return saidas[0].target;
}

/**
 * Caminho do lead fictício pelo Flow: só as mensagens de WhatsApp viram passos do teste.
 * Os outros tipos de caixa (agente, vendedor, etapa do CRM, financeiro...) são só atravessados.
 */
export function planFlowTest(graph: TestGraph): TestPlan {
  const porId = new Map(graph.nodes.map((n) => [n.id, n]));
  const inicio = graph.nodes.find((n) => n.type === "gatilho");
  const bruto: { node: TestNode; realMin: number }[] = [];
  let atual: TestNode | undefined = inicio;
  let esperaAcumuladaMin = 0;
  const vistos = new Set<string>();
  while (atual && !vistos.has(atual.id) && bruto.length < MAX_STEPS) {
    vistos.add(atual.id);
    const config = atual.config ?? {};
    if (atual.type === "fim") break;
    if (atual.type === "espera") esperaAcumuladaMin += waitMinutes(config);
    if (
      atual.type === "mensagem" &&
      (config.canal === undefined || config.canal === "whatsapp") &&
      typeof config.texto === "string" &&
      config.texto.trim()
    ) {
      bruto.push({ node: atual, realMin: esperaAcumuladaMin });
    }
    const proximo = nextNode(graph, atual);
    atual = proximo ? porId.get(proximo) : undefined;
  }
  // 1 dia (1440 min) vira 1 minuto (60 s): cada minuto real vale 1/24 de segundo.
  let segundos = bruto.map(({ realMin }) => realMin / 24);
  const ultimo = segundos.length ? segundos[segundos.length - 1] : 0;
  let shortened = false;
  if (ultimo > TEST_TOTAL_CAP_SECONDS) {
    const fator = TEST_TOTAL_CAP_SECONDS / ultimo;
    segundos = segundos.map((s) => s * fator);
    shortened = true;
  }
  let anterior = -MIN_WAIT_SECONDS;
  const steps: TestStep[] = bruto.map(({ node, realMin }, i) => {
    // Mensagens seguidas não saem coladas: pelo menos 2 s entre elas.
    const teto = TEST_TOTAL_CAP_SECONDS - (bruto.length - 1 - i) * MIN_WAIT_SECONDS;
    const delay = Math.min(Math.max(Math.round(segundos[i]), anterior + MIN_WAIT_SECONDS, 0), teto);
    anterior = delay;
    return {
      nodeId: node.id,
      label: node.label ?? node.id,
      delaySeconds: delay,
      realWaitMinutes: Math.round(realMin),
      text: renderTestText(String(node.config?.texto ?? "")),
    };
  });
  const totalSeconds = steps.length ? steps[steps.length - 1].delaySeconds : 0;
  return { steps, totalSeconds, shortened };
}

export type FlowTestDeps<Device> = {
  /** Número está na lista de destinos de teste da empresa, dentro da validade? (RPC só do service_role) */
  destinationInTestList: (empresaId: string, destination: string) => Promise<boolean>;
  /** Aparelho conectado da empresa. */
  loadDevice: (empresaId: string) => Promise<Device | null>;
  /** Envia UM texto ao número (faixa transacional em modo de teste). */
  deliver: (device: Device, destination: string, text: string, key: string) => Promise<void>;
};

export type FlowTestInput = {
  action: "plan" | "send";
  empresaId: string;
  flowId: string;
  destination: string;
  nodeId?: string;
  testId: string;
  graph: TestGraph;
};

export class FlowTestError extends Error {
  constructor(
    public status: number,
    public code: string,
    message: string,
  ) {
    super(message);
  }
}

/**
 * Plano ou envio de UM passo. A conferência do destino vem antes de qualquer outra coisa e a
 * mensagem é sempre recalculada a partir do desenho, nunca recebida pronta.
 */
export async function runFlowTestAction<Device>(deps: FlowTestDeps<Device>, input: FlowTestInput) {
  const permitido = await deps.destinationInTestList(input.empresaId, input.destination);
  if (!permitido) {
    throw new FlowTestError(
      403,
      "destination_not_in_test_list",
      "Este número não está na lista de destinos de teste da empresa.",
    );
  }
  // F52-S: node_id que não existe no grafo SALVO é recusado (a tela tinha caixa nova não salva).
  if (input.nodeId !== undefined && !input.graph.nodes.some((n) => n.id === input.nodeId)) {
    throw new FlowTestError(
      409,
      "test_node_not_saved",
      "Esse passo não está no Flow salvo. Salve o rascunho antes de testar.",
    );
  }
  const plan = planFlowTest(input.graph);
  if (input.action === "plan") return { plan, sent: false };
  const passo = plan.steps.find((s) => s.nodeId === input.nodeId);
  if (!passo) {
    throw new FlowTestError(404, "test_step_not_found", "Esse passo não tem mensagem para testar.");
  }
  const device = await deps.loadDevice(input.empresaId);
  if (!device) {
    throw new FlowTestError(
      409,
      "device_unavailable",
      "Não há WhatsApp conectado para enviar o teste.",
    );
  }
  await deps.deliver(
    device,
    input.destination,
    passo.text,
    `flowtest:${input.testId}:${passo.nodeId}`,
  );
  return { plan, sent: true, nodeId: passo.nodeId };
}
