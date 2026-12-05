// "Testar no meu WhatsApp" (flag eva.flow_teste_numero). Roda o Flow em modo teste para UM número
// da lista de destinos de teste da empresa, com lead fictício e esperas encurtadas.
// A tela chama a edge eva-flow-test: "plan" uma vez e "send" a cada mensagem, no ritmo do plano.
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import type { FluxoGraph } from "./types";

export const FLOW_TESTE_NUMERO_FLAG = "eva.flow_teste_numero";

export type PassoDoTeste = {
  nodeId: string;
  label: string;
  delaySeconds: number;
  realWaitMinutes: number;
  text: string;
};
export type PlanoDoTeste = { steps: PassoDoTeste[]; totalSeconds: number; shortened: boolean };

export type AlvosDeTeste = { destinos: number; rotulos: string[] };

const ERROS: Record<string, string> = {
  eva_c_level_required: "Só a Diretoria pode testar o Flow.",
  destination_not_in_test_list: "Este número não está na lista de destinos de teste da empresa.",
  test_step_not_found: "Esse passo não tem mensagem para testar.",
  device_unavailable: "Não há WhatsApp conectado para enviar o teste.",
  flow_not_saved: "Salve o rascunho do Flow antes de testar.",
  test_node_not_saved: "Esse passo não está no Flow salvo. Salve o rascunho antes de testar.",
};

/**
 * "Testar no meu WhatsApp" testa o Flow SALVO: com mudança não salva, salva o rascunho antes.
 * Devolve false (e não abre o teste) se o salvamento falhar; `salvar` já avisa o erro.
 */
export async function salvarAntesDeTestar(a: {
  alterado: boolean;
  salvar: () => Promise<unknown>;
}): Promise<boolean> {
  if (!a.alterado) return true;
  const salvo = await a.salvar();
  return Boolean(salvo);
}

async function mensagemDoErro(error: unknown): Promise<string> {
  const context = (error as { context?: Response } | null)?.context;
  const payload =
    context && typeof context.json === "function" ? await context.json().catch(() => null) : null;
  const erro = (payload as { error?: { code?: string; message?: string } } | null)?.error;
  return (
    ERROS[erro?.code ?? ""] ??
    (erro?.code === "send_refused" ? erro.message : undefined) ??
    "Não foi possível rodar o teste agora. Tente de novo."
  );
}

/** Quantos destinos de teste valem agora; sem nenhum, o botão fica desligado. */
export async function carregarAlvosDeTeste(empresaId: string): Promise<AlvosDeTeste> {
  const { data, error } = await evaRpc("eva_flow_test_targets", { p_empresa: empresaId });
  if (error) throw new Error("Não deu para conferir os destinos de teste.");
  const d = (data ?? {}) as { destinos?: unknown; rotulos?: unknown };
  return {
    destinos: Number(d.destinos ?? 0) || 0,
    rotulos: Array.isArray(d.rotulos)
      ? d.rotulos.filter((r): r is string => typeof r === "string")
      : [],
  };
}

export type ChamadaDoTeste = (input: {
  action: "plan" | "send";
  empresaId: string;
  flowId: string;
  destination: string;
  nodeId?: string;
  testId: string;
  graph: FluxoGraph;
}) => Promise<{ plan: PlanoDoTeste; sent: boolean }>;

export const chamarTesteNaEdge: ChamadaDoTeste = async (input) => {
  const { data, error } = await supabase.functions.invoke("eva-flow-test", {
    body: {
      action: input.action,
      empresa_id: input.empresaId,
      flow_id: input.flowId,
      destination: input.destination,
      node_id: input.nodeId,
      test_id: input.testId,
      graph: { nodes: input.graph.nodes, edges: input.graph.edges },
    },
  });
  if (error) throw new Error(await mensagemDoErro(error));
  return data as { plan: PlanoDoTeste; sent: boolean };
};

export type AndamentoDoTeste = {
  plano: PlanoDoTeste;
  enviados: string[];
  proximo: string | null;
};

/**
 * Executa o teste passo a passo. `esperar` é injetável (nos testes não espera de verdade) e
 * `cancelado` permite parar entre uma mensagem e outra.
 */
export async function executarTeste(a: {
  chamar: ChamadaDoTeste;
  base: {
    empresaId: string;
    flowId: string;
    destination: string;
    testId: string;
    graph: FluxoGraph;
  };
  esperar: (segundos: number) => Promise<void>;
  cancelado: () => boolean;
  aoAndar: (andamento: AndamentoDoTeste) => void;
}): Promise<AndamentoDoTeste> {
  const { plan } = await a.chamar({ ...a.base, action: "plan" });
  const enviados: string[] = [];
  const andamento = (proximo: string | null): AndamentoDoTeste => ({
    plano: plan,
    enviados: [...enviados],
    proximo,
  });
  a.aoAndar(andamento(plan.steps[0]?.nodeId ?? null));
  let decorrido = 0;
  for (let i = 0; i < plan.steps.length; i += 1) {
    const passo = plan.steps[i];
    const falta = passo.delaySeconds - decorrido;
    if (falta > 0) await a.esperar(falta);
    decorrido = Math.max(decorrido, passo.delaySeconds);
    if (a.cancelado()) break;
    await a.chamar({ ...a.base, action: "send", nodeId: passo.nodeId });
    enviados.push(passo.nodeId);
    a.aoAndar(andamento(plan.steps[i + 1]?.nodeId ?? null));
  }
  return andamento(null);
}

/** Só dígitos, 10 a 15: o mesmo critério da faixa transacional. */
export function numeroValido(texto: string) {
  const digitos = texto.replace(/\D/g, "");
  return digitos.length >= 10 && digitos.length <= 15;
}
