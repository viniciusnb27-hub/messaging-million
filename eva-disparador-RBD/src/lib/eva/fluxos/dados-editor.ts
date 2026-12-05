import type { EditorDados, OpcaoModelo } from "@/components/eva/fluxos/editores/tipos";
import { paraFormatoEditor } from "./mensagem";

/** Textos fixos que o sistema já envia (migrations do follow-up e da régua). Servem de "modelo pronto". */
export const MODELOS_PADRAO: OpcaoModelo[] = [
  {
    chave: "followup.lead_no_reply.1",
    nome: "Follow-up: lead sem resposta (1º toque)",
    texto: "Oi{{nome}}! Ficou alguma dúvida sobre a MobiMedical? Posso te explicar em 1 minuto. 😊",
  },
  {
    chave: "followup.lead_no_reply.2",
    nome: "Follow-up: lead sem resposta (2º toque)",
    texto:
      "Oi{{nome}}, tudo bem? Passando para saber se ainda tem interesse no atendimento médico por vídeo. É só me responder aqui.",
  },
  {
    chave: "followup.proposal_pending.1",
    nome: "Follow-up: proposta pendente",
    texto:
      "Oi{{nome}}! Sua proposta da MobiMedical continua válida. Quer que eu tire alguma dúvida antes de você aceitar?",
  },
  {
    chave: "followup.payment_abandoned.1",
    nome: "Follow-up: link de pagamento aberto",
    texto:
      "Oi{{nome}}! Seu link de pagamento ainda está aberto: {{link}}. Se tiver qualquer dificuldade com o PIX, me avise que eu ajudo.",
  },
  {
    chave: "dunning.D0",
    nome: "Cobrança: vence hoje",
    texto:
      "Oi, {{nome}}! Sua mensalidade MobiMedical de {{valor}} vence hoje. Segue a 2ª via com PIX: {{link}}.",
  },
  {
    chave: "dunning.D_PLUS_1",
    nome: "Cobrança: 1 dia de atraso",
    texto:
      "Oi, {{nome}}. Não identificamos o pagamento da mensalidade de {{valor}} (venceu em {{vencimento}}). Para regularizar: {{link}}.",
  },
].map((m) => ({ ...m, texto: paraFormatoEditor(m.texto) }));

type Linha = Record<string, unknown>;
type Cliente = {
  from: (t: string) => {
    select: (c: string) => PromiseLike<{ data: unknown }> & {
      eq: (
        c: string,
        v: unknown,
      ) => PromiseLike<{ data: unknown }> & {
        neq: (c: string, v: unknown) => PromiseLike<{ data: unknown }>;
      };
      in: (c: string, v: unknown[]) => PromiseLike<{ data: unknown }>;
      neq: (c: string, v: unknown) => PromiseLike<{ data: unknown }>;
      not: (c: string, op: string, v: unknown) => PromiseLike<{ data: unknown }>;
    };
  };
};

const lista = (r: { data: unknown } | undefined): Linha[] =>
  Array.isArray(r?.data) ? (r!.data as Linha[]) : [];
const seguro = async <T>(p: PromiseLike<T>): Promise<T | undefined> => {
  try {
    return await p;
  } catch {
    return undefined;
  }
};

/** Carrega o que os editores oferecem para escolha. Falha de uma fonte não derruba as outras. */
export async function carregarDadosEditor(c: Cliente, empresaId: string): Promise<EditorDados> {
  const [agentes, etapas, produtos, chips, campanhas, membros] = await Promise.all([
    seguro(
      c.from("agents").select("id,name,type,status,prompt_compiled").neq("status", "inactive"),
    ),
    seguro(
      c
        .from("pipeline_stages")
        .select("funnel_key,name,funnel_block,funnel_mode,position")
        .not("funnel_key", "is", null),
    ),
    seguro(c.from("eva_products").select("id,code,name")),
    seguro(c.from("devices").select("id,name")),
    seguro(
      c.from("blast_campaigns").select("id,name").eq("empresa_id", empresaId).neq("is_test", true),
    ),
    seguro(c.from("crm_empresa_members").select("user_id").eq("empresa_id", empresaId)),
  ]);
  const ids = lista(membros).map((m) => String(m.user_id));
  const perfis = ids.length
    ? lista(await seguro(c.from("profiles").select("id,name").in("id", ids)))
    : [];
  const unicas = new Map<string, Linha>();
  for (const e of lista(etapas))
    if (!unicas.has(String(e.funnel_key))) unicas.set(String(e.funnel_key), e);

  return {
    agentes: lista(agentes).map((a) => ({
      id: String(a.id),
      name: String(a.name ?? "Agente"),
      type: String(a.type ?? ""),
      status: String(a.status ?? ""),
      prompt_compiled: (a.prompt_compiled as string | null) ?? null,
    })),
    etapas: [...unicas.values()]
      .map((e) => ({
        funnel_key: String(e.funnel_key),
        name: String(e.name ?? e.funnel_key),
        funnel_block: (e.funnel_block as string | null) ?? null,
        funnel_mode: (e.funnel_mode as string | null) ?? null,
        position: Number(e.position ?? 0),
      }))
      .sort((a, b) => a.position - b.position),
    vendedores: perfis.map((p) => ({ id: String(p.id), nome: String(p.name ?? "Sem nome") })),
    filas: [],
    produtos: lista(produtos).map((p) => ({
      id: String(p.code ?? p.id),
      nome: String(p.name ?? p.code),
    })),
    chips: lista(chips).map((d) => ({ id: String(d.id), nome: String(d.name ?? "Chip") })),
    campanhas: lista(campanhas).map((k) => ({
      id: String(k.id),
      nome: String(k.name ?? "Campanha"),
    })),
    modelos: MODELOS_PADRAO,
  };
}
