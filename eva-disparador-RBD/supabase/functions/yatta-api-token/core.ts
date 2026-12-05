// POST /oauth/token da Yatta API (OAuth 2.0 client_credentials).
// Erros seguem a RFC 6749. O segredo e o token só existem aqui em memória: o banco recebe hashes.

const MAX_BODY_BYTES = 4_096;

export type IssueResult =
  | { scopes: string[]; expires_in: number }
  | { error: "invalid_client" | "invalid_scope" };

export type TokenDeps = {
  enabled: boolean;
  issue: (input: {
    clientId: string;
    secretHash: string;
    tokenHash: string;
    scopes: string[];
  }) => Promise<IssueResult>;
  allow: (key: string) => boolean;
  log: (event: Record<string, unknown>) => void;
};

function toHex(bytes: Uint8Array): string {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/**
 * Lê o corpo com teto de bytes sem carregar tudo antes: recusa pelo content-length e corta o
 * stream assim que passa do limite. Devolve null quando o corpo é grande demais.
 */
export async function readBodyLimited(request: Request, maxBytes: number): Promise<string | null> {
  const declared = Number(request.headers.get("content-length") ?? "");
  if (Number.isFinite(declared) && declared > maxBytes) return null;
  if (!request.body) return "";
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > maxBytes) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const all = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    all.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return new TextDecoder().decode(all);
}

export async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return toHex(new Uint8Array(digest));
}

export function newAccessToken(): string {
  return `yat_at_${toHex(crypto.getRandomValues(new Uint8Array(32)))}`;
}

function reply(status: number, body: Record<string, unknown>, extra: HeadersInit = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
      Pragma: "no-cache",
      ...extra,
    },
  });
}

function oauthError(status: number, error: string, extra?: HeadersInit): Response {
  return reply(status, { error }, extra);
}

export function createTokenHandler(deps: TokenDeps) {
  return async (request: Request): Promise<Response> => {
    if (!deps.enabled) return oauthError(503, "temporarily_unavailable");
    if (request.method !== "POST") return oauthError(405, "invalid_request", { Allow: "POST" });

    const contentType = request.headers.get("content-type") ?? "";
    if (!contentType.toLowerCase().startsWith("application/x-www-form-urlencoded")) {
      return oauthError(400, "invalid_request");
    }
    const raw = await readBodyLimited(request, MAX_BODY_BYTES);
    if (raw === null) return oauthError(413, "invalid_request");

    const form = new URLSearchParams(raw);
    if (form.get("grant_type") !== "client_credentials") {
      return oauthError(400, "unsupported_grant_type");
    }
    const clientId = form.get("client_id")?.trim() ?? "";
    const clientSecret = form.get("client_secret") ?? "";
    if (!clientId || !clientSecret) return oauthError(401, "invalid_client");
    if (!deps.allow(clientId)) {
      return oauthError(429, "temporarily_unavailable", { "Retry-After": "60" });
    }

    const scopes = (form.get("scope") ?? "").split(" ").filter(Boolean);
    const token = newAccessToken();
    try {
      const result = await deps.issue({
        clientId,
        secretHash: await sha256Hex(clientSecret),
        tokenHash: await sha256Hex(token),
        scopes,
      });
      if ("error" in result) {
        return oauthError(result.error === "invalid_client" ? 401 : 400, result.error);
      }
      return reply(200, {
        access_token: token,
        token_type: "Bearer",
        expires_in: result.expires_in,
        scope: result.scopes.join(" "),
      });
    } catch {
      deps.log({
        message: "Não consegui emitir o token da Yatta API porque o banco não respondeu.",
        code: "yatta_api_token_issue_failed",
      });
      return oauthError(503, "temporarily_unavailable");
    }
  };
}
