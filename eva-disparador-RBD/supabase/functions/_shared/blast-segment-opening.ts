// Abertura por segmento da campanha (mei, b2b, restaurante). Puro: serve ao blast-processor
// (Edge) e ao worker eva-queue. Contato sem segmento, ou segmento sem `opening_messages`,
// usa a abertura do agente (comportamento antigo).

export type SegmentOpeningRow = { segmento?: unknown; opening_messages?: unknown };

function cleanList(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value.filter((item): item is string => typeof item === "string" && Boolean(item.trim()));
}

/** Aberturas próprias do segmento; lista vazia quando o segmento não tem ou não existe. */
export function segmentOpeningMessages(
  segments: SegmentOpeningRow[] | null | undefined,
  segmento: string | null | undefined,
): string[] {
  if (!segmento || !Array.isArray(segments)) return [];
  const row = segments.find((item) => item?.segmento === segmento);
  return cleanList(row?.opening_messages);
}

/** Lista de modelos de abertura do contato: a do segmento, se houver; senão a do agente. */
export function pickOpeningTemplates(
  agentTemplates: string[],
  segments: SegmentOpeningRow[] | null | undefined,
  segmento: string | null | undefined,
): string[] {
  const own = segmentOpeningMessages(segments, segmento);
  return own.length > 0 ? own : agentTemplates;
}

/** Todas as aberturas de segmento da campanha, para a checagem de conformidade. */
export function allSegmentOpeningMessages(
  segments: SegmentOpeningRow[] | null | undefined,
): string[] {
  if (!Array.isArray(segments)) return [];
  return segments.flatMap((item) => cleanList(item?.opening_messages));
}
