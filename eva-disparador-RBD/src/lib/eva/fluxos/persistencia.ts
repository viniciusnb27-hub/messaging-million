import { paraFormatoBanco, paraFormatoEditor } from "./mensagem";
import type { Binding, FlowGraph, TipoFluxo } from "./tipos-no";
import { validarNo } from "./validacao";
import { graphParaMotor } from "./vendedor-motor";

/** O que precisamos do supabase: só `rpc`. Facilita o teste. */
export type ClienteRpc = {
  rpc: (
    fn: string,
    args?: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: { message?: string } | null }>;
};

const MENSAGENS_ERRO: Record<string, string> = {
  followup_steps_invalid:
    "As horas do follow-up precisam ficar entre 1 hora e 7 dias, com até 5 passos.",
  dunning_rules_invalid: "Os dias da régua estão fora do limite permitido.",
  billing_template_invalid: "O texto da cobrança precisa ter entre 10 e 1000 caracteres.",
  patient_principal_access_denied: "Só a Diretoria pode alterar esta configuração.",
  followup_window_8_20: "O envio só pode acontecer entre 8h e 20h.",
};

export function erroEmPortugues(msg?: string): string {
  if (!msg) return "Não foi possível salvar. Tente de novo.";
  const achado = Object.keys(MENSAGENS_ERRO).find((k) => msg.includes(k));
  return achado ? MENSAGENS_ERRO[achado] : "Não foi possível salvar. Tente de novo.";
}

async function chamar<T = unknown>(
  c: ClienteRpc,
  fn: string,
  args: Record<string, unknown>,
): Promise<T> {
  const { data, error } = await c.rpc(fn, args);
  if (error) throw new Error(erroEmPortugues(error.message));
  return data as T;
}

export class ErroValidacao extends Error {
  constructor(public erros: Record<string, string>) {
    super(Object.values(erros)[0] ?? "Confira os campos.");
  }
}

export function minutosDaEspera(config: Record<string, unknown>): number {
  const horas = Number(config.horas);
  const dias = Number(config.dias);
  if (config.horas !== undefined && config.horas !== "" && Number.isFinite(horas))
    return Math.round(horas * 60);
  return Math.round((Number.isFinite(dias) ? dias : 0) * 1440);
}

type PassosFollowup = { leadStepsMinutes: number[]; proposalStepsMinutes: number[] };

/** Valor que está valendo hoje na configuração real, para pré-preencher o editor. */
export async function lerConfigReal(
  c: ClienteRpc,
  empresaId: string,
  binding: Binding,
): Promise<Record<string, unknown>> {
  switch (binding.kind) {
    case "followup_passo": {
      const p = await chamar<PassosFollowup>(c, "eva_followup_steps_get", { p_empresa: empresaId });
      const lista = binding.lista === "lead" ? p.leadStepsMinutes : p.proposalStepsMinutes;
      const min = lista?.[binding.indice];
      if (min === undefined) return {};
      return min % 60 === 0
        ? { horas: min / 60, dias: undefined }
        : { horas: Math.round((min / 60) * 100) / 100 };
    }
    case "regua_dias": {
      const r = await chamar<{ suspendAfterDays: number; warnDaysBefore: number }>(
        c,
        "eva_billing_dunning_rules_get",
        {
          p_empresa: empresaId,
        },
      );
      return {
        dias: binding.campo === "suspend_after_days" ? r.suspendAfterDays : r.warnDaysBefore,
        horas: undefined,
      };
    }
    case "followup_texto": {
      const t = await chamar<{ body: string | null }>(c, "eva_followup_template_get", {
        p_empresa: empresaId,
        p_kind: binding.touch_kind,
        p_step: binding.step,
      });
      return t?.body ? { texto: paraFormatoEditor(t.body) } : {};
    }
    case "regua_texto": {
      const t = await chamar<{ body: string | null }>(c, "eva_billing_template_get", {
        p_empresa: empresaId,
        p_key: binding.template_key,
      });
      return t?.body ? { texto: paraFormatoEditor(t.body) } : {};
    }
  }
}

/** Grava na configuração real que o sistema já usa (follow-up, régua, textos). */
export async function gravarConfigReal(
  c: ClienteRpc,
  empresaId: string,
  binding: Binding,
  config: Record<string, unknown>,
): Promise<string> {
  switch (binding.kind) {
    case "followup_passo": {
      const atual = await chamar<PassosFollowup>(c, "eva_followup_steps_get", {
        p_empresa: empresaId,
      });
      const lista = [
        ...(binding.lista === "lead" ? atual.leadStepsMinutes : atual.proposalStepsMinutes),
      ];
      if (binding.indice < 0 || binding.indice >= lista.length)
        throw new Error("Esse passo do follow-up não existe mais.");
      lista[binding.indice] = minutosDaEspera(config);
      await chamar(c, "eva_followup_steps_set", {
        p_empresa: empresaId,
        p_lead_minutes: binding.lista === "lead" ? lista : null,
        p_proposal_minutes: binding.lista === "proposta" ? lista : null,
      });
      return `Follow-up (${binding.lista === "lead" ? "lead" : "proposta"}), passo ${binding.indice + 1}: ${lista[binding.indice]} min`;
    }
    case "regua_dias": {
      const dias = Math.round(Number(config.dias ?? 0));
      await chamar(c, "eva_billing_dunning_rules_set", {
        p_empresa: empresaId,
        p_suspend_after_days: binding.campo === "suspend_after_days" ? dias : null,
        p_warn_days_before: binding.campo === "warn_days_before" ? dias : null,
      });
      return `Régua de cobrança: ${dias} dia(s)`;
    }
    case "followup_texto":
      await chamar(c, "eva_followup_template_upsert", {
        p_empresa: empresaId,
        p_kind: binding.touch_kind,
        p_step: binding.step,
        p_body: paraFormatoBanco(String(config.texto ?? "").trim()),
        p_active: true,
      });
      return `Texto do follow-up (${binding.touch_kind}, passo ${binding.step})`;
    case "regua_texto":
      await chamar(c, "eva_billing_template_upsert", {
        p_empresa: empresaId,
        p_key: binding.template_key,
        p_body: paraFormatoBanco(String(config.texto ?? "").trim()),
      });
      return `Texto da cobrança (${binding.template_key})`;
  }
}

export function aplicarConfigNoGrafo(
  graph: FlowGraph,
  nodeId: string,
  config: Record<string, unknown>,
): FlowGraph {
  if (!graph.nodes.some((n) => n.id === nodeId))
    throw new Error("O nó não existe mais neste fluxo.");
  return { ...graph, nodes: graph.nodes.map((n) => (n.id === nodeId ? { ...n, config } : n)) };
}

export type SalvarNoArgs = {
  cliente: ClienteRpc;
  empresaId: string;
  flowId: string;
  kind: TipoFluxo;
  graph: FlowGraph;
  nodeId: string;
  config: Record<string, unknown>;
};
export type SalvarNoResultado = {
  graph: FlowGraph;
  gravouConfigReal: boolean;
  resumoConfigReal?: string;
};

/**
 * SISTEMA: grava na configuração real e registra a versão no fluxo.
 * CUSTOM: só grava o rascunho do grafo (eva_flow_save_draft). Nada aqui envia mensagem.
 */
export async function salvarNo(a: SalvarNoArgs): Promise<SalvarNoResultado> {
  const no = a.graph.nodes.find((n) => n.id === a.nodeId);
  if (!no) throw new Error("O nó não existe mais neste fluxo.");
  const erros = validarNo(no.type, a.config);
  if (Object.keys(erros).length) throw new ErroValidacao(erros);

  const binding = a.kind === "SISTEMA" ? (a.config.binding as Binding | undefined) : undefined;
  let resumo: string | undefined;
  if (binding) resumo = await gravarConfigReal(a.cliente, a.empresaId, binding, a.config);

  const graph = aplicarConfigNoGrafo(a.graph, a.nodeId, a.config);
  const nota = resumo ? `Ajuste no nó "${no.label}" — ${resumo}` : `Edição do nó "${no.label}"`;
  await chamar(a.cliente, "eva_flow_save_draft", {
    p_flow: a.flowId,
    p_graph: graphParaMotor(graph),
    p_note: nota,
  });
  return { graph, gravouConfigReal: Boolean(binding), resumoConfigReal: resumo };
}
