import { evaRpc } from "@/integrations/supabase/rpc";
import {
  importMeiAudience,
  syncOfferedOnSend,
  type MeiAudienceInput,
} from "@/lib/eva/campaigns/campaign-audience-client";

/**
 * Campanhas por estado → cidade → segmento → lotes de até 5.000 contatos (1.000 com a flag de públicos).
 * Leitura e play/pausa passam só pelas RPCs do banco (eva_campanhas_lotes_*): o navegador nunca
 * manda mensagem e as travas do disparo (chips, janela, opt-out) valem de novo no banco.
 */
export const LOTE_UFS = ["PR", "SC", "RS"] as const;
export type LoteUf = (typeof LOTE_UFS)[number];
export const LOTE_SEGMENTOS = ["mei", "restaurante", "b2b"] as const;
export type LoteSegmento = (typeof LOTE_SEGMENTOS)[number];
export type LoteAction = "start" | "pause" | "unblock";
export type LoteSerieStatus = "idle" | "running" | "paused" | "completed";

export type LoteRow = {
  id: string;
  uf: string;
  cidade: string;
  segmento: LoteSegmento;
  numero: number;
  name: string;
  status: string;
  total: number;
  pending: number;
  sent: number;
  replied: number;
  failed: number;
  optouts: number;
  /** Lote gerado ao fim do anterior que ainda espera os contatos do Cofre. */
  fillPending?: boolean;
  /** Enviados que ainda não foram marcados como ofertados no Cofre. */
  unmarked?: number;
  /** Público (eva_publicos) que escolheu o agente do lote; vazio quando o agente foi herdado do lote anterior. */
  publicoNome?: string | null;
  /** Agente que dispara o lote. */
  agentName?: string | null;
};
export type LoteCidadeRow = { uf: string; cidade: string; ddd: string | null; chipOk: boolean };
export type LoteSerieRow = {
  uf: string;
  cidade: string;
  segmento: LoteSegmento;
  status: LoteSerieStatus;
  blocked: boolean;
  lastBlock: string | null;
};
export type LotesOverview = {
  sequenceEnabled: boolean;
  canControl: boolean;
  /** Flag eva.agentes_publicos: o agente do lote vem do público e o teto cai para 1.000. */
  publicosEnabled?: boolean;
  /** Teto de contatos por lote informado pelo banco (1.000 com públicos, 5.000 sem). */
  loteTamanho?: number;
  series: LoteSerieRow[];
  cidades?: LoteCidadeRow[];
  lotes: LoteRow[];
};

export type SegmentoResumo = {
  segmento: LoteSegmento;
  status: LoteSerieStatus;
  blocked: boolean;
  lastBlock: string | null;
  lotes: LoteRow[];
  /** Número do lote atual (o que roda, está pausado ou será o próximo) e total de lotes. */
  atual: number;
  totalLotes: number;
  sent: number;
  replied: number;
  optouts: number;
  contatos: number;
};
export type CidadeResumo = {
  uf: string;
  cidade: string;
  /** DDD local da cidade (o lote só envia por chip desse DDD). */
  ddd: string | null;
  /** Aviso da cidade, por exemplo "Falta chip DDD 41"; só com a sequência ligada. */
  aviso: string | null;
  segmentos: SegmentoResumo[];
};

export const SEGMENTO_LABEL: Record<LoteSegmento, string> = {
  mei: "MEI",
  restaurante: "Restaurante",
  b2b: "B2B",
};

const isFinished = (status: string) => status === "completed";

/** "Falta chip DDD 41" quando a cidade tem DDD e nenhum chip conectado dele; sem DDD, pede o cadastro. */
export function cidadeAviso(info: LoteCidadeRow): string | null {
  if (!info.ddd) return "Falta cadastrar o DDD da cidade";
  return info.chipOk ? null : `Falta chip DDD ${info.ddd}`;
}

/** Texto do motivo que segura o lote (campo last_block da série). */
export function blockLabel(code: string | null | undefined): string {
  if (!code) return "";
  const raw = code.replace(/^blocked:/, "");
  const ddd = /^falta_chip_ddd_([0-9]{2})$/.exec(raw);
  if (ddd) return `Falta chip DDD ${ddd[1]}`;
  const labels: Record<string, string> = {
    fora_da_janela: "Fora da janela de envio; volta no próximo horário",
    proporcao: "Aguardando a vez (60% restaurante, 40% MEI)",
    falta_ddd_cidade: "Falta cadastrar o DDD da cidade",
    aguardando_contatos: "Buscando os contatos do próximo lote",
  };
  return labels[raw] ?? raw;
}

/** Agrupa os lotes por UF → cidade → segmento com o progresso de cada segmento. */
export function groupLotes(overview: LotesOverview): Map<string, CidadeResumo[]> {
  const byCity = new Map<string, CidadeResumo>();
  const serie = (uf: string, cidade: string, seg: LoteSegmento) =>
    overview.series.find((s) => s.uf === uf && s.cidade === cidade && s.segmento === seg);

  for (const lote of overview.lotes) {
    const key = `${lote.uf}|${lote.cidade}`;
    let city = byCity.get(key);
    if (!city) {
      const info = overview.cidades?.find((c) => c.uf === lote.uf && c.cidade === lote.cidade);
      city = {
        uf: lote.uf,
        cidade: lote.cidade,
        ddd: info?.ddd ?? null,
        aviso: overview.sequenceEnabled && info ? cidadeAviso(info) : null,
        segmentos: [],
      };
      byCity.set(key, city);
    }
    let seg = city.segmentos.find((s) => s.segmento === lote.segmento);
    if (!seg) {
      const row = serie(lote.uf, lote.cidade, lote.segmento);
      seg = {
        segmento: lote.segmento,
        status: row?.status ?? "idle",
        // B2B aparece como "não disparar ainda" mesmo antes de a série existir no banco.
        blocked: row ? row.blocked : lote.segmento === "b2b",
        lastBlock: row?.lastBlock ?? null,
        lotes: [],
        atual: 0,
        totalLotes: 0,
        sent: 0,
        replied: 0,
        optouts: 0,
        contatos: 0,
      };
      city.segmentos.push(seg);
    }
    seg.lotes.push(lote);
    seg.totalLotes += 1;
    seg.sent += lote.sent;
    seg.replied += lote.replied;
    seg.optouts += lote.optouts;
    seg.contatos += lote.total;
  }

  const result = new Map<string, CidadeResumo[]>();
  for (const city of byCity.values()) {
    city.segmentos.sort(
      (a, b) => LOTE_SEGMENTOS.indexOf(a.segmento) - LOTE_SEGMENTOS.indexOf(b.segmento),
    );
    for (const seg of city.segmentos) {
      seg.lotes.sort((a, b) => a.numero - b.numero);
      const current = seg.lotes.find((l) => !isFinished(l.status));
      seg.atual = current ? current.numero : seg.totalLotes;
    }
    const list = result.get(city.uf) ?? [];
    list.push(city);
    result.set(city.uf, list);
  }
  for (const list of result.values())
    list.sort((a, b) => a.cidade.localeCompare(b.cidade, "pt-BR"));
  return result;
}

/** Play só quando há lote a iniciar, a série não está bloqueada e não está rodando. */
export function canPlay(seg: SegmentoResumo, canControl: boolean): boolean {
  if (!canControl || seg.blocked || seg.status === "running" || seg.status === "completed")
    return false;
  return seg.lotes.some((l) => l.status === "pending" || l.status === "paused");
}
export const canPause = (seg: SegmentoResumo, canControl: boolean) =>
  canControl && seg.status === "running";

export async function fetchLotesOverview(empresaId: string): Promise<LotesOverview> {
  const { data, error } = await evaRpc("eva_campanhas_lotes_overview", { p_empresa_id: empresaId });
  if (error) throw new Error(error.message);
  return data as unknown as LotesOverview;
}

export async function controlLoteSerie(input: {
  empresaId: string;
  uf: string;
  cidade: string;
  segmento: LoteSegmento;
  action: LoteAction;
}): Promise<{ status: LoteSerieStatus }> {
  const { data, error } = await evaRpc("eva_campanhas_lotes_control", {
    p_empresa_id: input.empresaId,
    p_uf: input.uf,
    p_cidade: input.cidade,
    p_segmento: input.segmento,
    p_action: input.action,
  });
  if (error) throw new Error(error.message);
  return data as unknown as { status: LoteSerieStatus };
}

export const LOTE_TAMANHO = 5000;
/** Teto por lote com a flag de públicos ligada. */
export const LOTE_TAMANHO_PUBLICOS = 1000;

/** Teto de contatos do lote: respeita o valor do banco, nunca passa de 5.000 nem fica abaixo de 1. */
export function loteTamanhoDe(
  overview?: Pick<LotesOverview, "publicosEnabled" | "loteTamanho">,
): number {
  const raw =
    overview?.loteTamanho ?? (overview?.publicosEnabled ? LOTE_TAMANHO_PUBLICOS : LOTE_TAMANHO);
  return Math.max(1, Math.min(LOTE_TAMANHO, Math.floor(raw)));
}

/** Texto curto de público e agente do lote, para a tela. */
export function loteAgenteLabel(lote: Pick<LoteRow, "publicoNome" | "agentName">): string {
  const agente = lote.agentName?.trim();
  const publico = lote.publicoNome?.trim();
  if (publico && agente) return `Público ${publico} · agente ${agente}`;
  if (agente) return `Agente ${agente}`;
  return publico ? `Público ${publico}` : "";
}

type FillDeps = {
  /** Teto do lote; padrão 5.000 (1.000 com a flag de públicos). */
  tamanho?: number;
  importAudience?: (input: MeiAudienceInput) => Promise<{ inserted: number; exhausted: boolean }>;
};

/**
 * Busca no Cofre os melhores contatos ainda não ofertados para um lote gerado (até o teto do lote, em
 * pedidos de até 1.000), com as mesmas travas da importação, e avisa o banco no fim: lote que não
 * recebeu nenhum contato é arquivado e a série conclui.
 */
export async function fillLote(
  lote: Pick<LoteRow, "id" | "uf" | "cidade" | "segmento">,
  deps: FillDeps = {},
): Promise<{ inserted: number }> {
  const importAudience = deps.importAudience ?? importMeiAudience;
  const tamanho = Math.max(1, Math.min(LOTE_TAMANHO, Math.floor(deps.tamanho ?? LOTE_TAMANHO)));
  let inserted = 0;
  for (let round = 0; round < 12 && inserted < tamanho; round += 1) {
    const result = await importAudience({
      campaignId: lote.id,
      runKey: `lote${Date.now().toString(36)}${round}${Math.random().toString(36).slice(2, 8)}`,
      quantity: Math.min(1000, tamanho - inserted),
      filters: { uf: lote.uf, city: lote.cidade, cnae: "" },
      segmento: lote.segmento,
      product: "mobimedical",
      whatsappCheck: "on_send",
    });
    inserted += result.inserted;
    if (result.exhausted || result.inserted === 0) break;
  }
  const { error } = await evaRpc("eva_campanhas_lotes_fill_done", { p_campaign_id: lote.id });
  if (error) throw new Error(error.message);
  return { inserted };
}

type SyncDeps = { sync?: (campaignId: string) => Promise<{ marked: number }> };

/** Marca no Cofre os enviados do lote, em rodadas de até 200, até não sobrar nenhum. */
export async function syncLoteOffered(campaignId: string, deps: SyncDeps = {}): Promise<number> {
  const sync = deps.sync ?? syncOfferedOnSend;
  let total = 0;
  for (let round = 0; round < 40; round += 1) {
    const { marked } = await sync(campaignId);
    if (marked <= 0) break;
    total += marked;
  }
  return total;
}

/**
 * Prepara o lote gerado: primeiro marca como ofertados os enviados dos lotes anteriores da mesma
 * cidade e segmento (para o lote novo não vir repetido), depois busca os contatos no Cofre.
 */
export async function prepareLote(
  lote: Pick<LoteRow, "id" | "uf" | "cidade" | "segmento" | "numero">,
  all: LoteRow[],
  deps: FillDeps & SyncDeps = {},
): Promise<{ inserted: number }> {
  const previous = all.filter(
    (other) =>
      other.uf === lote.uf &&
      other.cidade === lote.cidade &&
      other.segmento === lote.segmento &&
      other.numero < lote.numero &&
      (other.unmarked ?? 0) > 0,
  );
  for (const other of previous) await syncLoteOffered(other.id, deps);
  return fillLote(lote, deps);
}
