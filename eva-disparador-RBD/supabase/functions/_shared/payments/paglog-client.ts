import {
  BankingError,
  BankingUnavailableError,
  type BankingUncertainReason,
} from "./banking-provider.ts";

// Transporte da Paglog: login, envelope { status, result } e classificação da resposta.
// Fonte: coleção Postman pública. A base da coleção está errada; a certa vem de PAGLOG_BASE_URL.
//
// Este arquivo nunca repete um pedido com efeito e nunca escreve em log. Mensagem de erro não leva
// URL, corpo, senha, token, documento nem chave Pix: a consulta de pagador tem o CPF na URL.

const TOKEN_LIFETIME_MS = 30 * 60 * 1000;
const TOKEN_MARGIN_MS = 60 * 1000;
const DEFAULT_TIMEOUT_MS = 15_000;

/** A doc só mostra 400 e 404; os demais são recusa de autenticação ou de validação. */
const FIRM_REFUSALS = new Set([400, 401, 403, 404, 422]);

export type JsonObject = Record<string, unknown>;

export interface PaglogCredentials {
  email: string;
  password: string;
}

export interface PaglogClientOptions {
  baseUrl: string;
  /** Lida na hora do login, do cofre. O cliente não guarda a senha. */
  credentials: () => Promise<PaglogCredentials>;
  fetcher?: typeof fetch;
  now?: () => number;
  timeoutMs?: number;
}

export type PaglogOutcome =
  | { kind: "ok"; result: JsonObject }
  | { kind: "rejected"; httpStatus: number; message?: string }
  | { kind: "uncertain"; reason: BankingUncertainReason };

/** A Paglog recusou de forma firme. */
export class PaglogRejectedError extends BankingError {
  constructor(
    readonly httpStatus: number,
    readonly providerMessage?: string,
  ) {
    super(`Paglog recusou o pedido (HTTP ${httpStatus}).`);
  }
}

/** Pedido enviado sem resposta firme: o efeito pode existir. Não repita; reconcilie. */
export class PaglogOutcomeUnknownError extends BankingError {
  constructor(
    readonly operation: string,
    readonly reason: BankingUncertainReason,
  ) {
    super(`Resultado incerto em ${operation} (${reason}).`);
  }
}

/** Resposta legível, mas fora do que a documentação prova. Nada é presumido. */
export class PaglogResponseError extends BankingError {}

/** Ambiente sem base configurada ou inválida. Não existe base padrão, de propósito. */
export class PaglogConfigError extends BankingError {}

export function paglogBaseUrlFromEnv(read: (name: string) => string | undefined): string {
  const value = read("PAGLOG_BASE_URL")?.trim();
  if (!value) throw new PaglogConfigError("PAGLOG_BASE_URL não configurada.");
  return value;
}

const isObject = (value: unknown): value is JsonObject =>
  typeof value === "object" && value !== null && !Array.isArray(value);

export const objectAt = (value: unknown): JsonObject | undefined =>
  isObject(value) ? value : undefined;

export const textAt = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

const hex = (buffer: ArrayBuffer) =>
  Array.from(new Uint8Array(buffer), (byte) => byte.toString(16).padStart(2, "0")).join("");

export const sha256Hex = async (text: string): Promise<string> =>
  hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));

/**
 * Nossa referência no `description` da Paglog, única substituta de idempotência e de busca. É um
 * hash curto porque a doc mostra descrição cortada em 31 caracteres nos recebíveis: ela vai sempre
 * no início e não expõe a chave. A mesma chave gera a mesma referência.
 */
export const paglogReference = async (idempotencyKey: string): Promise<string> =>
  `EVA-${(await sha256Hex(idempotencyKey)).slice(0, 20)}`;

export const paglogDescription = (reference: string, description?: string): string =>
  description?.trim() ? `${reference} ${description.trim()}` : reference;

/** A mensagem do provedor pode ecoar o pedido: sai sem e-mail, documento, chave ou token. */
export const redactProviderMessage = (message: string): string =>
  message
    .replace(/eyJ[\w-]+\.[\w-]+\.[\w-]+/g, "[token]")
    .replace(/[\w.+-]+@[\w.-]+/g, "[email]")
    .replace(/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi, "[id]")
    .replace(/\+?\d[\d.\-/ ]{6,}\d/g, "[numero]")
    .slice(0, 200);

function classify(httpStatus: number, text: string): PaglogOutcome {
  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    return { kind: "uncertain", reason: "UNREADABLE_RESPONSE" };
  }

  const status = objectAt(objectAt(body)?.status);
  const result = objectAt(objectAt(body)?.result);
  const code = status?.code;
  const description = status?.description;
  const httpOk = httpStatus >= 200 && httpStatus < 300;

  if (httpOk && code === 200 && description === "SUCCESS" && result) {
    return { kind: "ok", result };
  }
  if (
    description === "ERROR" &&
    typeof code === "number" &&
    FIRM_REFUSALS.has(code) &&
    (httpOk || httpStatus === code)
  ) {
    const message = textAt(result?.message);
    return {
      kind: "rejected",
      httpStatus: code,
      ...(message ? { message: redactProviderMessage(message) } : {}),
    };
  }
  return { kind: "uncertain", reason: "UNREADABLE_RESPONSE" };
}

export class PaglogClient {
  private readonly baseUrl: string;
  private readonly fetcher: typeof fetch;
  private readonly now: () => number;
  private readonly timeoutMs: number;
  private session?: { token: string; expiresAt: number };
  private login?: Promise<string>;

  constructor(private readonly options: PaglogClientOptions) {
    let base: URL;
    try {
      base = new URL(options.baseUrl);
    } catch {
      throw new PaglogConfigError("Base da Paglog inválida.");
    }
    if (base.protocol !== "https:") throw new PaglogConfigError("Base da Paglog sem https.");
    this.baseUrl = options.baseUrl.replace(/\/+$/, "");
    this.fetcher = options.fetcher ?? ((input, init) => fetch(input, init));
    this.now = options.now ?? Date.now;
    this.timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  }

  /** Garante sessão antes de um movimento: login que falha acontece com nada enviado. */
  async authenticate(): Promise<string> {
    if (this.session && this.now() < this.session.expiresAt) return this.session.token;
    this.login ??= this.signIn().finally(() => {
      this.login = undefined;
    });
    return await this.login;
  }

  /** Leitura: segura de repetir, e uma sessão vencida é refeita uma vez. */
  async read(path: string): Promise<JsonObject> {
    let outcome = await this.send("GET", path, await this.authenticate());
    if (outcome.kind === "rejected" && outcome.httpStatus === 401) {
      outcome = await this.send("GET", path, await this.authenticate());
    }
    if (outcome.kind === "ok") return outcome.result;
    if (outcome.kind === "rejected") {
      throw new PaglogRejectedError(outcome.httpStatus, outcome.message);
    }
    throw new BankingUnavailableError(`Paglog sem resposta firme na leitura (${outcome.reason}).`);
  }

  /** Leitura que trata a recusa como resposta, para quem precisa decidir por ela. */
  async probe(path: string): Promise<PaglogOutcome> {
    return await this.send("GET", path, await this.authenticate());
  }

  /** Escrita: exatamente um envio, sem repetição em nenhum caso. */
  async write(path: string, body: JsonObject): Promise<PaglogOutcome> {
    return await this.send("POST", path, await this.authenticate(), body);
  }

  private async signIn(): Promise<string> {
    const { email, password } = await this.options.credentials();
    const outcome = await this.send("POST", "/user/login", undefined, { email, password });
    if (outcome.kind === "rejected") throw new PaglogRejectedError(outcome.httpStatus);
    if (outcome.kind === "uncertain") {
      throw new BankingUnavailableError(`Login da Paglog sem resposta (${outcome.reason}).`);
    }
    const token = textAt(outcome.result.token);
    if (!token) throw new PaglogResponseError("Login da Paglog sem token.");
    this.session = { token, expiresAt: this.now() + TOKEN_LIFETIME_MS - TOKEN_MARGIN_MS };
    return token;
  }

  private async send(
    method: "GET" | "POST",
    path: string,
    token: string | undefined,
    body?: JsonObject,
  ): Promise<PaglogOutcome> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);
    let httpStatus: number;
    let text: string;
    try {
      const response = await this.fetcher(`${this.baseUrl}${path}`, {
        method,
        headers: {
          "Content-Type": "application/json",
          ...(token ? { "X-API-Key": token } : {}),
        },
        ...(body ? { body: JSON.stringify(body) } : {}),
        // Seguir redirect reenviaria o POST e a chave para outro destino.
        redirect: "error",
        signal: controller.signal,
      });
      httpStatus = response.status;
      text = await response.text();
    } catch {
      const reason = controller.signal.aborted ? "TIMEOUT" : "CONNECTION_LOST";
      return { kind: "uncertain", reason };
    } finally {
      clearTimeout(timer);
    }
    if (httpStatus === 401) this.session = undefined;
    return classify(httpStatus, text);
  }
}
