/**
 * Segmentos da Base de Leads e prioridade da fila (sem dependência de servidor).
 *
 * A tabela de segmentos é UMA só: `eva_base.segmento` no Cofre, editável pelo dono (nome, CNAEs, ordem e
 * horário). A frente das Mensagens variadas reutiliza esta tabela e estas funções, sem duplicar:
 *  - `GET/POST /api/lead-data/v1/base` com as ações "segments" e "save_segments";
 *  - `segmentForCnae`, `segmentBonus`, `priorityOf` e `isWithinSchedule` abaixo (espelham as funções
 *    SQL eva_base.segmento_de, segmento_bonus e prioridade e as do nó).
 * A posição do segmento na ordem de venda vira um bônus na prioridade da fila, e o resultado real
 * recalibra: bônus = máximo - (ordem - 1) x passo, nunca abaixo de zero.
 */
import type { LeadBaseBonus, LeadBaseSegment } from "./server-runtime";

export const DEFAULT_SEGMENT_BONUS: LeadBaseBonus = { maximum: 20, step: 3 };
export const MAX_SEGMENTS = 30;

export function segmentBonus(order: number, bonus: LeadBaseBonus = DEFAULT_SEGMENT_BONUS): number {
  const position = Math.max(1, Math.trunc(Number(order)) || 99);
  return Math.max(0, bonus.maximum - (position - 1) * bonus.step);
}

/** Prioridade da fila = nota de afinidade (0-100) + bônus da posição do segmento, no máximo 200. */
export function priorityOf(
  note: number,
  order: number,
  bonus: LeadBaseBonus = DEFAULT_SEGMENT_BONUS,
): number {
  return Math.min(200, Math.max(0, Math.trunc(Number(note)) || 0) + segmentBonus(order, bonus));
}

/** Segmento do contato: o de CNAE mais específico (prefixo mais longo); sem CNAE que case, o genérico. */
export function segmentForCnae(
  segments: Pick<LeadBaseSegment, "key" | "cnaes" | "order" | "active">[],
  cnae: string | null | undefined,
): string | null {
  const code = String(cnae ?? "").replace(/\D/g, "");
  let best: { key: string; length: number; order: number } | null = null;
  for (const segment of segments) {
    if (!segment.active) continue;
    const matches = segment.cnaes.filter((prefix) => code.startsWith(prefix));
    const length =
      segment.cnaes.length === 0
        ? 0
        : matches.length
          ? Math.max(...matches.map((p) => p.length))
          : -1;
    if (length < 0) continue;
    if (!best || length > best.length || (length === best.length && segment.order < best.order))
      best = { key: segment.key, length, order: segment.order };
  }
  return best?.key ?? null;
}

const SCHEDULE = /^[0-9]{1,2}-[0-9]{1,2}(,[0-9]{1,2}-[0-9]{1,2}){0,2}$/;

/** Horário do segmento: "8-10,14-16", horas cheias, entre 8h e 20h, até 3 janelas. */
export function validSchedule(value: string): boolean {
  if (!SCHEDULE.test(value)) return false;
  return value.split(",").every((part) => {
    const [from, to] = part.split("-").map(Number);
    return from >= 8 && to <= 20 && from < to;
  });
}

/** A hora (0-23, horário de Brasília) cai numa das janelas de envio do segmento? */
export function isWithinSchedule(schedule: string, hour: number): boolean {
  if (!validSchedule(schedule)) return false;
  return schedule.split(",").some((part) => {
    const [from, to] = part.split("-").map(Number);
    return hour >= from && hour < to;
  });
}

// ------------------------------------------------------------------ formulário da tela

export type SegmentForm = {
  key: string;
  name: string;
  cnaes: string;
  schedule: string;
  active: boolean;
};

export function segmentsToForm(segments: LeadBaseSegment[]): SegmentForm[] {
  return [...segments]
    .sort((a, b) => a.order - b.order)
    .map((s) => ({
      key: s.key,
      name: s.name,
      cnaes: s.cnaes.join(", "),
      schedule: s.schedule,
      active: s.active,
    }));
}

/** Do formulário (na ordem em que a pessoa deixou a lista) para os segmentos, com a ordem 1, 2, 3... */
export function formToSegments(rows: SegmentForm[]): {
  segments: LeadBaseSegment[];
  errors: string[];
} {
  const errors: string[] = [];
  const keys = new Set<string>();
  const segments: LeadBaseSegment[] = [];
  rows.forEach((row, index) => {
    const label = row.name.trim() || `Segmento ${index + 1}`;
    const key = row.key.trim();
    const cnaes = row.cnaes
      .split(/[\s,;]+/)
      .map((c) => c.replace(/\D/g, ""))
      .filter(Boolean);
    if (row.name.trim().length < 2) errors.push(`${label}: escreva o nome (2 a 60 letras).`);
    if (row.name.trim().length > 60) errors.push(`${label}: o nome tem no máximo 60 letras.`);
    if (cnaes.some((c) => c.length < 2 || c.length > 7))
      errors.push(`${label}: cada CNAE tem de 2 a 7 números (separe por vírgula).`);
    if (!validSchedule(row.schedule.trim()))
      errors.push(`${label}: horário no formato 8-10,14-16, entre 8h e 20h.`);
    if (keys.has(key)) errors.push(`${label}: segmento repetido.`);
    keys.add(key);
    segments.push({
      key,
      name: row.name.trim(),
      cnaes: [...new Set(cnaes)],
      order: index + 1,
      schedule: row.schedule.trim(),
      active: row.active,
    });
  });
  if (segments.length === 0) errors.push("Deixe ao menos um segmento.");
  return { segments, errors };
}

/** Chave nova a partir do nome (minúsculas, sem acento, só letras, números e _). */
export function segmentKeyFromName(name: string, taken: Set<string>): string {
  const base =
    name
      .normalize("NFD")
      .replace(/[̀-ͯ]/g, "")
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "_")
      .replace(/^_+|_+$/g, "")
      .slice(0, 30) || "segmento";
  let key = base.length < 2 ? `${base}_x` : base;
  for (let i = 2; taken.has(key); i += 1) key = `${base}_${i}`.slice(0, 40);
  return key;
}
