import {
  BankingError,
  BankingUnavailableError,
  type BankingConnection,
  type BankingUncertainReason,
} from "./banking-provider.ts";
import { type JsonObject, objectAt, redactProviderMessage, textAt } from "./paglog-client.ts";
import {
  createStarkSigner,
  type StarkSigner,
  starkPublicKeyFromPem,
  verifyStarkDigest,
} from "./stark-ecdsa.ts";

// Transporte da Stark Bank: assinatura de cada pedido e classificação da resposta.
// Fonte: https://docs.starkbank.com/api e o SDK oficial (github.com/starkbank/sdk-node).
//
// - Autenticação: Access-Id, Access-Time e Access-Signature, sobre "id:tempo:corpo". GET e DELETE
//   assinam corpo vazio.
// - A doc só dá sentido a 200, 400 (`errors`) e 500. O SDK trata 404 de leitura como erro de pedido.
//   Numa escrita, tudo que não for 200 ou 400 é incerteza: 500 não prova que nada foi criado.
//
// Este arquivo nunca repete um pedido com efeito e nunca escreve em log. Mensagem de erro não leva
// URL, corpo, chave privada, assinatura, documento nem chave Pix: a consulta DICT tem a chave na URL.

const DEFAULT_TIMEOUT_MS = 15_000;

/** Bases da doc, por ambiente. Fixas: não há o que configurar. */
const BASE_URLS: Readonly<Record<BankingConnection["environment"], string>> = {
  sandbox: "https://sandbox.api.starkbank.com/v2",
  production: "https://api.starkbank.com/v2",
};

/** Os dois formatos de `Access-Id` que falam por um workspace. */
const ACCESS_ID = /^(project\/\d+|organization\/\d+\/workspace\/\d+)$/;
const ERROR_CODE = /^[A-Za-z0-9_]{1,80}$/;

export interface StarkCredentials {
  accessId: string;
  privateKey: string;
}

export interface StarkClientOptions {
  environment: BankingConnection["environment"];
  /** Lida do cofre uma vez, no primeiro pedido. A chave fica só dentro do assinador. */
  credentials: () => Promise<StarkCredentials>;
  fetcher?: typeof fetch;
  now?: () => number;
  timeoutMs?: number;
}

export type StarkOutcome =
  | { kind: "ok"; result: JsonObject }
  | { kind: "rejected"; httpStatus: number; codes: string[]; message?: string }
  | { kind: "uncertain"; reason: BankingUncertainReason };

/** A Stark recusou de forma firme: nada foi criado. */
export class StarkRejectedError extends BankingError {
  constructor(
    readonly httpStatus: number,
    readonly codes: readonly string[] = [],
    readonly providerMessage?: string,
  ) {
    super(`Stark recusou o pedido (HTTP ${httpStatus}).`);
  }
}

/** Pedido enviado sem resposta firme: o efeito pode existir. Não repita; reconcilie. */
export class StarkOutcomeUnknownError extends BankingError {
  constructor(
    readonly operation: string,
    readonly reason: BankingUncertainReason,
  ) {
    super(`Resultado incerto em ${operation} (${reason}).`);
  }
}

/** Resposta legível, mas fora do que a documentação prova. Nada é presumido. */
export class StarkResponseError extends BankingError {}

/** Credencial ausente ou fora do formato. Nada foi enviado. */
export class StarkConfigError extends BankingError {}

/** Sem a chave pública não dá para dizer nada da assinatura: o evento espera. */
export class StarkPublicKeyUnavailableError extends BankingError {
  override readonly retryable = true;
}

/** Referência da EVA na Stark: não expõe a chave, é url-safe e já vem em minúsculas, como as tags. */
export const starkReference = async (idempotencyKey: string): Promise<string> => {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(idempotencyKey));
  const hex = Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0"));
  return `eva-${hex.join("").slice(0, 32)}`;
};

function refusal(httpStatus: number, body: JsonObject | undefined): StarkOutcome {
  const errors = Array.isArray(body?.errors) ? body.errors.map(objectAt) : [];
  const codes = errors
    .map((error) => textAt(error?.code))
    .filter((code): code is string => code !== undefined && ERROR_CODE.test(code));
  const message = textAt(errors[0]?.message);
  return {
    kind: "rejected",
    httpStatus,
    codes,
    ...(message ? { message: redactProviderMessage(message) } : {}),
  };
}

function classify(method: string, httpStatus: number, text: string): StarkOutcome {
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    parsed = undefined;
  }
  const body = objectAt(parsed);
  if (httpStatus >= 200 && httpStatus < 300) {
    return body
      ? { kind: "ok", result: body }
      : { kind: "uncertain", reason: "UNREADABLE_RESPONSE" };
  }
  if (httpStatus === 400 && Array.isArray(body?.errors)) return refusal(httpStatus, body);
  if (httpStatus === 404 && method === "GET") return refusal(httpStatus, body);
  return { kind: "uncertain", reason: "UNREADABLE_RESPONSE" };
}

function parseCredentials({ accessId, privateKey }: StarkCredentials) {
  if (!ACCESS_ID.test(accessId)) throw new StarkConfigError("Access-Id da Stark inválido.");
  return { accessId, sign: createStarkSigner(privateKey) };
}

export class StarkClient {
  readonly environment: BankingConnection["environment"];
  private readonly baseUrl: string;
  private readonly fetcher: typeof fetch;
  private readonly now: () => number;
  private readonly timeoutMs: number;
  private readonly credentials: () => Promise<StarkCredentials>;
  #identity?: Promise<{ accessId: string; sign: StarkSigner }>;

  constructor(options: StarkClientOptions) {
    this.environment = options.environment;
    this.baseUrl = BASE_URLS[options.environment];
    if (!this.baseUrl) throw new StarkConfigError("Ambiente da Stark inválido.");
    this.credentials = options.credentials;
    this.fetcher = options.fetcher ?? ((input, init) => fetch(input, init));
    this.now = options.now ?? Date.now;
    this.timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  }

  /** Link público de um recurso, como o PDF do boleto. */
  publicUrl(path: string): string {
    return `${this.baseUrl}${path}`;
  }

  /** Carrega a chave antes de um movimento: credencial ruim falha com nada enviado. */
  async authenticate(): Promise<void> {
    await this.identity();
  }

  /** Leitura: segura de repetir. */
  async read(path: string): Promise<JsonObject> {
    const outcome = await this.probe(path);
    if (outcome.kind === "ok") return outcome.result;
    if (outcome.kind === "rejected") {
      throw new StarkRejectedError(outcome.httpStatus, outcome.codes, outcome.message);
    }
    throw new BankingUnavailableError(`Stark sem resposta firme na leitura (${outcome.reason}).`);
  }

  /** Leitura que trata a recusa como resposta, para quem precisa decidir por ela. */
  async probe(path: string): Promise<StarkOutcome> {
    return await this.send("GET", path);
  }

  /** Escrita: exatamente um envio, sem repetição em nenhum caso. */
  async write(
    method: "POST" | "PATCH" | "DELETE",
    path: string,
    body?: JsonObject,
  ): Promise<StarkOutcome> {
    return await this.send(method, path, body);
  }

  private identity() {
    this.#identity ??= this.credentials()
      .then(parseCredentials)
      .catch((error: unknown) => {
        this.#identity = undefined;
        throw error;
      });
    return this.#identity;
  }

  private async send(method: string, path: string, body?: JsonObject): Promise<StarkOutcome> {
    const { accessId, sign } = await this.identity();
    const payload = body ? JSON.stringify(body) : "";
    const accessTime = Math.floor(this.now() / 1000).toString();
    const signature = sign(`${accessId}:${accessTime}:${payload}`);

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);
    let httpStatus: number;
    let text: string;
    try {
      const response = await this.fetcher(`${this.baseUrl}${path}`, {
        method,
        headers: {
          "Access-Id": accessId,
          "Access-Time": accessTime,
          "Access-Signature": signature,
          "Accept-Language": "pt-BR",
          "Content-Type": "application/json",
        },
        ...(body ? { body: payload } : {}),
        // Seguir redirect reenviaria o pedido assinado para outro destino.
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
    return classify(method, httpStatus, text);
  }
}

export interface StarkPublicKeySource {
  /** `refresh` ignora a chave em memória. */
  current(refresh?: boolean): Promise<Uint8Array>;
}

/**
 * Chave pública vigente, a mais recente de GET /public-key, sem credencial: o `PublicUser` do SDK
 * oficial faz a mesma leitura sem assinar. O ambiente vem de quem cria, nunca do evento: chave do
 * sandbox não pode validar evento de produção.
 */
export function starkPublicKeys(options: {
  environment: BankingConnection["environment"];
  fetcher?: typeof fetch;
  timeoutMs?: number;
}): StarkPublicKeySource {
  const fetcher = options.fetcher ?? ((input, init) => fetch(input, init));
  const base = BASE_URLS[options.environment];
  let cached: Uint8Array | undefined;

  const load = async (): Promise<Uint8Array> => {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), options.timeoutMs ?? DEFAULT_TIMEOUT_MS);
    try {
      const response = await fetcher(`${base}/public-key?limit=1`, {
        method: "GET",
        redirect: "error",
        signal: controller.signal,
      });
      const keys = objectAt(await response.json())?.publicKeys;
      const content = Array.isArray(keys) ? textAt(objectAt(keys[0])?.content) : undefined;
      if (!response.ok || !content) throw new Error("public_key_missing");
      return starkPublicKeyFromPem(content);
    } catch {
      throw new StarkPublicKeyUnavailableError("Chave pública da Stark indisponível.");
    } finally {
      clearTimeout(timer);
    }
  };

  return {
    async current(refresh = false) {
      if (!cached || refresh) cached = await load();
      return cached;
    },
  };
}

/** Como o SDK: confere com a chave em memória e, se falhar, com a vigente agora. */
export async function verifyStarkSignature(
  content: Uint8Array,
  signature: string,
  keys: StarkPublicKeySource,
): Promise<boolean> {
  if (verifyStarkDigest(content, signature, await keys.current())) return true;
  return verifyStarkDigest(content, signature, await keys.current(true));
}
