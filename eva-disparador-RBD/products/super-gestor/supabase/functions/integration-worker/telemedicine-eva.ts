// Vidas da telemedicina pela EVA (frente L26). Parte de telemedicina do
// integration-worker.
//
// Contrato: C:/Users/user/ec/tools/super-gestor-eva-bridge.md, seção 4
// (POST /functions/v1/super-gestor-telemedicine-lives, APPLY de 1 a 100 vidas
// e STATUS, assinado com YATTA_SG_LIVES_HMAC_SECRET).
//
// Como funciona:
//   1. A migration 202610200120 abre uma conferência em
//      public.telemedicine_life_jobs quando a cobrança (G15) ativa, suspende,
//      reativa ou cancela a assinatura de telemedicina, ou quando um
//      beneficiário muda de situação (um dependente sai, por exemplo).
//   2. Aqui o worker pega a conferência, lê o retrato da assinatura (só da
//      empresa da conferência), decide o que cada vida precisa e manda à EVA:
//        - ativação: titular antes dos dependentes; CPF lido de
//          public.reveal_person_cpf_ciphertext com a finalidade
//          LSX_LIFE_ACTIVATION; criança sem CPF vai sem CPF;
//        - inativação: dependentes antes do titular.
//   3. O resultado vai para telemedicine_enrollments
//      (record_telemedicine_life_results), com os status da tela da L7.
//
// Vida já ativa não é ativada de novo. A mesma pessoa ativa em outra
// assinatura da empresa também não. O CPF fica só na memória, no corpo da
// chamada à EVA: nunca é gravado nem vai para log ou erro.
//
// Modo:
//   - EVA_TELEMEDICINE_MODE=off: desligado, mesmo com MOBIMEDICAL_MODE=live;
//   - EVA_TELEMEDICINE_MODE=live ou MOBIMEDICAL_MODE=live: liga a EVA;
//   - qualquer outro valor (fake, vazio): desligado. Nada sai e a fila espera.
//   Em live sem endereço, segredo, chave anon ou DATA_ENCRYPTION_KEY, nada sai
//   e a fila espera.
//
// Sem imports remotos: o teste roda fora do Deno.
import { encryptJson } from "../_shared/crypto.ts";
import { EVA_S2S_BODY_LIMIT_BYTES, signEvaS2SRequest } from "../_shared/eva-s2s.ts";
import { revealPersonCpf } from "../_shared/person-cpf.ts";

export const EVA_LIVES_PATH = "/functions/v1/super-gestor-telemedicine-lives";
export const EVA_LIVES_SECRET_ENV = "YATTA_SG_LIVES_HMAC_SECRET";
export const EVA_LIVES_BATCH_LIMIT = 100;
// Margem abaixo dos 16 KB do receptor.
const BODY_BUDGET_BYTES = EVA_S2S_BODY_LIMIT_BYTES - 1024;
const MAX_ATTEMPTS = 10;

type GetEnv = (name: string) => string | undefined;

// ---------------------------------------------------------------------------
// Configuração
// ---------------------------------------------------------------------------
export type EvaTelemedicineConfig =
  | {
      mode: "live";
      endpoint: string;
      secret: string;
      anonKey: string;
      encryptionKey: string;
      patientPortalUrl: string | null;
    }
  | { mode: "off" }
  | { mode: "unconfigured"; reason: string };

export function telemedicineMode(getEnv: GetEnv): "live" | "off" {
  const explicit = getEnv("EVA_TELEMEDICINE_MODE")?.trim().toLowerCase() ?? "";
  const legacy = getEnv("MOBIMEDICAL_MODE")?.trim().toLowerCase() ?? "";
  if (explicit === "off") return "off";
  return explicit === "live" || legacy === "live" ? "live" : "off";
}

function httpsUrl(raw: string): URL | null {
  try {
    const url = new URL(raw);
    const local = url.hostname === "localhost" || url.hostname === "127.0.0.1";
    if (url.protocol !== "https:" && !(local && url.protocol === "http:")) return null;
    if (url.username || url.password || url.hash) return null;
    return url;
  } catch {
    return null;
  }
}

export function resolveEvaTelemedicineConfig(getEnv: GetEnv): EvaTelemedicineConfig {
  if (telemedicineMode(getEnv) !== "live") return { mode: "off" };

  const endpoint = (getEnv("EVA_TELEMEDICINE_LIVES_ENDPOINT") ?? "").trim();
  const url = httpsUrl(endpoint);
  if (!endpoint) {
    return { mode: "unconfigured", reason: "EVA_TELEMEDICINE_LIVES_ENDPOINT não configurado." };
  }
  if (!url || url.search || url.pathname !== EVA_LIVES_PATH) {
    return {
      mode: "unconfigured",
      reason: `EVA_TELEMEDICINE_LIVES_ENDPOINT precisa ser https e terminar em ${EVA_LIVES_PATH}.`,
    };
  }
  const secret = (getEnv(EVA_LIVES_SECRET_ENV) ?? "").trim();
  if (new TextEncoder().encode(secret).byteLength < 32) {
    return {
      mode: "unconfigured",
      reason: `${EVA_LIVES_SECRET_ENV} ausente ou com menos de 32 bytes.`,
    };
  }
  const anonKey = (getEnv("EVA_SUPABASE_ANON_KEY") ?? "").trim();
  if (!anonKey) return { mode: "unconfigured", reason: "EVA_SUPABASE_ANON_KEY não configurada." };
  const encryptionKey = (getEnv("DATA_ENCRYPTION_KEY") ?? "").trim();
  if (!encryptionKey)
    return { mode: "unconfigured", reason: "DATA_ENCRYPTION_KEY não configurada." };

  const portalRaw = (getEnv("EVA_PATIENT_PORTAL_URL") ?? "").trim();
  const portal = portalRaw ? httpsUrl(portalRaw) : null;
  if (portalRaw && !portal) {
    return { mode: "unconfigured", reason: "EVA_PATIENT_PORTAL_URL precisa ser https." };
  }
  return {
    mode: "live",
    endpoint: url.toString(),
    secret,
    anonKey,
    encryptionKey,
    patientPortalUrl: portal ? portal.toString() : null,
  };
}

// ---------------------------------------------------------------------------
// Retrato da assinatura (public.telemedicine_life_snapshot)
// ---------------------------------------------------------------------------
export type EnrollmentStatus =
  "PENDING" | "PROVISIONING" | "ACTIVE" | "SUSPENDED" | "CANCELLED" | "ERROR";

export interface LifeMember {
  subscriptionMemberId: string;
  personId: string;
  role: string;
  status: string;
  waitingPeriodEndsAt: string | null;
  hasCpf: boolean;
  externalLifeId: string;
  enrollment: {
    id: string;
    provider: string;
    externalId: string | null;
    status: EnrollmentStatus;
    hasCpf: boolean | null;
  } | null;
  activeElsewhere: boolean;
}

export interface LifeSnapshot {
  organizationId: string;
  tenantSlug: string | null;
  telemedicineEnabled: boolean;
  today: string;
  subscription: { id: string; status: string; productCode: string };
  members: LifeMember[];
}

export type DesiredState = "ACTIVE" | "SUSPENDED" | "CANCELLED" | "WAIT";

// Assinatura com direito à telemedicina. OVERDUE ainda não foi suspensa.
const LIVE_SUBSCRIPTION = new Set(["ACTIVE", "PROVISIONING", "WAITING_CARENCY", "OVERDUE"]);

export function desiredState(snapshot: LifeSnapshot, member: LifeMember): DesiredState {
  const subscription = snapshot.subscription.status;
  if (subscription === "CANCELLED" || member.status === "CANCELLED") return "CANCELLED";
  if (subscription === "SUSPENDED" || member.status === "SUSPENDED") return "SUSPENDED";
  if (!LIVE_SUBSCRIPTION.has(subscription)) return "WAIT";
  if (member.status === "ACTIVE") return "ACTIVE";
  // Carência da telemedicina (pendente do cliente): só depois do fim.
  if (
    member.status === "WAITING_CARENCY" &&
    member.waitingPeriodEndsAt &&
    member.waitingPeriodEndsAt <= snapshot.today
  ) {
    return "ACTIVE";
  }
  return "WAIT";
}

function lifeId(member: LifeMember): string {
  const enrollment = member.enrollment;
  return enrollment?.provider === "EVA" && enrollment.externalId
    ? enrollment.externalId
    : member.externalLifeId;
}

function isHolderRole(member: LifeMember): boolean {
  return member.role === "PRIMARY_HOLDER";
}

/** Vida que ainda precisa ir para a EVA como ativa. */
function needsActivation(member: LifeMember): boolean {
  const enrollment = member.enrollment;
  if (enrollment?.status !== "ACTIVE") return true;
  // Ativa sem CPF (criança) e agora tem CPF: manda de novo com o CPF.
  return enrollment.hasCpf === false && member.hasCpf;
}

function telemedicineApplies(snapshot: LifeSnapshot): boolean {
  return snapshot.telemedicineEnabled && snapshot.subscription.productCode === "TELEMEDICINE";
}

/** Quem vai ser ativado e tem CPF guardado (o worker lê o CPF só destes). */
export function activationCandidates(snapshot: LifeSnapshot): LifeMember[] {
  if (!telemedicineApplies(snapshot)) return [];
  return snapshot.members.filter(
    (member) =>
      member.hasCpf &&
      !member.activeElsewhere &&
      desiredState(snapshot, member) === "ACTIVE" &&
      needsActivation(member),
  );
}

// ---------------------------------------------------------------------------
// Plano das vidas
// ---------------------------------------------------------------------------
export type LifeOperation =
  | {
      external_life_id: string;
      action: "ACTIVATE";
      role: "HOLDER" | "DEPENDENT";
      holder_external_life_id?: string;
      cpf?: string;
    }
  | { external_life_id: string; action: "INACTIVATE" };

export interface PlannedLife {
  member: LifeMember;
  operation: LifeOperation;
  /** Situação que a vida fica depois de inativar. */
  target: EnrollmentStatus;
  role: "HOLDER" | "DEPENDENT";
  holderExternalLifeId: string | null;
  sendsCpf: boolean;
}

/** Linha para record_telemedicine_life_results. Nunca leva CPF. */
export interface LifeRecord {
  subscriptionMemberId: string;
  externalLifeId: string;
  action: "ACTIVATE" | "INACTIVATE" | "LOCAL";
  status: EnrollmentStatus;
  hasCpf?: boolean;
  role?: "HOLDER" | "DEPENDENT";
  holderExternalLifeId?: string | null;
  evaResult?: string;
  errorCode?: string;
  errorMessage?: string;
  firstAccessUrlCiphertext?: string | null;
  eventId?: string;
  requestId?: string;
}

export const LOCAL_ERROR_MESSAGES: Record<string, string> = {
  person_already_active: "Esta pessoa já tem a telemedicina ativa em outro plano da empresa.",
  cpf_required_for_holder: "O titular precisa de CPF para ativar a telemedicina.",
  cpf_unavailable: "Não foi possível ler o CPF guardado desta pessoa.",
  holder_not_in_plan: "O titular não tem telemedicina neste plano. A EVA exige o titular ativo.",
  holder_not_active: "O titular deste dependente não está com a telemedicina ativa.",
  missing_result: "A EVA não devolveu o resultado desta vida.",
};

function localError(member: LifeMember, code: string, role: "HOLDER" | "DEPENDENT"): LifeRecord {
  return {
    subscriptionMemberId: member.subscriptionMemberId,
    externalLifeId: lifeId(member),
    action: "LOCAL",
    status: "ERROR",
    role,
    errorCode: code,
    errorMessage: LOCAL_ERROR_MESSAGES[code] ?? "Vida não enviada à EVA.",
  };
}

/**
 * Decide o que cada vida precisa. cpfs: CPF lido por beneficiário (string) ou
 * null quando a leitura falhou; ausente quando a pessoa não tem CPF.
 * A ordem das operações é a ordem de envio: inativações (dependentes antes
 * do titular) e depois ativações (titular antes dos dependentes).
 */
export function planLives(
  snapshot: LifeSnapshot,
  cpfs: ReadonlyMap<string, string | null>,
): { operations: PlannedLife[]; local: LifeRecord[] } {
  if (!telemedicineApplies(snapshot)) return { operations: [], local: [] };

  const members = snapshot.members;
  const holder = members.find(isHolderRole) ?? null;
  const dependents = members.filter((member) => member !== holder);
  const local: LifeRecord[] = [];
  const inactivateDependents: PlannedLife[] = [];
  const inactivateHolder: PlannedLife[] = [];
  const activations: PlannedLife[] = [];

  for (const member of [...dependents, ...(holder ? [holder] : [])]) {
    const desired = desiredState(snapshot, member);
    if (desired !== "SUSPENDED" && desired !== "CANCELLED") continue;
    const enrollment = member.enrollment;
    if (!enrollment) continue;
    const role = member === holder ? "HOLDER" : "DEPENDENT";
    if (["ACTIVE", "PROVISIONING", "PENDING", "ERROR"].includes(enrollment.status)) {
      const planned: PlannedLife = {
        member,
        operation: { external_life_id: lifeId(member), action: "INACTIVATE" },
        target: desired,
        role,
        holderExternalLifeId: null,
        sendsCpf: false,
      };
      (member === holder ? inactivateHolder : inactivateDependents).push(planned);
    } else if (enrollment.status !== desired) {
      // Já inativa na EVA (SUSPENDED -> CANCELLED): só a situação local muda.
      local.push({
        subscriptionMemberId: member.subscriptionMemberId,
        externalLifeId: lifeId(member),
        action: "LOCAL",
        status: desired,
        role,
      });
    }
  }

  let holderActive =
    !!holder &&
    desiredState(snapshot, holder) === "ACTIVE" &&
    holder.enrollment?.status === "ACTIVE";

  for (const member of [...(holder ? [holder] : []), ...dependents]) {
    if (desiredState(snapshot, member) !== "ACTIVE" || !needsActivation(member)) continue;
    const isHolder = member === holder;
    const role = isHolder ? "HOLDER" : "DEPENDENT";
    if (member.activeElsewhere) {
      local.push(localError(member, "person_already_active", role));
      continue;
    }
    const cpf = member.hasCpf ? cpfs.get(member.subscriptionMemberId) : undefined;
    if (member.hasCpf && typeof cpf !== "string") {
      if (isHolder) holderActive = false;
      local.push(localError(member, "cpf_unavailable", role));
      continue;
    }
    if (isHolder) {
      if (!cpf) {
        holderActive = false;
        local.push(localError(member, "cpf_required_for_holder", role));
        continue;
      }
      activations.push({
        member,
        operation: { external_life_id: lifeId(member), action: "ACTIVATE", role: "HOLDER", cpf },
        target: "ACTIVE",
        role,
        holderExternalLifeId: null,
        sendsCpf: true,
      });
      holderActive = true;
      continue;
    }
    if (!holder) {
      local.push(localError(member, "holder_not_in_plan", role));
      continue;
    }
    if (!holderActive) {
      local.push(localError(member, "holder_not_active", role));
      continue;
    }
    const holderId = lifeId(holder);
    activations.push({
      member,
      operation: {
        external_life_id: lifeId(member),
        action: "ACTIVATE",
        role: "DEPENDENT",
        holder_external_life_id: holderId,
        ...(cpf ? { cpf } : {}),
      },
      target: "ACTIVE",
      role,
      holderExternalLifeId: holderId,
      sendsCpf: !!cpf,
    });
  }

  return {
    operations: [...inactivateDependents, ...inactivateHolder, ...activations],
    local,
  };
}

export function buildApplyBody(input: {
  tenantSlug: string;
  organizationId: string;
  requestId: string;
  lives: LifeOperation[];
}): Record<string, unknown> {
  if (input.lives.length < 1 || input.lives.length > EVA_LIVES_BATCH_LIMIT) {
    throw new Error("Lote de vidas fora do limite de 1 a 100.");
  }
  return {
    tenant_slug: input.tenantSlug,
    organization_id: input.organizationId.toLowerCase(),
    request_id: input.requestId,
    operation: "APPLY",
    lives: input.lives,
  };
}

/** Lotes de até 100 vidas e abaixo de 16 KB, sem mudar a ordem. */
export function chunkOperations(
  operations: PlannedLife[],
  bodyFor: (lives: LifeOperation[]) => Record<string, unknown>,
): PlannedLife[][] {
  const chunks: PlannedLife[][] = [];
  let current: PlannedLife[] = [];
  const fits = (items: PlannedLife[]) =>
    items.length <= EVA_LIVES_BATCH_LIMIT &&
    new TextEncoder().encode(JSON.stringify(bodyFor(items.map((item) => item.operation))))
      .byteLength <= BODY_BUDGET_BYTES;
  for (const operation of operations) {
    const next = [...current, operation];
    if (current.length > 0 && !fits(next)) {
      chunks.push(current);
      current = [operation];
    } else {
      current = next;
    }
  }
  if (current.length) chunks.push(current);
  return chunks;
}

// ---------------------------------------------------------------------------
// Resposta da EVA
// ---------------------------------------------------------------------------
export interface EvaLifeResult {
  externalLifeId?: unknown;
  result?: unknown;
  status?: unknown;
  code?: unknown;
  message?: unknown;
}

export function recordFromResult(
  planned: PlannedLife,
  result: EvaLifeResult | undefined,
): LifeRecord {
  const base: LifeRecord = {
    subscriptionMemberId: planned.member.subscriptionMemberId,
    externalLifeId: planned.operation.external_life_id,
    action: planned.operation.action,
    status: "ERROR",
    role: planned.role,
    holderExternalLifeId: planned.holderExternalLifeId,
  };
  if (!result) {
    return {
      ...base,
      errorCode: "missing_result",
      errorMessage: LOCAL_ERROR_MESSAGES.missing_result,
    };
  }
  const outcome = typeof result.result === "string" ? result.result : "";
  const code = typeof result.code === "string" ? result.code : undefined;
  const message = typeof result.message === "string" ? result.message : undefined;
  base.evaResult = outcome;

  if (planned.operation.action === "ACTIVATE") {
    switch (outcome) {
      case "ACTIVATED":
      case "CPF_ADDED":
        return { ...base, status: "ACTIVE", hasCpf: true };
      case "ACTIVATED_NO_CPF":
        return { ...base, status: "ACTIVE", hasCpf: false };
      case "UNCHANGED":
        return { ...base, status: "ACTIVE", hasCpf: planned.sendsCpf };
      default:
        return {
          ...base,
          errorCode: code ?? "refused",
          errorMessage: message ?? "Vida recusada pela EVA.",
        };
    }
  }

  if (outcome === "INACTIVATED" || outcome === "UNCHANGED") {
    return { ...base, status: planned.target };
  }
  // A vida não existe na EVA: para o super-gestor ela já está inativa.
  if (outcome === "REFUSED" && code === "life_not_found") {
    return { ...base, status: planned.target, errorCode: undefined };
  }
  return {
    ...base,
    errorCode: code ?? "refused",
    errorMessage: message ?? "Vida recusada pela EVA.",
  };
}

export class EvaLivesCallError extends Error {
  readonly code: string;
  readonly retryable: boolean;

  constructor(message: string, code: string, retryable: boolean) {
    super(message);
    this.name = "EvaLivesCallError";
    this.code = code;
    this.retryable = retryable;
  }
}

export interface EvaLivesResponse {
  httpStatus: number;
  body: Record<string, unknown>;
}

export type EvaLivesTransport = (body: Record<string, unknown>) => Promise<EvaLivesResponse>;

/** Envia assinado para a EVA. Erro de rede vira EvaLivesCallError repetível. */
export function createEvaLivesTransport(
  config: Extract<EvaTelemedicineConfig, { mode: "live" }>,
  options: { fetchImpl?: typeof fetch; nowMs?: () => number; timeoutMs?: number } = {},
): EvaLivesTransport {
  return async (body) => {
    const rawBody = JSON.stringify(body);
    const headers = await signEvaS2SRequest({
      path: EVA_LIVES_PATH,
      secret: config.secret,
      anonKey: config.anonKey,
      rawBody,
      nowMs: options.nowMs?.(),
    });
    let response: Response;
    try {
      response = await (options.fetchImpl ?? fetch)(config.endpoint, {
        method: "POST",
        headers,
        body: rawBody,
        signal: AbortSignal.timeout(options.timeoutMs ?? 20_000),
      });
    } catch {
      throw new EvaLivesCallError("A EVA não respondeu.", "network_error", true);
    }
    let parsed: unknown = {};
    try {
      parsed = await response.json();
    } catch {
      parsed = {};
    }
    const record =
      parsed && typeof parsed === "object" && !Array.isArray(parsed)
        ? (parsed as Record<string, unknown>)
        : {};
    return { httpStatus: response.status, body: record };
  };
}

const CALL_MESSAGES: Record<string, string> = {
  partner_not_linked: "A empresa ainda não está vinculada ao contrato da EVA.",
  lives_closed: "O contrato pós-pago da EVA não está aceito e ativo. Nenhuma vida mudou.",
  lives_disabled: "A gestão de vidas está desligada na EVA.",
  lives_store_unavailable: "O cadastro de vidas da EVA está indisponível.",
};

function callFailure(response: EvaLivesResponse): EvaLivesCallError {
  const code =
    typeof response.body.code === "string" ? response.body.code : `http_${response.httpStatus}`;
  const retryable =
    response.body.retryable === true ||
    response.httpStatus >= 500 ||
    response.httpStatus === 429 ||
    code === "replayed_request";
  const message =
    CALL_MESSAGES[code] ??
    (typeof response.body.message === "string"
      ? response.body.message
      : "A EVA recusou a chamada.");
  return new EvaLivesCallError(message, code, retryable);
}

// ---------------------------------------------------------------------------
// Uma conferência
// ---------------------------------------------------------------------------
export interface LifeJob {
  id: string;
  organization_id: string;
  subscription_id: string;
  attempts: number;
}

export interface TelemedicineLifeStore {
  snapshot(organizationId: string, subscriptionId: string): Promise<LifeSnapshot | null>;
  record(
    organizationId: string,
    subscriptionId: string,
    records: LifeRecord[],
    requestId: string,
  ): Promise<{ subscriptionStatus?: string } | void>;
  revealCpf(organizationId: string, personId: string, requestId: string): Promise<string>;
}

export interface LifeJobSummary {
  sent: number;
  local: number;
  refused: number;
  chunks: number;
  subscriptionStatus?: string;
}

export async function runTelemedicineLifeJob(
  deps: {
    store: TelemedicineLifeStore;
    send: EvaLivesTransport;
    /** Link de primeiro acesso cifrado (portal do paciente da EVA), ou null. */
    firstAccessCiphertext?: () => Promise<string | null>;
  },
  job: LifeJob,
): Promise<LifeJobSummary> {
  const organizationId = job.organization_id;
  const jobRequestId = `sg-lives:${job.id}:${job.attempts}`;
  const snapshot = await deps.store.snapshot(organizationId, job.subscription_id);
  // A empresa é sempre a da conferência.
  if (!snapshot || snapshot.organizationId !== organizationId) {
    throw new EvaLivesCallError(
      "Assinatura não pertence a esta empresa.",
      "subscription_not_in_organization",
      false,
    );
  }
  const summary: LifeJobSummary = { sent: 0, local: 0, refused: 0, chunks: 0 };
  if (!telemedicineApplies(snapshot)) return summary;
  if (!snapshot.tenantSlug) {
    throw new EvaLivesCallError("Empresa sem tenant cadastrado.", "tenant_slug_missing", false);
  }
  const tenantSlug = snapshot.tenantSlug;

  const cpfs = new Map<string, string | null>();
  for (const member of activationCandidates(snapshot)) {
    try {
      cpfs.set(
        member.subscriptionMemberId,
        await deps.store.revealCpf(organizationId, member.personId, jobRequestId),
      );
    } catch {
      cpfs.set(member.subscriptionMemberId, null);
    }
  }

  const plan = planLives(snapshot, cpfs);
  cpfs.clear();

  const record = async (records: LifeRecord[]) => {
    if (!records.length) return;
    const saved = await deps.store.record(
      organizationId,
      job.subscription_id,
      records,
      jobRequestId,
    );
    if (saved && saved.subscriptionStatus) summary.subscriptionStatus = saved.subscriptionStatus;
  };

  await record(
    plan.local.map((item) => ({
      ...item,
      eventId: `eva:${job.id}:${job.attempts}:local:${item.externalLifeId}`,
      requestId: jobRequestId,
    })),
  );
  summary.local = plan.local.length;

  // "Em ativação" na tela enquanto a EVA responde.
  await record(
    plan.operations
      .filter((item) => item.operation.action === "ACTIVATE")
      .map((item) => ({
        subscriptionMemberId: item.member.subscriptionMemberId,
        externalLifeId: item.operation.external_life_id,
        action: "ACTIVATE" as const,
        status: "PROVISIONING" as const,
        role: item.role,
        holderExternalLifeId: item.holderExternalLifeId,
        requestId: jobRequestId,
      })),
  );

  const bodyFor = (requestId: string) => (lives: LifeOperation[]) =>
    buildApplyBody({ tenantSlug, organizationId, requestId, lives });
  const chunks = chunkOperations(plan.operations, bodyFor(`${jobRequestId}:00`));
  const accessCiphertext = deps.firstAccessCiphertext ? await deps.firstAccessCiphertext() : null;

  for (const [index, chunk] of chunks.entries()) {
    const requestId = `${jobRequestId}:${String(index).padStart(2, "0")}`;
    const response = await deps.send(bodyFor(requestId)(chunk.map((item) => item.operation)));
    summary.chunks += 1;

    if (response.httpStatus !== 200 || response.body.ok !== true) {
      const failure = callFailure(response);
      if (failure.retryable) throw failure;
      // Recusa da chamada inteira (vínculo, contrato fechado, assinatura):
      // todas as vidas que faltam ficam com o erro, para a tela mostrar.
      const pending = chunks.slice(index).flat();
      await record(
        pending.map((item) => ({
          subscriptionMemberId: item.member.subscriptionMemberId,
          externalLifeId: item.operation.external_life_id,
          action: item.operation.action,
          status: "ERROR" as const,
          role: item.role,
          holderExternalLifeId: item.holderExternalLifeId,
          errorCode: failure.code,
          errorMessage: failure.message,
          eventId: `eva:${job.id}:${job.attempts}:${failure.code}:${item.operation.external_life_id}`,
          requestId,
        })),
      );
      throw failure;
    }

    const results = Array.isArray(response.body.results)
      ? (response.body.results as EvaLifeResult[])
      : [];
    const byLife = new Map<string, EvaLifeResult>();
    for (const result of results) {
      if (result && typeof result.externalLifeId === "string") {
        byLife.set(result.externalLifeId, result);
      }
    }
    const records = chunk.map((item) => {
      const saved = recordFromResult(item, byLife.get(item.operation.external_life_id));
      if (saved.status === "ERROR") summary.refused += 1;
      return {
        ...saved,
        ...(saved.status === "ACTIVE" && saved.hasCpf && accessCiphertext
          ? { firstAccessUrlCiphertext: accessCiphertext }
          : {}),
        eventId: `eva:${job.id}:${job.attempts}:${index}:${item.operation.external_life_id}`,
        requestId,
      };
    });
    summary.sent += chunk.length;
    await record(records);
  }

  return summary;
}

// ---------------------------------------------------------------------------
// Fila (chamado pelo integration-worker)
// ---------------------------------------------------------------------------
type RpcResult = { data: unknown; error: unknown };
type QueryResult = PromiseLike<{ error: unknown }>;
export interface WorkerClient {
  rpc(name: string, args: Record<string, unknown>): PromiseLike<RpcResult>;
  from(table: string): {
    update(values: Record<string, unknown>): { eq(column: string, value: unknown): QueryResult };
    insert(values: Record<string, unknown>): QueryResult;
  };
}

function rpcError(error: unknown): Error {
  const message =
    error && typeof error === "object" && "message" in error
      ? String((error as { message: unknown }).message)
      : "Falha no banco.";
  return new Error(message);
}

export function supabaseLifeStore(
  client: WorkerClient,
  encryptionKey: string,
): TelemedicineLifeStore {
  return {
    async snapshot(organizationId, subscriptionId) {
      const { data, error } = await client.rpc("telemedicine_life_snapshot", {
        target_organization_id: organizationId,
        target_subscription_id: subscriptionId,
      });
      if (error) throw rpcError(error);
      return (data ?? null) as LifeSnapshot | null;
    },
    async record(organizationId, subscriptionId, records, requestId) {
      const { data, error } = await client.rpc("record_telemedicine_life_results", {
        target_organization_id: organizationId,
        target_subscription_id: subscriptionId,
        results: records,
        request_id: requestId,
      });
      if (error) throw rpcError(error);
      const saved = (data ?? {}) as Record<string, unknown>;
      return typeof saved.subscriptionStatus === "string"
        ? { subscriptionStatus: saved.subscriptionStatus }
        : {};
    },
    revealCpf(organizationId, personId, requestId) {
      return revealPersonCpf(
        client,
        { organizationId, personId, purpose: "LSX_LIFE_ACTIVATION", requestId },
        encryptionKey,
      );
    },
  };
}

function retryAt(attempts: number, nowMs: number): string {
  const seconds = Math.min(3600, 2 ** Math.min(attempts, 10) * 15);
  return new Date(nowMs + seconds * 1000).toISOString();
}

export interface TelemedicineQueueResult {
  mode: "live" | "off" | "unconfigured";
  reason?: string;
  results: Array<{ id: string; status: string; error?: string }>;
}

export async function processTelemedicineLifeJobs(
  client: WorkerClient,
  getEnv: GetEnv,
  options: {
    workerName: string;
    batchSize?: number;
    fetchImpl?: typeof fetch;
    nowMs?: () => number;
    store?: TelemedicineLifeStore;
  },
): Promise<TelemedicineQueueResult> {
  const config = resolveEvaTelemedicineConfig(getEnv);
  // Desligado ou incompleto: nada sai e a fila espera.
  if (config.mode === "off") return { mode: "off", results: [] };
  if (config.mode === "unconfigured") {
    return { mode: "unconfigured", reason: config.reason, results: [] };
  }

  const now = options.nowMs ?? (() => Date.now());
  const store = options.store ?? supabaseLifeStore(client, config.encryptionKey);
  const send = createEvaLivesTransport(config, { fetchImpl: options.fetchImpl, nowMs: now });
  const firstAccessCiphertext = config.patientPortalUrl
    ? () => encryptJson({ url: config.patientPortalUrl }, config.encryptionKey)
    : undefined;

  const claimed = await client.rpc("claim_telemedicine_life_jobs", {
    worker_name: options.workerName,
    batch_size: options.batchSize ?? 10,
  });
  if (claimed.error) throw rpcError(claimed.error);

  const results: TelemedicineQueueResult["results"] = [];
  for (const raw of (claimed.data ?? []) as Array<Record<string, unknown>>) {
    const job: LifeJob = {
      id: String(raw.id),
      organization_id: String(raw.organization_id),
      subscription_id: String(raw.subscription_id),
      attempts: Number(raw.attempts ?? 1),
    };
    try {
      const summary = await runTelemedicineLifeJob({ store, send, firstAccessCiphertext }, job);
      const done = await client
        .from("telemedicine_life_jobs")
        .update({
          status: "DONE",
          locked_at: null,
          locked_by: null,
          last_error: null,
          result: summary,
        })
        .eq("id", job.id);
      if (done.error) throw rpcError(done.error);
      results.push({ id: job.id, status: "DONE" });
    } catch (error) {
      const retryable = !(error instanceof EvaLivesCallError) || error.retryable;
      const failed = !retryable || job.attempts >= MAX_ATTEMPTS;
      const message = error instanceof Error ? error.message : "Falha na conferência das vidas.";
      const update = await client
        .from("telemedicine_life_jobs")
        .update({
          status: failed ? "FAILED" : "RETRY",
          next_attempt_at: failed ? new Date(now()).toISOString() : retryAt(job.attempts, now()),
          locked_at: null,
          locked_by: null,
          last_error: message,
        })
        .eq("id", job.id);
      if (update.error) throw rpcError(update.error);
      if (failed) {
        const moved = await client.from("dead_letter_events").insert({
          organization_id: job.organization_id,
          direction: "OUTBOX",
          source_table: "telemedicine_life_jobs",
          source_id: job.id,
          provider_or_destination: "EVA_TELEMEDICINE",
          event_type: "telemedicine.lives.apply",
          payload: {
            subscriptionId: job.subscription_id,
            code: error instanceof EvaLivesCallError ? error.code : "error",
          },
          error_message: message,
          attempts: job.attempts,
        });
        if (moved.error) throw rpcError(moved.error);
      }
      results.push({ id: job.id, status: failed ? "FAILED" : "RETRY", error: message });
    }
  }
  return { mode: "live", results };
}
