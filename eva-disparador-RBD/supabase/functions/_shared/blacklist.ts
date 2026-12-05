import { canonicalPhone } from "./phone.ts";

// The Data API returns at most max_rows (1,000 by default) per request, so a
// single select of a user's blacklist silently drops every entry after the
// first page and those numbers would be messaged. Read it page by page.
const PAGE_SIZE = 1_000;
const MAX_ROWS = 200_000;

// Structural on purpose: edge functions pass a supabase-js client, tests a fake.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type BlacklistClient = { from(table: "blacklist"): any };

export async function readBlacklistRows<Row = { phone?: string | null }>(
  client: BlacklistClient,
  filters: Record<string, unknown>,
  columns = "phone",
): Promise<{ data: Row[] | null; error: unknown }> {
  const rows: Row[] = [];
  for (let from = 0; from < MAX_ROWS; from += PAGE_SIZE) {
    let query = client.from("blacklist").select(columns);
    for (const [column, value] of Object.entries(filters)) query = query.eq(column, value);
    const { data, error } = await query
      .order("id", { ascending: true })
      .range(from, from + PAGE_SIZE - 1);
    if (error) return { data: null, error };
    const page = (data ?? []) as Row[];
    rows.push(...page);
    if (page.length < PAGE_SIZE) return { data: rows, error: null };
  }
  return { data: null, error: new Error("blacklist_too_large") };
}

/**
 * Formas em que um mesmo número costuma estar gravado na blacklist (a tela aceita texto
 * livre): 13 dígitos canônicos, sem o 55, sem o nono dígito, com "+" e com o sufixo do
 * WhatsApp. Puro, para o processador e os testes concordarem.
 */
export function blacklistPhoneVariants(canonicalPhone: string): string[] {
  const digits = String(canonicalPhone ?? "").replace(/\D/g, "");
  if (!digits) return [];
  const variants = new Set<string>([digits, `+${digits}`, `${digits}@s.whatsapp.net`]);
  if (digits.length === 13 && digits.startsWith("55")) {
    const national = digits.slice(2);
    variants.add(national);
    // Número gravado antes do nono dígito: 55 + DDD + 8 dígitos.
    if (national[2] === "9") {
      const withoutNinth = `${national.slice(0, 2)}${national.slice(3)}`;
      variants.add(`55${withoutNinth}`);
      variants.add(`+55${withoutNinth}`);
      variants.add(withoutNinth);
    }
  }
  return [...variants];
}

/**
 * Compara uma linha da blacklist (texto livre: com ou sem 55, formatada, sem o nono dígito)
 * com o destino. A linha sem DDI ganha o 55 antes da comparação; antes, "11999999999"
 * nunca batia com "5511999999999" e o número bloqueado recebia mensagem.
 */
export function blacklistPhoneMatches(
  rowPhone: string | null | undefined,
  target: string,
): boolean {
  const rowDigits = blacklistComparablePhone(rowPhone);
  const targetDigits = blacklistComparablePhone(target);
  return Boolean(rowDigits) && rowDigits === targetDigits;
}

/**
 * Forma comparável: 10 ou 11 dígitos sem DDI ganham o 55 antes do canonicalPhone, para o
 * celular antigo (sem o nono dígito) ganhar o 9 e o fixo ficar com 12 dígitos.
 */
export function blacklistComparablePhone(raw: string | null | undefined): string {
  let digits = String(raw ?? "")
    .replace(/@.*$/, "")
    .replace(/\D/g, "");
  if (digits.length === 10 || digits.length === 11) digits = `55${digits}`;
  return canonicalPhone(digits);
}

/**
 * Consulta pontual da blacklist pelo destino, em vez de ler a lista inteira a cada envio.
 * Devolve só as linhas cujo `phone` está numa das formas conhecidas do número; quem chama
 * ainda compara pela forma canônica. O claim no banco (claim_blast_contacts) continua
 * sendo a autoridade: ele compara por dígitos, com e sem o nono dígito.
 */
export async function readBlacklistMatches<Row = { phone?: string | null }>(
  client: BlacklistClient,
  filters: Record<string, unknown>,
  canonicalPhone: string,
  columns = "phone",
): Promise<{ data: Row[] | null; error: unknown }> {
  const variants = blacklistPhoneVariants(canonicalPhone);
  if (variants.length === 0) return { data: [], error: null };
  let query = client.from("blacklist").select(columns);
  for (const [column, value] of Object.entries(filters)) query = query.eq(column, value);
  const { data, error } = await query.in("phone", variants).limit(PAGE_SIZE);
  if (error) return { data: null, error };
  return { data: (data ?? []) as Row[], error: null };
}
