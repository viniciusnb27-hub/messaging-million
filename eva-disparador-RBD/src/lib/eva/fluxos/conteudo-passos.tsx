import { createContext, useContext, useMemo, type ReactNode } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { rawRpc } from "@/integrations/supabase/rpc";
import { MODELOS_PADRAO } from "./dados-editor";
import { paraFormatoEditor } from "./mensagem";
import { lerConfigReal, type ClienteRpc } from "./persistencia";
import type { Binding } from "./tipos-no";
import type { FluxoGraph } from "./types";

/**
 * Conteúdo real de cada passo, só para leitura no Flow: o texto que a mensagem manda e o agente
 * que o passo chama. Nada daqui grava; a fonte é a configuração que o sistema já usa.
 */
export type AgenteDoPasso = {
  id: string;
  nome: string;
  /** Modelo de IA do agente (hoje só gpt-6-luna). */
  modelo: string | null;
  ativo: boolean;
};

/** Nó em modo "eva": o papel e, se o banco já responde, quem a Eva escolheria hoje (sem filtro de porte/CNAE). */
export type EvaEscolheDoPasso = {
  papel: string;
  previa?: { agenteNome: string | null; publicoNome: string | null; source: string };
};

export type ConteudoDoPasso = {
  eva?: EvaEscolheDoPasso;
  /** Texto da mensagem com as variáveis visíveis, ex.: {nome}. */
  texto?: string;
  agente?: AgenteDoPasso;
};

export type ConteudoPorNo = Record<string, ConteudoDoPasso>;

type ClienteAgentes = {
  from: (t: string) => {
    select: (c: string) => {
      in: (c: string, v: unknown[]) => PromiseLike<{ data: unknown }>;
    };
  };
};

/** Link para abrir o agente na tela de agentes. */
export function linkDoAgente(agentId: string): string {
  return `/agents?agente=${encodeURIComponent(agentId)}`;
}

/** Primeiras linhas do texto, sem cortar variável no meio. Texto vazio devolve "". */
export function previaDoTexto(texto: string | undefined, max = 140): string {
  const limpo = (texto ?? "").trim();
  if (limpo.length <= max) return limpo;
  const corte = limpo.slice(0, max);
  const abre = corte.lastIndexOf("{");
  const fecha = corte.lastIndexOf("}");
  return `${(abre > fecha ? corte.slice(0, abre) : corte).trimEnd()}…`;
}

type NoLido = { id: string; type: string; config: Record<string, unknown> };

function textoDireto(config: Record<string, unknown>): string | undefined {
  const texto = typeof config.texto === "string" ? config.texto.trim() : "";
  if (texto) return paraFormatoEditor(texto);
  const chave = typeof config.template_key === "string" ? config.template_key : "";
  if (!chave) return undefined;
  return MODELOS_PADRAO.find((m) => m.chave === chave)?.texto;
}

export async function carregarConteudoDosPassos(
  rpc: ClienteRpc,
  cliente: ClienteAgentes,
  empresaId: string,
  nos: NoLido[],
): Promise<ConteudoPorNo> {
  const saida: ConteudoPorNo = {};

  const mensagens = nos.filter((n) => n.type === "mensagem");
  await Promise.all(
    mensagens.map(async (n) => {
      let texto = textoDireto(n.config);
      const binding = n.config.binding as Binding | undefined;
      if (!texto && binding) {
        try {
          const real = await lerConfigReal(rpc, empresaId, binding);
          if (typeof real.texto === "string" && real.texto.trim()) texto = real.texto;
        } catch {
          // Sem a leitura, o passo segue mostrando o resumo de sempre.
        }
      }
      if (texto) saida[n.id] = { texto };
    }),
  );

  await Promise.all(
    nos
      .filter((n) => n.type === "agente" && n.config.modo === "eva")
      .map(async (n) => {
        const papel = typeof n.config.papel === "string" ? n.config.papel : "venda";
        const eva: EvaEscolheDoPasso = { papel };
        try {
          const r = await rpc.rpc("eva_agent_resolve_preview", {
            p_empresa: empresaId,
            p_papel: papel,
            p_porte: null,
            p_cnae: null,
          });
          const d = r.data as Record<string, unknown> | null;
          if (!r.error && d && typeof d === "object") {
            const agenteId = typeof d.agent_id === "string" ? d.agent_id : null;
            let agenteNome: string | null = typeof d.agent_name === "string" ? d.agent_name : null;
            if (agenteId && !agenteNome) {
              const q = await cliente.from("agents").select("id,name").in("id", [agenteId]);
              const l = Array.isArray(q.data) ? (q.data as Array<Record<string, unknown>>) : [];
              agenteNome = l[0]?.name ? String(l[0].name) : null;
            }
            eva.previa = {
              agenteNome,
              publicoNome: typeof d.publico_nome === "string" ? d.publico_nome : null,
              source: String(d.source ?? "nenhum"),
            };
          }
        } catch {
          // Sem a prévia, o passo mostra só "EVA escolhe: papel".
        }
        saida[n.id] = { eva };
      }),
  );

  const ids = [
    ...new Set(
      nos
        .filter((n) => n.type === "agente" && n.config.modo !== "eva")
        .map((n) => (typeof n.config.agent_id === "string" ? n.config.agent_id : ""))
        .filter(Boolean),
    ),
  ];
  if (ids.length) {
    let linhas: Array<Record<string, unknown>> = [];
    try {
      const r = await cliente.from("agents").select("id,name,status,llm_model").in("id", ids);
      linhas = Array.isArray(r.data) ? (r.data as Array<Record<string, unknown>>) : [];
    } catch {
      linhas = [];
    }
    const porId = new Map(linhas.map((a) => [String(a.id), a]));
    for (const n of nos.filter((x) => x.type === "agente" && x.config.modo !== "eva")) {
      const id = typeof n.config.agent_id === "string" ? n.config.agent_id : "";
      const a = porId.get(id);
      if (!id) continue;
      const nomeSalvo = typeof n.config.agent_name === "string" ? n.config.agent_name : "";
      saida[n.id] = {
        agente: {
          id,
          nome: String(a?.name ?? (nomeSalvo || "Agente")),
          modelo: (a?.llm_model as string | null | undefined) ?? null,
          ativo: a ? a.status === "active" : false,
        },
      };
    }
  }
  return saida;
}

const ConteudoContext = createContext<ConteudoPorNo>({});

export function ConteudoPassosProvider({
  empresaId,
  graph,
  children,
}: {
  empresaId: string | null;
  graph: FluxoGraph;
  children: ReactNode;
}) {
  const nos = useMemo<NoLido[]>(
    () =>
      graph.nodes
        .filter((n) => n.type === "mensagem" || n.type === "agente")
        .map((n) => ({ id: n.id, type: n.type, config: n.config as Record<string, unknown> })),
    [graph],
  );
  const assinatura = useMemo(() => JSON.stringify(nos), [nos]);
  const consulta = useQuery({
    queryKey: ["eva-fluxos", "conteudo-passos", empresaId, assinatura],
    enabled: Boolean(empresaId) && nos.length > 0,
    queryFn: () =>
      carregarConteudoDosPassos(
        { rpc: rawRpc } as ClienteRpc,
        supabase as unknown as ClienteAgentes,
        empresaId!,
        nos,
      ),
    staleTime: 60_000,
    retry: false,
  });
  // Sem a consulta, o texto escrito no próprio passo continua aparecendo.
  const local = useMemo<ConteudoPorNo>(() => {
    const m: ConteudoPorNo = {};
    for (const n of nos) {
      if (n.type === "mensagem") {
        const texto = textoDireto(n.config);
        if (texto) m[n.id] = { texto };
      }
    }
    return m;
  }, [nos]);
  const valor = useMemo(() => ({ ...local, ...(consulta.data ?? {}) }), [local, consulta.data]);
  return <ConteudoContext.Provider value={valor}>{children}</ConteudoContext.Provider>;
}

export function useConteudoDoPasso(nodeId: string): ConteudoDoPasso | undefined {
  return useContext(ConteudoContext)[nodeId];
}
