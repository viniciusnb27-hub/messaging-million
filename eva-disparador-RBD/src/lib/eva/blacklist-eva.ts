// Blacklist da EVA (quem pediu para sair, LGPD): uma lista só para a plataforma, POR PRODUTO.
// A tela fala com 4 RPCs que a frente F7 publica (branch fix/f7-blacklist-produto). O contrato
// abaixo é o que a tela espera; se a F7 usar outro nome ou formato, só este arquivo muda.
//   eva_blacklist_list(p_empresa uuid, p_product text, p_search text, p_limit int) -> jsonb
//     { items: [{ id, phone, product_code|null, reason, source, created_at, created_by_name,
//                 removable }], products: [{ code, name }] }
//   eva_blacklist_add(p_empresa uuid, p_phone text, p_product text|null, p_reason text) -> jsonb
//   eva_blacklist_remove(p_empresa uuid, p_id uuid, p_reason text) -> jsonb   (grava o registro LGPD)
//   eva_blacklist_check(p_empresa uuid, p_phone text) -> jsonb { blocked, products: [text] }
import { evaRpc, type EvaRpcArgsParam, type EvaRpcName } from "@/integrations/supabase/rpc";
import { num, rec, str } from "@/lib/eva/json-parse";

export const BLACKLIST_EVA_FLAG = "eva.blacklist_eva";
export const ALL_PRODUCTS = "__all__";
export const ALL_PRODUCTS_LABEL = "Todos os produtos";
export const REASON_MIN = 4;
export const REASON_MAX = 160;

export type BlacklistProduct = { code: string; name: string };
export type BlacklistItem = {
  id: string;
  phone: string;
  /** null = registro antigo, sem produto: vale para todos. */
  productCode: string | null;
  reason: string;
  source: string | null;
  createdAt: string | null;
  createdByName: string | null;
  /** Pedido do próprio contato não sai por aqui; só o que a Diretoria incluiu à mão. */
  removable: boolean;
};
export type BlacklistOverview = { items: BlacklistItem[]; products: BlacklistProduct[] };

export function productLabel(code: string | null, products: readonly BlacklistProduct[]): string {
  if (!code) return ALL_PRODUCTS_LABEL;
  return products.find((p) => p.code === code)?.name ?? code;
}

export function parseBlacklistOverview(raw: unknown): BlacklistOverview {
  const root = rec(raw);
  const list = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
  const items: BlacklistItem[] = [];
  for (const entry of list(root.items)) {
    const r = rec(entry);
    const id = str(r.id);
    const phone = str(r.phone);
    if (!id || !phone) continue;
    items.push({
      id,
      phone,
      productCode: str(r.product_code) || null,
      reason: str(r.reason) ?? "Pediu para sair",
      source: str(r.source),
      createdAt: str(r.created_at),
      createdByName: str(r.created_by_name),
      removable: r.removable === true,
    });
  }
  const products: BlacklistProduct[] = [];
  for (const entry of list(root.products)) {
    const r = rec(entry);
    const code = str(r.code);
    if (code) products.push({ code, name: str(r.name) ?? code });
  }
  return { items, products };
}

export function maskPhone(phone: string): string {
  const digits = phone.replace(/\D/g, "");
  if (digits.length < 8) return phone;
  return `${digits.slice(0, 4)}•••••${digits.slice(-4)}`;
}

export function isValidBrazilPhone(value: string): boolean {
  const digits = value.replace(/\D/g, "");
  return digits.length >= 10 && digits.length <= 13;
}

export function isReasonValid(reason: string): boolean {
  const size = reason.trim().length;
  return size >= REASON_MIN && size <= REASON_MAX;
}

/** A F7 ainda não publicou a RPC neste banco: a tela mostra "em preparação" em vez de erro. */
export function isMissingRpc(error: unknown): boolean {
  const e = rec(error);
  const code = str(e.code) ?? "";
  const message = str(e.message) ?? "";
  return code === "PGRST202" || code === "42883" || /could not find the function/i.test(message);
}

const ERRORS: Record<string, string> = {
  blacklist_denied: "Só a Diretoria pode mudar a Blacklist da EVA.",
  blacklist_not_removable: "Este número pediu para sair sozinho e não pode ser liberado por aqui.",
  blacklist_phone_invalid: "O número não parece válido.",
};
export function blacklistErrorText(error: unknown): string {
  const message = error instanceof Error ? error.message : (str(rec(error).message) ?? "");
  for (const [code, text] of Object.entries(ERRORS)) {
    if (message.includes(code)) return text;
  }
  return "Não foi possível concluir. Tente de novo.";
}

async function call<N extends EvaRpcName>(name: N, ...rest: EvaRpcArgsParam<N>): Promise<unknown> {
  const { data, error } = await evaRpc(name, ...rest);
  if (error) throw error;
  return data;
}

export async function fetchBlacklist(
  empresaId: string,
  product: string | null,
  search: string,
): Promise<BlacklistOverview> {
  return parseBlacklistOverview(
    await call("eva_blacklist_list", {
      p_empresa: empresaId,
      p_product: product,
      p_search: search.trim() || null,
      p_limit: 200,
    }),
  );
}

export async function addToBlacklist(input: {
  empresaId: string;
  phone: string;
  product: string | null;
  reason: string;
}): Promise<void> {
  await call("eva_blacklist_add", {
    p_empresa: input.empresaId,
    p_phone: input.phone.replace(/\D/g, ""),
    p_product: input.product,
    p_reason: input.reason.trim(),
  });
}

export async function removeFromBlacklist(
  empresaId: string,
  id: string,
  reason: string,
): Promise<void> {
  await call("eva_blacklist_remove", {
    p_empresa: empresaId,
    p_id: id,
    p_reason: reason.trim(),
  });
}

/** Selo "Na blacklist" da ficha do contato. Falha em silêncio: sem selo é melhor que erro. */
export async function checkBlacklisted(
  empresaId: string,
  phone: string,
): Promise<{ blocked: boolean; products: string[] }> {
  try {
    const r = rec(await call("eva_blacklist_check", { p_empresa: empresaId, p_phone: phone }));
    const products = Array.isArray(r.products)
      ? r.products.filter((p): p is string => typeof p === "string")
      : [];
    return { blocked: r.blocked === true || num(r.count) > 0, products };
  } catch {
    return { blocked: false, products: [] };
  }
}
