// Origem de anúncio clique-para-WhatsApp (CTWA) na mensagem que chega pelo UAZAPI.
// O UAZAPI repassa o payload do whatsmeow; o anúncio vem em `externalAdReply`
// (às vezes dentro de `contextInfo`) ou, no formato da API oficial, em `referral`.
// Puro: sem rede, sem banco, nunca lança erro.
import { z } from "https://esm.sh/zod@4.4.3";

export type CtwaReferral = {
  adId: string;
  sourceType: string | null;
  sourceUrl: string | null;
  ctwaClid: string | null;
};

const MAX_DEPTH = 6;
const MAX_KEYS_PER_LEVEL = 200;

const adId = z
  .string()
  .trim()
  .regex(/^[A-Za-z0-9_.:-]{1,100}$/);
const optionalText = (max: number) =>
  z
    .string()
    .trim()
    .max(max)
    .optional()
    .nullable()
    .catch(null)
    .transform((value) => (value ? value : null));
const sourceUrl = z
  .string()
  .trim()
  .max(1000)
  .regex(/^https?:\/\//i)
  .optional()
  .nullable()
  .catch(null)
  .transform((value) => value ?? null);

const whatsmeowSchema = z
  .object({
    sourceID: adId.optional(),
    sourceId: adId.optional(),
    sourceType: optionalText(40),
    sourceURL: sourceUrl,
    sourceUrl: sourceUrl,
    ctwaClid: optionalText(500),
  })
  .transform((value) => ({
    adId: value.sourceID ?? value.sourceId ?? null,
    sourceType: value.sourceType,
    sourceUrl: value.sourceURL ?? value.sourceUrl,
    ctwaClid: value.ctwaClid,
  }));

const referralSchema = z
  .object({
    source_id: adId,
    source_type: optionalText(40),
    source_url: sourceUrl,
    ctwa_clid: optionalText(500),
  })
  .transform((value) => ({
    adId: value.source_id,
    sourceType: value.source_type,
    sourceUrl: value.source_url,
    ctwaClid: value.ctwa_clid,
  }));

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function parseCandidate(key: string, value: unknown): CtwaReferral | null {
  if (!isRecord(value)) return null;
  const parsed =
    key === "referral" ? referralSchema.safeParse(value) : whatsmeowSchema.safeParse(value);
  if (!parsed.success || !parsed.data.adId) return null;
  return { ...parsed.data, adId: parsed.data.adId };
}

function search(value: unknown, depth: number): CtwaReferral | null {
  if (depth > MAX_DEPTH || typeof value !== "object" || value === null) return null;
  const entries = Array.isArray(value)
    ? value.map((item, index) => [String(index), item] as const)
    : Object.entries(value);
  const children: unknown[] = [];
  for (const [key, child] of entries.slice(0, MAX_KEYS_PER_LEVEL)) {
    if (key === "externalAdReply" || key === "referral") {
      const found = parseCandidate(key, child);
      if (found) return found;
    }
    if (typeof child === "object" && child !== null) children.push(child);
  }
  for (const child of children) {
    const found = search(child, depth + 1);
    if (found) return found;
  }
  return null;
}

/** Acha a origem do anúncio na mensagem; `null` quando não há ou o dado é inválido. */
export function extractCtwaReferral(msg: unknown): CtwaReferral | null {
  try {
    return search(msg, 0);
  } catch {
    return null;
  }
}
