import {
  BankingError,
  BankingUnavailableError,
  type BankingUncertainReason,
} from "./banking-provider.ts";

// Cliente do C6 Bank. Fonte: YAML OpenAPI públicos do portal (developers.c6bank.com.br/yamls/).
// Autenticação: POST /v1/auth/ (form urlencoded, client_credentials) devolve access_token e
// expires_in; as demais APIs levam "Authorization: Bearer". Todas exigem mTLS, que o transporte
// injetado apresenta. O cliente nunca repete pedido com efeito e nunca escreve em log: mensagem de
// erro não leva URL, corpo, segredo nem token. Credencial e certificado só chegam por
// `credentials()`, lidos do Vault na hora do uso.

const DEFAULT_TIMEOUT_MS = 15_000;
const TOKEN_MARGIN_MS = 60 * 1000;
const AUTH_PATH = "/v1/auth/";

export type JsonObject = Record<string, unknown>;

const isObject = (value: unknown): value is JsonObject =>
  typeof value === "object" && value !== null && !Array.isArray(value);
export const objectAt = (value: unknown): JsonObject | undefined =>
  isObject(value) ? value : undefined;
export const textAt = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

export const C6_BLOCKED_MESSAGE = "aguardando documentação homologada do C6";

/** Capacidade sem doc pública confirmada. Nada foi enviado. */
export class C6BlockedError extends BankingError {
  constructor(
    readonly method: string,
    detail: string = C6_BLOCKED_MESSAGE,
  ) {
    super(`C6.${method}: ${detail}.`);
  }
}

/** Ambiente ou segredo fora do formato esperado. */
export class C6ConfigError extends BankingError {}

/** Não há transporte com certificado de cliente neste ambiente. Nada foi enviado. */
export class C6TransportUnavailableError extends BankingError {
  constructor() {
    super("Transporte mTLS do C6 não configurado neste ambiente.");
  }
}

/** O C6 recusou de forma firme (4xx). */
export class C6RejectedError extends BankingError {
  constructor(
    readonly httpStatus: number,
    readonly providerMessage?: string,
  ) {
    super(`C6 recusou o pedido (HTTP ${httpStatus}).`);
  }
}

/** Resposta legível, mas fora do que o YAML do C6 prova. Nada é presumido. */
export class C6ResponseError extends BankingError {}

export interface C6Credentials {
  clientId: string;
  clientSecret: string;
  /** Certificado de cliente (PEM) e chave privada: só vindos do Vault, nunca em log. */
  certificate: string;
  privateKey: string;
}

export interface C6TransportRequest {
  method: "GET" | "POST" | "PUT" | "PATCH" | "DELETE";
  path: string;
  headers?: Record<string, string>;
  body?: string;
  signal?: AbortSignal;
}

export interface C6TransportResponse {
  status: number;
  text: string;
}

/**
 * Quem fala de verdade com o C6 e apresenta o certificado de cliente. Injetável porque Supabase
 * Edge Functions não têm mTLS de saída garantido; a alternativa é um transporte no worker da VPS,
 * que implementa esta mesma interface.
 */
export interface C6Transport {
  send(request: C6TransportRequest): Promise<C6TransportResponse>;
}

export const unavailableC6Transport: C6Transport = {
  send() {
    return Promise.reject(new C6TransportUnavailableError());
  },
};

export type C6SendOutcome =
  | { kind: "response"; response: C6TransportResponse }
  | { kind: "uncertain"; reason: BankingUncertainReason };

/** Resultado de um pedido já autenticado: sucesso, recusa firme ou incerteza. */
export type C6Outcome =
  | { kind: "ok"; status: number; body?: JsonObject }
  | { kind: "rejected"; httpStatus: number; message?: string }
  | { kind: "uncertain"; reason: BankingUncertainReason };

/** A mensagem do provedor pode ecoar o pedido: sai sem e-mail, documento, chave ou token. */
export const redactProviderMessage = (message: string): string =>
  message
    .replace(/eyJ[\w-]+\.[\w-]+\.[\w-]+/g, "[token]")
    .replace(/[\w.+-]+@[\w.-]+/g, "[email]")
    .replace(/\+?\d[\d.\-/ ]{6,}\d/g, "[numero]")
    .slice(0, 200);

function classify(response: C6TransportResponse): C6Outcome {
  const { status, text } = response;
  if (status >= 200 && status < 300) {
    if (text.trim() === "") return { kind: "ok", status };
    try {
      const body = objectAt(JSON.parse(text));
      return body
        ? { kind: "ok", status, body }
        : { kind: "uncertain", reason: "UNREADABLE_RESPONSE" };
    } catch {
      return { kind: "uncertain", reason: "UNREADABLE_RESPONSE" };
    }
  }
  if (status >= 400 && status < 500) {
    let message: string | undefined;
    try {
      const body = objectAt(JSON.parse(text));
      message = textAt(body?.message) ?? textAt(body?.detail) ?? textAt(body?.title);
    } catch {
      message = undefined;
    }
    return {
      kind: "rejected",
      httpStatus: status,
      ...(message ? { message: redactProviderMessage(message) } : {}),
    };
  }
  return { kind: "uncertain", reason: "UNREADABLE_RESPONSE" };
}

export interface C6ClientOptions {
  now?: () => number;
  baseUrl: string;
  /** Lida na hora do uso, do cofre. O cliente não guarda o segredo. */
  credentials: () => Promise<C6Credentials>;
  transport?: C6Transport;
  timeoutMs?: number;
}

export function c6BaseUrlFromEnv(read: (name: string) => string | undefined): string {
  const value = read("C6_BASE_URL")?.trim();
  if (!value) throw new C6ConfigError("C6_BASE_URL não configurada.");
  return value;
}

export class C6Client {
  readonly baseUrl: string;
  private readonly transport: C6Transport;
  private readonly timeoutMs: number;
  private readonly now: () => number;
  private session?: { token: string; expiresAt: number };
  private login?: Promise<string>;

  constructor(private readonly options: C6ClientOptions) {
    let base: URL;
    try {
      base = new URL(options.baseUrl);
    } catch {
      throw new C6ConfigError("Base do C6 inválida.");
    }
    if (base.protocol !== "https:") throw new C6ConfigError("Base do C6 sem https.");
    this.baseUrl = options.baseUrl.replace(/\/+$/, "");
    this.transport = options.transport ?? unavailableC6Transport;
    this.timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
    this.now = options.now ?? Date.now;
  }

  /** Garante sessão antes de um movimento: login que falha acontece com nada enviado. */
  async authenticate(): Promise<string> {
    if (this.session && this.now() < this.session.expiresAt) return this.session.token;
    this.login ??= this.signIn().finally(() => {
      this.login = undefined;
    });
    return await this.login;
  }

  /** Leitura: segura de repetir, e uma sessão recusada é refeita uma vez. */
  async read(path: string): Promise<JsonObject> {
    let outcome = await this.call("GET", path, await this.authenticate());
    if (outcome.kind === "rejected" && outcome.httpStatus === 401) {
      outcome = await this.call("GET", path, await this.authenticate());
    }
    if (outcome.kind === "ok") return outcome.body ?? {};
    if (outcome.kind === "rejected") throw new C6RejectedError(outcome.httpStatus, outcome.message);
    throw new BankingUnavailableError(`C6 sem resposta firme na leitura (${outcome.reason}).`);
  }

  /** Leitura que trata a recusa como resposta, para quem decide por ela (por exemplo, 404). */
  async probe(path: string): Promise<C6Outcome> {
    return await this.call("GET", path, await this.authenticate());
  }

  /** Escrita: exatamente um envio, sem repetição em nenhum caso. */
  async write(
    method: "POST" | "PUT" | "PATCH" | "DELETE",
    path: string,
    body?: JsonObject,
  ): Promise<C6Outcome> {
    return await this.call(method, path, await this.authenticate(), body);
  }

  private async signIn(): Promise<string> {
    const { clientId, clientSecret } = await this.credentials();
    const outcome = await this.call("POST", AUTH_PATH, undefined, undefined, {
      contentType: "application/x-www-form-urlencoded",
      raw: new URLSearchParams({
        client_id: clientId,
        client_secret: clientSecret,
        grant_type: "client_credentials",
      }).toString(),
    });
    if (outcome.kind === "rejected") throw new C6RejectedError(outcome.httpStatus);
    if (outcome.kind === "uncertain") {
      throw new BankingUnavailableError(`Login do C6 sem resposta (${outcome.reason}).`);
    }
    const token = textAt(outcome.body?.access_token);
    const lifetime = outcome.body?.expires_in;
    if (!token || typeof lifetime !== "number" || !(lifetime > 0)) {
      throw new C6ResponseError("Login do C6 sem access_token ou expires_in.");
    }
    this.session = { token, expiresAt: this.now() + lifetime * 1000 - TOKEN_MARGIN_MS };
    return token;
  }

  private async call(
    method: C6TransportRequest["method"],
    path: string,
    token: string | undefined,
    body?: JsonObject,
    form?: { contentType: string; raw: string },
  ): Promise<C6Outcome> {
    const sent = await this.sendOnce({
      method,
      path,
      headers: {
        Accept: "application/json",
        ...(form
          ? { "Content-Type": form.contentType }
          : body
            ? { "Content-Type": "application/json" }
            : {}),
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
      },
      ...(form ? { body: form.raw } : body ? { body: JSON.stringify(body) } : {}),
    });
    if (sent.kind === "uncertain") return sent;
    if (sent.response.status === 401) this.session = undefined;
    return classify(sent.response);
  }

  credentials(): Promise<C6Credentials> {
    return this.options.credentials();
  }

  /**
   * Um único envio, sem repetição. Timeout ou falha depois do envio viram "incerto": o efeito pode
   * existir. Falta de transporte não é incerteza, pois nada saiu: o erro sobe.
   */
  async sendOnce(request: Omit<C6TransportRequest, "signal">): Promise<C6SendOutcome> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);
    try {
      const response = await this.transport.send({ ...request, signal: controller.signal });
      return { kind: "response", response };
    } catch (error) {
      if (error instanceof C6TransportUnavailableError) throw error;
      return {
        kind: "uncertain",
        reason: controller.signal.aborted ? "TIMEOUT" : "CONNECTION_LOST",
      };
    } finally {
      clearTimeout(timer);
    }
  }
}
