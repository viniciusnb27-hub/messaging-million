// Entrega de webhook da Yatta API: assinatura HMAC SHA-256 e bloqueio de SSRF.
//
// * Assinatura: HMAC SHA-256 em hexadecimal de `{timestamp}.{corpo bruto}`, com o segredo do
//   destino (EventEnvelope do common.yaml). Durante as 24 horas depois de uma troca de segredo,
//   X-Yatta-Signature-Previous leva a assinatura com o segredo anterior.
// * SSRF: só https na porta 443, sem usuário na URL, sem localhost, sem nome interno, sem IP
//   privado (literal ou resolvido por DNS) e sem seguir redirect. 3xx conta como falha.
// * Risco que fica: o fetch do Deno resolve o nome de novo (DNS rebinding entre a conferência e a
//   conexão). Antes de ligar a entrega em produção, o dono decide se passa por proxy de saída.

const MAX_URL_LENGTH = 2048;
const DELIVERY_TIMEOUT_MS = 10_000;
const BLOCKED_SUFFIXES = [".localhost", ".local", ".internal", ".home.arpa", ".lan", ".intranet"];

export type UrlCheck = { ok: true; url: URL } | { ok: false; reason: UrlRefusal };
export type UrlRefusal =
  | "url_invalid"
  | "https_required"
  | "port_not_allowed"
  | "credentials_not_allowed"
  | "host_not_allowed"
  | "private_address";

function toHex(bytes: Uint8Array): string {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export async function hmacSha256Hex(secret: string, message: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message));
  return toHex(new Uint8Array(signature));
}

/** Assinatura do common.yaml: HMAC SHA-256 hex de `{timestamp}.{corpo bruto}`. */
export function signWebhook(secret: string, timestamp: number, body: string): Promise<string> {
  return hmacSha256Hex(secret, `${timestamp}.${body}`);
}

function parseIpv4(value: string): number[] | null {
  const parts = value.split(".");
  if (parts.length !== 4) return null;
  const octets = parts.map((part) => (/^\d{1,3}$/.test(part) ? Number(part) : NaN));
  return octets.every((octet) => Number.isInteger(octet) && octet <= 255) ? octets : null;
}

function isPrivateIpv4([a, b, c]: number[]): boolean {
  return (
    a === 0 || // "esta rede"
    a === 10 ||
    a === 127 ||
    (a === 100 && b >= 64 && b <= 127) || // CGNAT
    (a === 169 && b === 254) || // link-local e metadados de nuvem
    (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && b === 0 && (c === 0 || c === 2)) ||
    (a === 192 && b === 88 && c === 99) ||
    (a === 192 && b === 168) ||
    (a === 198 && (b === 18 || b === 19)) ||
    (a === 198 && b === 51 && c === 100) ||
    (a === 203 && b === 0 && c === 113) ||
    a >= 224 // multicast, reservado e broadcast
  );
}

/** Expande um IPv6 para 8 grupos de 16 bits. Devolve null se não for IPv6 válido. */
function parseIpv6(value: string): number[] | null {
  let text = value.toLowerCase();
  if (text.includes("%")) return null; // zona (fe80::1%eth0) nunca é destino público
  const groups: number[] = [];
  const tail = /(\d{1,3}(?:\.\d{1,3}){3})$/.exec(text);
  if (tail) {
    const v4 = parseIpv4(tail[1]);
    if (!v4) return null;
    text = `${text.slice(0, -tail[1].length)}${((v4[0] << 8) | v4[1]).toString(16)}:${((v4[2] << 8) | v4[3]).toString(16)}`;
  }
  const halves = text.split("::");
  if (halves.length > 2) return null;
  const read = (part: string) => (part ? part.split(":") : []);
  const head = read(halves[0]);
  const rest = halves.length === 2 ? read(halves[1]) : [];
  if ([...head, ...rest].some((group) => !/^[0-9a-f]{1,4}$/.test(group))) return null;
  const missing = 8 - head.length - rest.length;
  if (halves.length === 2 ? missing < 1 : missing !== 0) return null;
  groups.push(...head.map((g) => parseInt(g, 16)));
  for (let i = 0; i < missing && halves.length === 2; i += 1) groups.push(0);
  groups.push(...rest.map((g) => parseInt(g, 16)));
  return groups.length === 8 ? groups : null;
}

// IPv6 só é público dentro de 2000::/3 (unicast global), fora de documentação, Teredo, ORCHID e
// 6to4. Todo o resto (loopback, ::, mapeado de IPv4, ULA fc00::/7, link-local, multicast) é
// bloqueado.
function isPrivateIpv6(groups: number[]): boolean {
  const [g0, g1] = groups;
  if ((g0 & 0xe000) !== 0x2000) return true;
  if (g0 === 0x2001 && g1 === 0x0db8) return true; // documentação
  if (g0 === 0x2001 && g1 === 0x0000) return true; // Teredo
  if (g0 === 0x2001 && (g1 & 0xfff0) === 0x0010) return true; // ORCHID
  if (g0 === 0x2001 && (g1 & 0xfff0) === 0x0020) return true; // ORCHIDv2
  if (g0 === 0x2002) return true; // 6to4 carrega IPv4 qualquer
  return false;
}

/** true para todo endereço que não é público na internet, ou que não dá para ler. */
export function isPrivateAddress(address: string): boolean {
  const bare = address.replace(/^\[|\]$/g, "");
  const v4 = parseIpv4(bare);
  if (v4) return isPrivateIpv4(v4);
  const v6 = parseIpv6(bare);
  if (v6) return isPrivateIpv6(v6);
  return true;
}

function isIpLiteral(hostname: string): boolean {
  return parseIpv4(hostname) !== null || hostname.startsWith("[");
}

/** Confere a URL do destino sem rede: formato, https, porta, host e IP literal. */
export function checkWebhookUrl(raw: unknown): UrlCheck {
  if (typeof raw !== "string" || !raw || raw.length > MAX_URL_LENGTH) {
    return { ok: false, reason: "url_invalid" };
  }
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return { ok: false, reason: "url_invalid" };
  }
  if (url.protocol !== "https:") return { ok: false, reason: "https_required" };
  if (url.username || url.password) return { ok: false, reason: "credentials_not_allowed" };
  if (url.port && url.port !== "443") return { ok: false, reason: "port_not_allowed" };
  if (url.hash) return { ok: false, reason: "url_invalid" };
  // O parser WHATWG já normaliza 0x7f.1, 2130706433 e afins para 127.0.0.1.
  const host = url.hostname.toLowerCase().replace(/\.$/, "");
  if (isIpLiteral(host)) {
    return isPrivateAddress(host) ? { ok: false, reason: "private_address" } : { ok: true, url };
  }
  if (
    !host.includes(".") ||
    host === "localhost" ||
    BLOCKED_SUFFIXES.some((suffix) => host.endsWith(suffix))
  ) {
    return { ok: false, reason: "host_not_allowed" };
  }
  return { ok: true, url };
}

export type Resolver = (hostname: string) => Promise<string[]>;

/** Confere a URL e todos os endereços que o DNS devolve. Nenhum pode ser privado. */
export async function checkWebhookTarget(raw: string, resolve: Resolver): Promise<UrlCheck> {
  const check = checkWebhookUrl(raw);
  if (!check.ok) return check;
  const host = check.url.hostname.toLowerCase().replace(/\.$/, "");
  if (isIpLiteral(host)) return check;
  let addresses: string[];
  try {
    addresses = await resolve(host);
  } catch {
    return { ok: false, reason: "host_not_allowed" };
  }
  if (!addresses.length || addresses.some(isPrivateAddress)) {
    return { ok: false, reason: "private_address" };
  }
  return check;
}

export type ClaimedDelivery = {
  deliveryId: number;
  attempt: number;
  url: string;
  secret: string | null;
  previousSecret: string | null;
  event: { id: string } & Record<string, unknown>;
};

export type DispatcherDeps = {
  claim: (limit: number) => Promise<ClaimedDelivery[]>;
  finish: (input: {
    deliveryId: number;
    ok: boolean;
    statusCode: number | null;
    error: string | null;
  }) => Promise<unknown>;
  resolve: Resolver;
  fetch: typeof fetch;
  now: () => number;
  log: (event: Record<string, unknown>) => void;
};

export type DispatchSummary = { claimed: number; delivered: number; failed: number };

/** Manda uma rodada de entregas pendentes. Quem chama decide quando; aqui não há agendamento. */
export function createWebhookDispatcher(deps: DispatcherDeps) {
  const deliverOne = async (
    item: ClaimedDelivery,
  ): Promise<{ ok: boolean; statusCode: number | null; error: string | null }> => {
    if (!item.secret) return { ok: false, statusCode: null, error: "secret_missing" };
    const target = await checkWebhookTarget(item.url, deps.resolve);
    if (!target.ok) return { ok: false, statusCode: null, error: target.reason };

    const body = JSON.stringify(item.event);
    const timestamp = Math.floor(deps.now() / 1000);
    const headers: Record<string, string> = {
      "Content-Type": "application/json",
      "User-Agent": "Yatta-Webhooks/1",
      "X-Yatta-Event-Id": item.event.id,
      "X-Yatta-Timestamp": String(timestamp),
      "X-Yatta-Signature": await signWebhook(item.secret, timestamp, body),
    };
    if (item.previousSecret) {
      headers["X-Yatta-Signature-Previous"] = await signWebhook(
        item.previousSecret,
        timestamp,
        body,
      );
    }
    try {
      const response = await deps.fetch(target.url.toString(), {
        method: "POST",
        headers,
        body,
        redirect: "manual",
        signal: AbortSignal.timeout(DELIVERY_TIMEOUT_MS),
      });
      await response.body?.cancel();
      if (response.status >= 200 && response.status < 300) {
        return { ok: true, statusCode: response.status, error: null };
      }
      const redirected = response.status >= 300 && response.status < 400;
      return {
        ok: false,
        statusCode: response.status,
        error: redirected ? "redirect_not_allowed" : "non_2xx",
      };
    } catch (error) {
      const timeout = error instanceof DOMException && error.name === "TimeoutError";
      return { ok: false, statusCode: null, error: timeout ? "timeout" : "network_error" };
    }
  };

  return async (limit: number): Promise<DispatchSummary> => {
    const items = await deps.claim(limit);
    const summary: DispatchSummary = { claimed: items.length, delivered: 0, failed: 0 };
    for (const item of items) {
      const result = await deliverOne(item);
      await deps.finish({ deliveryId: item.deliveryId, ...result });
      if (result.ok) summary.delivered += 1;
      else summary.failed += 1;
      if (!result.ok) {
        // Sem URL nem segredo no log: só o id e o motivo.
        deps.log({
          message: "Entrega de webhook sem sucesso; o banco agenda a próxima tentativa.",
          code: "yatta_api_webhook_delivery_failed",
          deliveryId: item.deliveryId,
          reason: result.error,
          statusCode: result.statusCode,
        });
      }
    }
    return summary;
  };
}
