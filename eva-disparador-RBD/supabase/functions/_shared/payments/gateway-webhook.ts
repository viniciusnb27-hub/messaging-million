// Entrada de webhook de gateway, genérica por provider_key. O Asaas tem caminho próprio.
//
// - Flag do provedor desligada na empresa da conta (padrão) ou conta desconhecida: 404, nada
//   gravado. A decisão é do banco (eva_gateway_event_receive), num único passo.
// - Ligada: confere o token do webhook (sha256 em SQL contra a conta) e guarda o corpo bruto, em
//   bytes exatos, para verifyWebhook conferir a assinatura depois. O corpo não é interpretado
//   aqui: id, tipo e valor só valem depois de verifyWebhook, no processador.
// - O corpo e o token nunca são logados nem devolvidos.

type RpcResult = { data: unknown; error: unknown };

export type GatewayWebhookService = {
  rpc: (name: string, args: Record<string, unknown>) => Promise<RpcResult>;
};

export type GatewayWebhookOptions = {
  service: GatewayWebhookService;
  providerKey: string;
  /** Cabeçalho com o token da conta. Nunca é gravado. */
  tokenHeader: string;
};

const MAX_BODY_BYTES = 64 * 1024;
const MAX_HEADERS = 32;
const MAX_HEADER_VALUE = 1024;
const ACCOUNT_REF = /^[^\s\p{Cc}]{1,255}$/u;
const TOKEN = /^[\x21-\x7e]{16,512}$/;
// O nome do cabeçalho de assinatura de cada provedor só vem com a documentação dele, por isso a
// lista é de exclusão: fica de fora tudo que tem cara de credencial ou identifica a origem.
const SENSITIVE_HEADER =
  /auth|cookie|token|secret|key|pass|session|forwarded|real-ip|client-ip|^cf-|^x-sb-|^sb-/i;

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });

const notFound = () => json(404, { error: "not_found" });

async function sha256Hex(data: Uint8Array): Promise<string> {
  // Cópia com ArrayBuffer próprio (BufferSource exige ArrayBuffer, não SharedArrayBuffer).
  const digest = await crypto.subtle.digest("SHA-256", new Uint8Array(data));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function toBase64(data: Uint8Array): string {
  let binary = "";
  for (let index = 0; index < data.length; index += 0x8000) {
    binary += String.fromCharCode(...data.subarray(index, index + 0x8000));
  }
  return btoa(binary);
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export function storableHeaders(headers: Headers, tokenHeader: string): Record<string, string> {
  const stored: Record<string, string> = {};
  let count = 0;
  headers.forEach((value, name) => {
    const key = name.toLowerCase();
    if (count >= MAX_HEADERS || value.length > MAX_HEADER_VALUE) return;
    if (key === tokenHeader.toLowerCase() || SENSITIVE_HEADER.test(key)) return;
    stored[key] = value;
    count += 1;
  });
  return stored;
}

/**
 * Provedor que só aceita URL cadastrada recebe o token em ?token=. Aqui ele vira o cabeçalho que a
 * entrada confere e sai do pedido inteiro: da URL e de todo cabeçalho que a repita (como
 * x-original-url), porque os cabeçalhos são guardados com o evento. A URL com token nunca vai para
 * log, para mensagem de erro nem para o banco.
 */
export async function moveUrlTokenToHeader(
  request: Request,
  tokenHeader: string,
): Promise<Request> {
  const url = new URL(request.url);
  const token = url.searchParams.get("token");
  url.searchParams.delete("token");
  const headers = new Headers();
  request.headers.forEach((value, name) => {
    if (name.toLowerCase() === tokenHeader.toLowerCase()) return;
    if (!token || !value.includes(token)) headers.set(name, value);
  });
  if (token) headers.set(tokenHeader, token);
  return new Request(url, { method: "POST", headers, body: await request.arrayBuffer() });
}

export function createGatewayWebhookHandler(options: GatewayWebhookOptions) {
  const { service, providerKey, tokenHeader } = options;
  return async (request: Request): Promise<Response> => {
    // Tudo que não chega a ser um evento de conta conhecida com a flag ligada responde 404.
    if (request.method !== "POST") return notFound();

    const accountRef = new URL(request.url).searchParams.get("conta") ?? "";
    if (!ACCOUNT_REF.test(accountRef)) return notFound();

    const length = Number(request.headers.get("content-length") ?? "0");
    if (Number.isFinite(length) && length > MAX_BODY_BYTES) return notFound();
    const raw = new Uint8Array(await request.arrayBuffer());
    if (raw.byteLength > MAX_BODY_BYTES) return notFound();

    const token = request.headers.get(tokenHeader)?.trim() ?? "";
    const tokenHash = TOKEN.test(token) ? await sha256Hex(new TextEncoder().encode(token)) : null;

    const { data, error } = await service.rpc("eva_gateway_event_receive", {
      p_provider_key: providerKey,
      p_account_ref: accountRef,
      p_token_sha256: tokenHash,
      p_payload_sha256: await sha256Hex(raw),
      p_raw_body_base64: toBase64(raw),
      p_request_headers: storableHeaders(request.headers, tokenHeader),
    });
    if (error || !isRecord(data)) return json(503, { error: "unavailable" });

    if (data.accepted === true)
      return json(200, { received: true, duplicate: data.duplicate === true });
    if (data.reason === "unauthorized") return json(401, { error: "unauthorized" });
    if (data.reason === "invalid") return json(400, { error: "invalid_event" });
    return notFound();
  };
}
