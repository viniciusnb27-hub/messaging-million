import { createHmac, randomUUID } from "node:crypto";
import { FakeMobiMedicalProvider } from "./fake-mobimedical.js";
import type {
  BeneficiaryInput,
  ExternalBeneficiary,
  TelemedicineProvider,
  VerifiedTelemedicineEvent,
} from "./telemedicine-provider.js";

/**
 * Vidas da telemedicina pela EVA (frente L26).
 *
 * A EVA ativa e inativa as vidas na LSX e fatura a empresa como pós-paga. O
 * Super Gestor só avisa, pela chamada servidor a servidor
 * `POST /functions/v1/super-gestor-telemedicine-lives` (contrato em
 * C:/Users/user/ec/tools/super-gestor-eva-bridge.md, seção 4).
 *
 * O `integration-worker` (Deno) faz o mesmo em
 * `supabase/functions/integration-worker/telemedicine-eva.ts`, lendo a fila
 * `telemedicine_life_jobs`; este módulo é o contrato em TypeScript.
 *
 * O provider fica preso a uma empresa (`organizationId` + `tenantSlug`): uma
 * instância nunca mexe nas vidas de outra empresa.
 */
export const EVA_LIVES_PATH = "/functions/v1/super-gestor-telemedicine-lives";
export const EVA_LIVES_SECRET_ENV = "YATTA_SG_LIVES_HMAC_SECRET";
export const EVA_LIVES_BATCH_LIMIT = 100;
export const EVA_LIVES_BODY_LIMIT_BYTES = 16 * 1024;

const LIFE_ID = /^[A-Za-z0-9:._-]{1,100}$/;
const REQUEST_ID = /^[A-Za-z0-9:._-]{8,200}$/;
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/** Id estável da vida na EVA: sem CPF nem nome. */
export function externalLifeIdFor(subscriptionMemberId: string): string {
  const id = `sg-member:${subscriptionMemberId}`;
  if (!LIFE_ID.test(id)) throw new Error("Beneficiário inválido para a EVA.");
  return id;
}

export type EvaLifeOperation =
  | {
      external_life_id: string;
      action: "ACTIVATE";
      role: "HOLDER" | "DEPENDENT";
      holder_external_life_id?: string;
      cpf?: string;
    }
  | { external_life_id: string; action: "INACTIVATE" };

export type EvaLifeResultCode =
  "ACTIVATED" | "ACTIVATED_NO_CPF" | "CPF_ADDED" | "INACTIVATED" | "UNCHANGED" | "REFUSED";

export interface EvaLifeResult {
  externalLifeId: string;
  result: EvaLifeResultCode;
  status?: string;
  code?: string;
  message?: string;
}

export interface EvaLifeStatus {
  externalLifeId: string;
  role: "HOLDER" | "DEPENDENT";
  holderExternalLifeId: string | null;
  status: string;
  hasCpf: boolean;
  cpfMasked?: string | null;
  clinicalAccess?: string;
}

/**
 * Ordem do contrato: ativação com o titular antes dos dependentes;
 * inativação com os dependentes antes do titular. Inativações vão antes das
 * ativações. A ordem original se mantém dentro de cada grupo.
 */
export function orderLifeOperations(
  operations: EvaLifeOperation[],
  roles: ReadonlyMap<string, "HOLDER" | "DEPENDENT"> = new Map(),
): EvaLifeOperation[] {
  const rank = (operation: EvaLifeOperation) => {
    if (operation.action === "INACTIVATE") {
      // A inativação não leva o papel no corpo: vem de roles.
      return roles.get(operation.external_life_id) === "HOLDER" ? 1 : 0;
    }
    return operation.role === "HOLDER" ? 2 : 3;
  };
  return operations
    .map((operation, index) => ({ operation, index }))
    .sort((a, b) => rank(a.operation) - rank(b.operation) || a.index - b.index)
    .map((item) => item.operation);
}

export function chunkLifeOperations(
  operations: EvaLifeOperation[],
  limit = EVA_LIVES_BATCH_LIMIT,
): EvaLifeOperation[][] {
  const size = Math.min(Math.max(1, limit), EVA_LIVES_BATCH_LIMIT);
  const chunks: EvaLifeOperation[][] = [];
  for (let index = 0; index < operations.length; index += size) {
    chunks.push(operations.slice(index, index + size));
  }
  return chunks;
}

/** Status de telemedicine_enrollments (tela da L7) depois do resultado. */
export function enrollmentStatusFor(
  operation: EvaLifeOperation,
  result: EvaLifeResult | undefined,
  inactiveStatus: "SUSPENDED" | "CANCELLED" = "CANCELLED",
): ExternalBeneficiary["status"] {
  if (!result) return "ERROR";
  if (operation.action === "ACTIVATE") {
    return ["ACTIVATED", "ACTIVATED_NO_CPF", "CPF_ADDED", "UNCHANGED"].includes(result.result)
      ? "ACTIVE"
      : "ERROR";
  }
  if (result.result === "INACTIVATED" || result.result === "UNCHANGED") return inactiveStatus;
  if (result.result === "REFUSED" && result.code === "life_not_found") return inactiveStatus;
  return "ERROR";
}

export function signEvaLivesRequest(input: {
  secret: string;
  rawBody: string;
  nowMs?: number;
  nonce?: string;
  path?: string;
}): { timestamp: string; nonce: string; signature: string } {
  const timestamp = String(Math.floor((input.nowMs ?? Date.now()) / 1000));
  const nonce = input.nonce ?? randomUUID();
  const canonical = ["POST", input.path ?? EVA_LIVES_PATH, timestamp, nonce, input.rawBody].join(
    "\n",
  );
  const signature = createHmac("sha256", input.secret.trim()).update(canonical).digest("hex");
  return { timestamp, nonce, signature };
}

export class EvaLivesError extends Error {
  readonly code: string;
  readonly retryable: boolean;
  readonly httpStatus: number | null;

  constructor(message: string, code: string, retryable: boolean, httpStatus: number | null) {
    super(message);
    this.name = "EvaLivesError";
    this.code = code;
    this.retryable = retryable;
    this.httpStatus = httpStatus;
  }
}

export interface EvaTelemedicineConfig {
  /** Endereço completo, terminando em /functions/v1/super-gestor-telemedicine-lives. */
  endpoint: string;
  /** YATTA_SG_LIVES_HMAC_SECRET (32 bytes ou mais). */
  secret: string;
  /** Chave anon da EVA (o gateway confere o JWT). */
  anonKey: string;
  tenantSlug: string;
  organizationId: string;
}

export function validateEvaTelemedicineConfig(config: EvaTelemedicineConfig): void {
  let url: URL;
  try {
    url = new URL(config.endpoint);
  } catch {
    throw new Error("Endereço da EVA inválido.");
  }
  const local = url.hostname === "localhost" || url.hostname === "127.0.0.1";
  if (url.protocol !== "https:" && !(local && url.protocol === "http:")) {
    throw new Error("O endereço da EVA precisa ser https.");
  }
  if (url.pathname !== EVA_LIVES_PATH || url.search || url.hash) {
    throw new Error(`O endereço da EVA precisa terminar em ${EVA_LIVES_PATH}.`);
  }
  if (new TextEncoder().encode(config.secret.trim()).byteLength < 32) {
    throw new Error(`${EVA_LIVES_SECRET_ENV} ausente ou com menos de 32 bytes.`);
  }
  if (!config.anonKey.trim()) throw new Error("Chave anon da EVA ausente.");
  if (!SLUG.test(config.tenantSlug) || config.tenantSlug.length > 64) {
    throw new Error("Tenant inválido.");
  }
  if (!UUID.test(config.organizationId)) throw new Error("Empresa inválida.");
}

type FetchLike = (url: string, init: RequestInit) => Promise<Response>;

/** Chamada assinada, presa a uma empresa. */
export class EvaTelemedicineLivesClient {
  private readonly fetchImpl: FetchLike;
  private readonly now: () => number;

  constructor(
    private readonly config: EvaTelemedicineConfig,
    options: { fetchImpl?: FetchLike; nowMs?: () => number } = {},
  ) {
    validateEvaTelemedicineConfig(config);
    this.fetchImpl = options.fetchImpl ?? ((url, init) => fetch(url, init));
    this.now = options.nowMs ?? (() => Date.now());
  }

  /**
   * APPLY em lotes de até 100, na ordem do contrato. roles diz quem é titular
   * nas inativações (o corpo da inativação não leva o papel).
   */
  async apply(
    operations: EvaLifeOperation[],
    options: { requestId?: string; roles?: ReadonlyMap<string, "HOLDER" | "DEPENDENT"> } = {},
  ): Promise<EvaLifeResult[]> {
    const requestId = options.requestId;
    const results: EvaLifeResult[] = [];
    const chunks = chunkLifeOperations(orderLifeOperations(operations, options.roles));
    for (const [index, lives] of chunks.entries()) {
      const id = requestId ? `${requestId}:${index}` : undefined;
      const body = await this.call({
        operation: "APPLY",
        ...(id && REQUEST_ID.test(id) ? { request_id: id } : {}),
        lives,
      });
      results.push(...((Array.isArray(body.results) ? body.results : []) as EvaLifeResult[]));
    }
    return results;
  }

  async status(): Promise<{ open: boolean; lives: EvaLifeStatus[] }> {
    const body = await this.call({ operation: "STATUS" });
    return {
      open: body.open === true,
      lives: (Array.isArray(body.lives) ? body.lives : []) as EvaLifeStatus[],
    };
  }

  private async call(payload: Record<string, unknown>): Promise<Record<string, unknown>> {
    const rawBody = JSON.stringify({
      tenant_slug: this.config.tenantSlug,
      organization_id: this.config.organizationId.toLowerCase(),
      ...payload,
    });
    if (new TextEncoder().encode(rawBody).byteLength > EVA_LIVES_BODY_LIMIT_BYTES) {
      throw new EvaLivesError("Corpo acima de 16 KB.", "payload_too_large", false, null);
    }
    const signed = signEvaLivesRequest({
      secret: this.config.secret,
      rawBody,
      nowMs: this.now(),
    });
    let response: Response;
    try {
      response = await this.fetchImpl(this.config.endpoint, {
        method: "POST",
        headers: {
          apikey: this.config.anonKey,
          authorization: `Bearer ${this.config.anonKey}`,
          "content-type": "application/json",
          "x-yatta-timestamp": signed.timestamp,
          "x-yatta-nonce": signed.nonce,
          "x-yatta-signature": signed.signature,
        },
        body: rawBody,
      });
    } catch {
      throw new EvaLivesError("A EVA não respondeu.", "network_error", true, null);
    }
    let body: Record<string, unknown> = {};
    try {
      const parsed = (await response.json()) as unknown;
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        body = parsed as Record<string, unknown>;
      }
    } catch {
      body = {};
    }
    if (!response.ok || body.ok !== true) {
      const code = typeof body.code === "string" ? body.code : `http_${response.status}`;
      throw new EvaLivesError(
        typeof body.message === "string" ? body.message : "A EVA recusou a chamada.",
        code,
        body.retryable === true || response.status >= 500 || code === "replayed_request",
        response.status,
      );
    }
    return body;
  }
}

/**
 * Provider da EVA no formato do TelemedicineProvider.
 *
 * provisionBeneficiary espera em `metadata`:
 *   - subscriptionMemberId (ou externalLifeId);
 *   - role: HOLDER ou DEPENDENT (padrão DEPENDENT);
 *   - holderExternalLifeId, para dependente.
 * `cpfToken` é o CPF já lido (só em memória). Titular sem CPF é recusado pela
 * EVA; dependente sem CPF (criança) entra sem acesso próprio.
 */
export class EvaTelemedicineProvider implements TelemedicineProvider {
  readonly providerName = "EVA";
  private readonly client: EvaTelemedicineLivesClient;

  constructor(
    config: EvaTelemedicineConfig,
    options: { fetchImpl?: FetchLike; nowMs?: () => number } = {},
  ) {
    this.client = new EvaTelemedicineLivesClient(config, options);
  }

  get lives(): EvaTelemedicineLivesClient {
    return this.client;
  }

  async provisionBeneficiary(input: BeneficiaryInput): Promise<ExternalBeneficiary> {
    const metadata = input.metadata ?? {};
    const externalId =
      metadata.externalLifeId ??
      (metadata.subscriptionMemberId ? externalLifeIdFor(metadata.subscriptionMemberId) : "");
    if (!LIFE_ID.test(externalId)) throw new Error("Vida sem id para a EVA.");
    const role = metadata.role === "HOLDER" ? "HOLDER" : "DEPENDENT";
    const operation: EvaLifeOperation = {
      external_life_id: externalId,
      action: "ACTIVATE",
      role,
      ...(role === "DEPENDENT" && metadata.holderExternalLifeId
        ? { holder_external_life_id: metadata.holderExternalLifeId }
        : {}),
      ...(input.cpfToken ? { cpf: input.cpfToken } : {}),
    };
    return this.single(operation, input.idempotencyKey);
  }

  /** Atualizar = mandar o CPF que faltava (criança que ganhou CPF). */
  async updateBeneficiary(
    externalId: string,
    input: Partial<BeneficiaryInput>,
  ): Promise<ExternalBeneficiary> {
    if (!input.cpfToken) return this.getBeneficiaryStatus(externalId);
    const current = await this.findLife(externalId);
    return this.single({
      external_life_id: externalId,
      action: "ACTIVATE",
      role: current.role,
      ...(current.role === "DEPENDENT" && current.holderExternalLifeId
        ? { holder_external_life_id: current.holderExternalLifeId }
        : {}),
      cpf: input.cpfToken,
    });
  }

  async suspendBeneficiary(externalId: string): Promise<ExternalBeneficiary> {
    return this.single(
      { external_life_id: externalId, action: "INACTIVATE" },
      undefined,
      "SUSPENDED",
    );
  }

  async cancelBeneficiary(externalId: string): Promise<ExternalBeneficiary> {
    return this.single(
      { external_life_id: externalId, action: "INACTIVATE" },
      undefined,
      "CANCELLED",
    );
  }

  async reactivateBeneficiary(): Promise<ExternalBeneficiary> {
    // A EVA exige o papel e, para o titular, o CPF: reative com provisionBeneficiary.
    throw new Error("Para reativar na EVA, use provisionBeneficiary com o CPF.");
  }

  async getBeneficiaryStatus(externalId: string): Promise<ExternalBeneficiary> {
    const life = await this.findLife(externalId);
    return { externalId, status: life.status === "ACTIVE" ? "ACTIVE" : "CANCELLED" };
  }

  async resendFirstAccess(): Promise<{ delivered: boolean }> {
    // A EVA não manda link: a pessoa entra no portal do paciente com o CPF.
    return { delivered: false };
  }

  async verifyWebhook(): Promise<VerifiedTelemedicineEvent> {
    throw new Error("A EVA não envia webhook de vidas; use a consulta STATUS.");
  }

  private async findLife(externalId: string): Promise<EvaLifeStatus> {
    const { lives } = await this.client.status();
    const life = lives.find((item) => item.externalLifeId === externalId);
    if (!life) throw new Error("Vida não encontrada na EVA.");
    return life;
  }

  private async single(
    operation: EvaLifeOperation,
    requestId?: string,
    inactiveStatus: "SUSPENDED" | "CANCELLED" = "CANCELLED",
  ): Promise<ExternalBeneficiary> {
    const id = requestId && REQUEST_ID.test(requestId) ? requestId : undefined;
    const [result] = await this.client.apply([operation], { requestId: id });
    const status = enrollmentStatusFor(operation, result, inactiveStatus);
    return {
      externalId: operation.external_life_id,
      status,
      ...(status === "ERROR" ? { errorCode: result?.code ?? "missing_result" } : {}),
    };
  }
}

export type TelemedicineMode = "live" | "off";

/**
 * Liga a EVA com EVA_TELEMEDICINE_MODE=live ou MOBIMEDICAL_MODE=live.
 * EVA_TELEMEDICINE_MODE=off desliga mesmo com MOBIMEDICAL_MODE=live.
 */
export function resolveTelemedicineMode(env: Record<string, string | undefined>): TelemedicineMode {
  const explicit = env.EVA_TELEMEDICINE_MODE?.trim().toLowerCase() ?? "";
  const legacy = env.MOBIMEDICAL_MODE?.trim().toLowerCase() ?? "";
  if (explicit === "off") return "off";
  return explicit === "live" || legacy === "live" ? "live" : "off";
}

/** Modo desligado: fornecedor de mentira (nada sai). Live: a EVA, presa à empresa. */
export function createTelemedicineProvider(
  env: Record<string, string | undefined>,
  company: { tenantSlug: string; organizationId: string },
  options: { fetchImpl?: FetchLike; nowMs?: () => number } = {},
): TelemedicineProvider {
  if (resolveTelemedicineMode(env) !== "live") return new FakeMobiMedicalProvider();
  return new EvaTelemedicineProvider(
    {
      endpoint: env.EVA_TELEMEDICINE_LIVES_ENDPOINT ?? "",
      secret: env[EVA_LIVES_SECRET_ENV] ?? "",
      anonKey: env.EVA_SUPABASE_ANON_KEY ?? "",
      tenantSlug: company.tenantSlug,
      organizationId: company.organizationId,
    },
    options,
  );
}
