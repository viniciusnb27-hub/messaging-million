import { gestorBucket } from "./edge-functions";
import { env } from "./env";
import { supabase } from "./supabase";

/**
 * Assistência funeral (frente L27): o acionamento quando ocorre um óbito.
 *
 * Com o banco conectado, a tela chama os comandos da migration
 * 202610190050_luto_assistance direto (supabase.rpc), com o login de quem
 * opera. Empresa, módulo funeral_assistance e permissão (assistance.read,
 * assistance.write e assistance.exception) são conferidos dentro de cada
 * função SECURITY DEFINER. É o mesmo padrão de team-commands e não exige
 * Edge Function nem bloco novo no supabase/config.toml.
 *
 * Documentos vão para o bucket privado assistance-documents, pasta
 * <organization_id>/<request_id>/, e depois são registrados pelo comando.
 *
 * A causa da morte nunca é registrada: a tela não tem campo para ela e recusa
 * texto que a traga (o banco recusa de novo).
 *
 * Na demonstração (env.useMocks) tudo fica só na memória da aba, com dados
 * fictícios e as mesmas regras de direito em versão simplificada.
 */

export const ASSISTANCE_BUCKET = gestorBucket("assistance-documents");
export const MAX_DOCUMENT_BYTES = 10 * 1024 * 1024;

export type AssistanceStatus =
  | "OPEN"
  | "ELIGIBILITY_REVIEW"
  | "AUTHORIZED"
  | "DENIED"
  | "IN_PROGRESS"
  | "COMPLETED"
  | "CANCELLED";
export type EligibilityStatus = "PENDING" | "ELIGIBLE" | "DENIED" | "EXCEPTION_AUTHORIZED";
export type StepStatus = "PENDING" | "IN_PROGRESS" | "DONE" | "SKIPPED";
export type LocationType = "HOSPITAL" | "RESIDENCIA" | "VIA_PUBLICA" | "IML" | "OUTRO";
export type ProviderType =
  "FUNERARIA" | "TRANSLADO" | "CREMATORIO" | "CEMITERIO" | "CARTORIO" | "OUTRO";
export type DocumentType =
  | "CERTIDAO_OBITO"
  | "DOCUMENTO_FALECIDO"
  | "DOCUMENTO_RESPONSAVEL"
  | "AUTORIZACAO"
  | "NOTA_PRESTADOR"
  | "OUTRO";
type Tone = "neutral" | "success" | "warning" | "danger" | "info";

export interface AssistanceStepTemplate {
  code: string;
  name: string;
  description: string | null;
  position: number;
  required: boolean;
  pendingClient: boolean;
}

export interface AssistanceProvider {
  id: string;
  name: string;
  providerType: ProviderType;
  phone: string | null;
  city: string | null;
}

export interface AssistanceContext {
  organizationId: string;
  moduleEnabled: boolean;
  canRead: boolean;
  canWrite: boolean;
  canAuthorizeException: boolean;
  canConfigure: boolean;
  overdueToleranceDays: number | null;
  tolerancePendingClient: boolean;
  benefits: Array<{ code: string; name: string }>;
  steps: AssistanceStepTemplate[];
  providers: AssistanceProvider[];
}

export interface BeneficiaryOption {
  personId: string;
  fullName: string;
  cpfLast4: string | null;
  subscriptionId: string;
  subscriptionStatus: string;
  contractNumber: string | null;
  householdName: string | null;
  relationship: string | null;
  hasOpenRequest: boolean;
}

export interface AssistanceListItem {
  id: string;
  number: string;
  status: AssistanceStatus;
  eligibilityStatus: EligibilityStatus;
  personName: string;
  eventDate: string | null;
  eventCity: string | null;
  openedAt: string;
  closedAt: string | null;
  benefits: string[];
}

export interface AssistanceBenefitCheck {
  id: string;
  benefitCode: string;
  benefitName: string;
  status: EligibilityStatus;
  denialCodes: string[];
  denialReason: string | null;
  waitingPeriodEndsAt: string | null;
  exceptionAuthorizedAt: string | null;
  exceptionAuthorizedByName: string | null;
  exceptionJustification: string | null;
}

export interface AssistanceStep {
  id: string;
  code: string;
  name: string;
  position: number;
  required: boolean;
  status: StepStatus;
  providerId: string | null;
  providerName: string | null;
  scheduledAt: string | null;
  notes: string | null;
  completedAt: string | null;
}

export interface AssistanceDocument {
  id: string;
  documentType: DocumentType;
  objectPath: string;
  fileName: string;
  mimeType: string;
  byteSize: number;
  notes: string | null;
  uploadedAt: string;
  uploadedByName: string | null;
}

export interface AssistanceDetail {
  id: string;
  organizationId: string;
  number: string;
  status: AssistanceStatus;
  eligibilityStatus: EligibilityStatus;
  denialReason: string | null;
  referenceDate: string | null;
  overdueToleranceDays: number | null;
  tolerancePendingClient: boolean;
  person: { id: string; fullName: string; cpfLast4: string | null };
  subscription: {
    id: string;
    status: string;
    contractNumber: string | null;
    householdName: string | null;
  };
  caller: { name: string; phone: string | null; relationship: string | null };
  eventDate: string | null;
  eventLocation: string | null;
  eventCity: string | null;
  locationType: LocationType | null;
  notes: string | null;
  openedAt: string;
  openedByName: string | null;
  exception: {
    authorizedAt: string;
    authorizedByName: string | null;
    justification: string;
  } | null;
  closedAt: string | null;
  closedByName: string | null;
  closureReason: string | null;
  benefits: AssistanceBenefitCheck[];
  steps: AssistanceStep[];
  documents: AssistanceDocument[];
}

// ---------------------------------------------------------------------------
// Rótulos
// ---------------------------------------------------------------------------

export const assistanceStatusLabels: Record<AssistanceStatus, { label: string; tone: Tone }> = {
  OPEN: { label: "Aberto", tone: "info" },
  ELIGIBILITY_REVIEW: { label: "Em conferência", tone: "info" },
  AUTHORIZED: { label: "Autorizado", tone: "success" },
  DENIED: { label: "Direito negado", tone: "danger" },
  IN_PROGRESS: { label: "Em andamento", tone: "warning" },
  COMPLETED: { label: "Concluído", tone: "success" },
  CANCELLED: { label: "Cancelado", tone: "neutral" },
};

export const eligibilityLabels: Record<EligibilityStatus, { label: string; tone: Tone }> = {
  PENDING: { label: "A conferir", tone: "neutral" },
  ELIGIBLE: { label: "Tem direito", tone: "success" },
  DENIED: { label: "Sem direito", tone: "danger" },
  EXCEPTION_AUTHORIZED: { label: "Liberado por exceção", tone: "warning" },
};

export const stepStatusLabels: Record<StepStatus, string> = {
  PENDING: "Pendente",
  IN_PROGRESS: "Em andamento",
  DONE: "Feita",
  SKIPPED: "Pulada",
};

export const locationTypeLabels: Record<LocationType, string> = {
  HOSPITAL: "Hospital",
  RESIDENCIA: "Residência",
  VIA_PUBLICA: "Via pública",
  IML: "IML",
  OUTRO: "Outro",
};

export const providerTypeLabels: Record<ProviderType, string> = {
  FUNERARIA: "Funerária",
  TRANSLADO: "Translado",
  CREMATORIO: "Crematório",
  CEMITERIO: "Cemitério",
  CARTORIO: "Cartório",
  OUTRO: "Outro",
};

export const documentTypeLabels: Record<DocumentType, string> = {
  CERTIDAO_OBITO: "Certidão de óbito",
  DOCUMENTO_FALECIDO: "Documento do falecido",
  DOCUMENTO_RESPONSAVEL: "Documento do responsável",
  AUTORIZACAO: "Autorização",
  NOTA_PRESTADOR: "Nota do prestador",
  OUTRO: "Outro",
};

export const subscriptionStatusLabels: Record<string, string> = {
  ACTIVE: "Ativo",
  WAITING_CARENCY: "Em carência",
  OVERDUE: "Em atraso",
  SUSPENDED: "Suspenso",
  CANCELLED: "Cancelado",
  PENDING_DATA: "Falta cadastro",
  PENDING_SIGNATURE: "Falta assinatura",
  PENDING_PAYMENT: "Falta pagamento",
  PROVISIONING: "Em ativação",
  PROVISIONING_FAILED: "Falha na ativação",
  REQUIRES_MANUAL_REVIEW: "Em revisão",
};

export function canRecheck(status: AssistanceStatus): boolean {
  return (
    status === "OPEN" ||
    status === "ELIGIBILITY_REVIEW" ||
    status === "DENIED" ||
    status === "AUTHORIZED"
  );
}

export function stepsEditable(status: AssistanceStatus): boolean {
  return status === "AUTHORIZED" || status === "IN_PROGRESS";
}

export function isClosed(status: AssistanceStatus): boolean {
  return status === "COMPLETED" || status === "CANCELLED";
}

// ---------------------------------------------------------------------------
// Validação
// ---------------------------------------------------------------------------

/** Mesma regra do banco (app.assistance_mentions_cause_of_death). */
export function mentionsCauseOfDeath(value: string | null | undefined): boolean {
  if (!value) return false;
  return (
    /causa\s*(da\s+morte|mortis|d[oea]\s+[oó]bito|do\s+falecimento)/i.test(value) ||
    /(^|[^\p{L}\p{N}])cid(\s*-?\s*10)?([^\p{L}\p{N}]|$)/iu.test(value) ||
    /motivo\s+(da\s+morte|do\s+[oó]bito)/i.test(value)
  );
}

export const CAUSE_OF_DEATH_MESSAGE =
  "Não registre a causa da morte. Retire essa informação do texto.";

export interface OpenRequestForm {
  personId: string;
  subscriptionId: string;
  callerName: string;
  callerPhone: string;
  callerRelationship: string;
  eventDate: string;
  eventLocation: string;
  eventCity: string;
  locationType: LocationType | "";
  benefitCodes: string[];
  notes: string;
}

export type OpenRequestErrors = Partial<Record<keyof OpenRequestForm, string>>;

export const emptyOpenRequestForm: OpenRequestForm = {
  personId: "",
  subscriptionId: "",
  callerName: "",
  callerPhone: "",
  callerRelationship: "",
  eventDate: "",
  eventLocation: "",
  eventCity: "",
  locationType: "",
  benefitCodes: [],
  notes: "",
};

export function onlyDigits(value: string): string {
  return value.replace(/\D/g, "");
}

export function validateOpenRequest(
  form: OpenRequestForm,
  now: number = Date.now(),
): OpenRequestErrors {
  const errors: OpenRequestErrors = {};
  if (!form.personId) errors.personId = "Escolha o falecido na busca.";
  const caller = form.callerName.trim();
  if (caller.length < 3) errors.callerName = "Informe o nome de quem chamou.";
  else if (caller.length > 120) errors.callerName = "Nome muito longo.";
  const phone = onlyDigits(form.callerPhone);
  if (phone && (phone.length < 10 || phone.length > 13)) {
    errors.callerPhone = "Use DDD e número.";
  }
  if (form.callerRelationship.trim().length > 60)
    errors.callerRelationship = "Use até 60 caracteres.";
  if (!form.eventDate) {
    errors.eventDate = "Informe a data e a hora do óbito.";
  } else {
    const time = new Date(form.eventDate).getTime();
    if (Number.isNaN(time)) errors.eventDate = "Data inválida.";
    else if (time > now + 5 * 60_000)
      errors.eventDate = "A data do óbito não pode estar no futuro.";
  }
  const location = form.eventLocation.trim();
  if (!location) errors.eventLocation = "Informe o local onde a pessoa está.";
  else if (location.length > 200) errors.eventLocation = "Use até 200 caracteres.";
  if (form.eventCity.trim().length > 100) errors.eventCity = "Use até 100 caracteres.";
  if (form.benefitCodes.length === 0) errors.benefitCodes = "Escolha ao menos um benefício.";
  if (form.notes.trim().length > 1000) errors.notes = "Use até 1000 caracteres.";
  for (const field of ["callerRelationship", "eventLocation", "eventCity", "notes"] as const) {
    if (mentionsCauseOfDeath(form[field])) errors[field] = CAUSE_OF_DEATH_MESSAGE;
  }
  return errors;
}

/** Input do command_open_assistance_request: campos vazios não vão. */
export function buildOpenRequestInput(
  organizationId: string,
  form: OpenRequestForm,
  idempotencyKey: string,
): Record<string, unknown> {
  const input: Record<string, unknown> = {
    organizationId,
    personId: form.personId,
    callerName: form.callerName.trim(),
    eventDate: new Date(form.eventDate).toISOString(),
    eventLocation: form.eventLocation.trim(),
    benefitCodes: [...form.benefitCodes],
    idempotencyKey,
  };
  if (form.subscriptionId) input.subscriptionId = form.subscriptionId;
  const phone = onlyDigits(form.callerPhone);
  if (phone) input.callerPhone = phone;
  if (form.callerRelationship.trim()) input.callerRelationship = form.callerRelationship.trim();
  if (form.eventCity.trim()) input.eventCity = form.eventCity.trim();
  if (form.locationType) input.locationType = form.locationType;
  if (form.notes.trim()) input.notes = form.notes.trim();
  return input;
}

export function newAssistanceKey(): string {
  const random = globalThis.crypto?.randomUUID?.();
  return `assistencia-${random ?? `${Date.now()}-${Math.random().toString(36).slice(2)}`}`;
}

/** Nome de arquivo aceito pelo bucket: letras, números, ponto, hífen e sublinhado. */
export function safeFileName(name: string): string {
  const parts = name.normalize("NFD").replace(/[̀-ͯ]/g, "").split(".");
  const extension = (parts.length > 1 ? parts.pop() : "")?.toLowerCase() ?? "";
  const base = parts
    .join("-")
    .replace(/[^A-Za-z0-9_-]+/g, "-")
    .replace(/^[-_]+|[-_]+$/g, "")
    .slice(0, 80);
  return `${base || "documento"}.${extension}`;
}

export function documentObjectPath(
  organizationId: string,
  requestId: string,
  fileName: string,
  stamp: number = Date.now(),
): string {
  return `${organizationId}/${requestId}/${stamp}-${safeFileName(fileName)}`;
}

const allowedMimeTypes = new Set(["application/pdf", "image/jpeg", "image/png"]);

export function validateDocumentFile(file: { name: string; size: number; type: string }) {
  if (!allowedMimeTypes.has(file.type) || !/\.(pdf|jpe?g|png)$/i.test(file.name)) {
    return "Envie PDF, JPG ou PNG.";
  }
  if (file.size <= 0 || file.size > MAX_DOCUMENT_BYTES)
    return "O arquivo pode ter no máximo 10 MB.";
  return undefined;
}

// ---------------------------------------------------------------------------
// Leitura das respostas do banco
// ---------------------------------------------------------------------------

type Raw = Record<string, unknown>;

function record(value: unknown): Raw {
  return value && typeof value === "object" && !Array.isArray(value) ? (value as Raw) : {};
}

function list(value: unknown): Raw[] {
  return Array.isArray(value) ? (value as unknown[]).map(record) : [];
}

function text(value: unknown, fallback = ""): string {
  if (typeof value === "string") return value;
  if (typeof value === "number") return String(value);
  return fallback;
}

function optional(value: unknown): string | null {
  const result = text(value);
  return result ? result : null;
}

function numberOrNull(value: unknown): number | null {
  if (value === null || value === undefined || value === "") return null;
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : null;
}

function oneOf<T extends string>(value: unknown, allowed: readonly T[], fallback: T): T {
  const code = text(value).toUpperCase();
  return (allowed as readonly string[]).includes(code) ? (code as T) : fallback;
}

const statusCodes = Object.keys(assistanceStatusLabels) as AssistanceStatus[];
const eligibilityCodes = Object.keys(eligibilityLabels) as EligibilityStatus[];
const stepCodes = Object.keys(stepStatusLabels) as StepStatus[];
const providerCodes = Object.keys(providerTypeLabels) as ProviderType[];
const documentCodes = Object.keys(documentTypeLabels) as DocumentType[];
const locationCodes = Object.keys(locationTypeLabels) as LocationType[];

function mapProvider(raw: Raw): AssistanceProvider {
  return {
    id: text(raw.id),
    name: text(raw.name),
    providerType: oneOf(raw.providerType, providerCodes, "OUTRO"),
    phone: optional(raw.phone),
    city: optional(raw.city),
  };
}

export function mapContext(value: unknown): AssistanceContext {
  const data = record(value);
  const settings = record(data.settings);
  const tolerance = numberOrNull(settings.overdueToleranceDays);
  return {
    organizationId: text(data.organizationId),
    moduleEnabled: data.moduleEnabled === true,
    canRead: data.canRead === true,
    canWrite: data.canWrite === true,
    canAuthorizeException: data.canAuthorizeException === true,
    canConfigure: data.canConfigure === true,
    overdueToleranceDays: tolerance,
    tolerancePendingClient: settings.pendingClient !== false || tolerance === null,
    benefits: list(data.benefits)
      .map((item) => ({ code: text(item.code), name: text(item.name) }))
      .filter((item) => item.code),
    steps: list(data.steps).map((item) => ({
      code: text(item.code),
      name: text(item.name),
      description: optional(item.description),
      position: numberOrNull(item.position) ?? 0,
      required: item.required !== false,
      pendingClient: item.pendingClient !== false,
    })),
    providers: list(data.providers).map(mapProvider),
  };
}

export function mapBeneficiaries(value: unknown): BeneficiaryOption[] {
  return list(value).map((item) => ({
    personId: text(item.personId),
    fullName: text(item.fullName, "Sem nome"),
    cpfLast4: optional(item.cpfLast4),
    subscriptionId: text(item.subscriptionId),
    subscriptionStatus: text(item.subscriptionStatus),
    contractNumber: optional(item.contractNumber),
    householdName: optional(item.householdName),
    relationship: optional(item.relationship),
    hasOpenRequest: item.hasOpenRequest === true,
  }));
}

export function mapRequestList(value: unknown): AssistanceListItem[] {
  return list(value).map((item) => ({
    id: text(item.id),
    number: text(item.number),
    status: oneOf(item.status, statusCodes, "OPEN"),
    eligibilityStatus: oneOf(item.eligibilityStatus, eligibilityCodes, "PENDING"),
    personName: text(item.personName, "Sem nome"),
    eventDate: optional(item.eventDate),
    eventCity: optional(item.eventCity),
    openedAt: text(item.openedAt),
    closedAt: optional(item.closedAt),
    benefits: Array.isArray(item.benefits)
      ? (item.benefits as unknown[]).map((name) => text(name)).filter(Boolean)
      : [],
  }));
}

export function mapDetail(value: unknown): AssistanceDetail {
  const data = record(value);
  const person = record(data.person);
  const subscription = record(data.subscription);
  const caller = record(data.caller);
  const eligibility = record(data.eligibility);
  const exception = record(data.exception);
  return {
    id: text(data.id),
    organizationId: text(data.organizationId),
    number: text(data.number),
    status: oneOf(data.status, statusCodes, "OPEN"),
    eligibilityStatus: oneOf(data.eligibilityStatus, eligibilityCodes, "PENDING"),
    denialReason: optional(data.denialReason),
    referenceDate: optional(eligibility.referenceDate),
    overdueToleranceDays: numberOrNull(eligibility.overdueToleranceDays),
    tolerancePendingClient: eligibility.overdueTolerancePendingClient !== false,
    person: {
      id: text(person.id),
      fullName: text(person.fullName, "Sem nome"),
      cpfLast4: optional(person.cpfLast4),
    },
    subscription: {
      id: text(subscription.id),
      status: text(subscription.status),
      contractNumber: optional(subscription.contractNumber),
      householdName: optional(subscription.householdName),
    },
    caller: {
      name: text(caller.name),
      phone: optional(caller.phone),
      relationship: optional(caller.relationship),
    },
    eventDate: optional(data.eventDate),
    eventLocation: optional(data.eventLocation),
    eventCity: optional(data.eventCity),
    locationType: data.locationType ? oneOf(data.locationType, locationCodes, "OUTRO") : null,
    notes: optional(data.notes),
    openedAt: text(data.openedAt),
    openedByName: optional(data.openedByName),
    exception: exception.authorizedAt
      ? {
          authorizedAt: text(exception.authorizedAt),
          authorizedByName: optional(exception.authorizedByName),
          justification: text(exception.justification),
        }
      : null,
    closedAt: optional(data.closedAt),
    closedByName: optional(data.closedByName),
    closureReason: optional(data.closureReason),
    benefits: list(data.benefits).map((item) => ({
      id: text(item.id),
      benefitCode: text(item.benefitCode),
      benefitName: text(item.benefitName),
      status: oneOf(item.status, eligibilityCodes, "PENDING"),
      denialCodes: Array.isArray(item.denialCodes)
        ? (item.denialCodes as unknown[]).map((code) => text(code))
        : [],
      denialReason: optional(item.denialReason),
      waitingPeriodEndsAt: optional(item.waitingPeriodEndsAt),
      exceptionAuthorizedAt: optional(item.exceptionAuthorizedAt),
      exceptionAuthorizedByName: optional(item.exceptionAuthorizedByName),
      exceptionJustification: optional(item.exceptionJustification),
    })),
    steps: list(data.steps).map((item) => ({
      id: text(item.id),
      code: text(item.code),
      name: text(item.name),
      position: numberOrNull(item.position) ?? 0,
      required: item.required !== false,
      status: oneOf(item.status, stepCodes, "PENDING"),
      providerId: optional(item.providerId),
      providerName: optional(item.providerName),
      scheduledAt: optional(item.scheduledAt),
      notes: optional(item.notes),
      completedAt: optional(item.completedAt),
    })),
    documents: list(data.documents).map((item) => ({
      id: text(item.id),
      documentType: oneOf(item.documentType, documentCodes, "OUTRO"),
      objectPath: text(item.objectPath),
      fileName: text(item.fileName),
      mimeType: text(item.mimeType),
      byteSize: numberOrNull(item.byteSize) ?? 0,
      notes: optional(item.notes),
      uploadedAt: text(item.uploadedAt),
      uploadedByName: optional(item.uploadedByName),
    })),
  };
}

// ---------------------------------------------------------------------------
// Chamadas ao banco
// ---------------------------------------------------------------------------

export const ASSISTANCE_PERMISSION_MESSAGE =
  "Você não tem permissão para esta ação na assistência funeral.";

/** Erro do banco em texto para a tela. As mensagens de regra já vêm em português. */
export function toAssistanceError(value: unknown, fallback: string): Error {
  const data = record(value);
  const code = text(data.code);
  const message = value instanceof Error ? value.message : text(data.message);
  if (code === "PGRST202") {
    return new Error("Os comandos da assistência ainda não foram instalados neste banco.");
  }
  // Os comandos da assistência respondem em português; erro técnico do banco
  // (em inglês) vira a mensagem padrão.
  const portuguese =
    /[À-ÿ]/.test(message) ||
    /^(Informe|Escolha|Digite|Envie|Explique|Escreva|Faltam|Nenhum|Etapa|Prestador|Telefone|Tipo|Caminho|Arquivo|Atendimento|Empresa|Lista|Chave|Data|Identificador|Entrada|Nome)\b/.test(
      message,
    );
  if (message.trim() && portuguese) return new Error(message);
  if (code === "42501") return new Error(ASSISTANCE_PERMISSION_MESSAGE);
  return new Error(message.trim() ? message : fallback);
}

async function rpc(
  name: string,
  input: Record<string, unknown>,
  fallback: string,
): Promise<unknown> {
  const response = (await supabase.rpc(name, { input })) as { data: unknown; error: unknown };
  if (response.error) throw toAssistanceError(response.error, fallback);
  return response.data;
}

export async function loadAssistanceContext(tenantSlug: string): Promise<AssistanceContext> {
  if (env.useMocks) return demo.context();
  return mapContext(
    await rpc("assistance_context", { tenantSlug }, "Não foi possível conferir a permissão."),
  );
}

export async function searchBeneficiaries(
  organizationId: string,
  search: string,
): Promise<BeneficiaryOption[]> {
  if (env.useMocks) return demo.search(search);
  return mapBeneficiaries(
    await rpc(
      "query_assistance_beneficiaries",
      { organizationId, search },
      "Não foi possível buscar o beneficiário.",
    ),
  );
}

export async function loadAssistanceRequests(
  organizationId: string,
): Promise<AssistanceListItem[]> {
  if (env.useMocks) return demo.list();
  return mapRequestList(
    await rpc(
      "query_assistance_requests",
      { organizationId },
      "Não foi possível carregar os atendimentos.",
    ),
  );
}

export async function loadAssistanceRequest(requestId: string): Promise<AssistanceDetail> {
  if (env.useMocks) return demo.detail(requestId);
  return mapDetail(
    await rpc("query_assistance_request", { requestId }, "Não foi possível abrir o atendimento."),
  );
}

export async function openAssistanceRequest(
  input: Record<string, unknown>,
): Promise<{ id: string; status: AssistanceStatus }> {
  if (env.useMocks) return demo.open(input);
  const data = record(
    await rpc("command_open_assistance_request", input, "Não foi possível abrir o atendimento."),
  );
  return { id: text(data.id), status: oneOf(data.status, statusCodes, "OPEN") };
}

export async function checkEligibility(requestId: string): Promise<void> {
  if (env.useMocks) return demo.check(requestId);
  await rpc(
    "command_check_assistance_eligibility",
    { requestId },
    "Não foi possível conferir o direito.",
  );
}

export async function authorizeException(requestId: string, justification: string): Promise<void> {
  if (env.useMocks) return demo.authorize(requestId, justification);
  await rpc(
    "command_authorize_assistance_exception",
    { requestId, justification: justification.trim() },
    "Não foi possível autorizar a exceção.",
  );
}

export interface StepUpdate {
  requestId: string;
  stepId: string;
  status: StepStatus;
  providerId: string | null;
  notes: string;
}

export async function updateStep(update: StepUpdate): Promise<void> {
  if (env.useMocks) return demo.updateStep(update);
  await rpc(
    "command_update_assistance_step",
    {
      requestId: update.requestId,
      stepId: update.stepId,
      status: update.status,
      providerId: update.providerId ?? "",
      notes: update.notes.trim(),
    },
    "Não foi possível salvar a etapa.",
  );
}

export async function registerProvider(
  organizationId: string,
  provider: { name: string; providerType: ProviderType; phone: string; city: string },
): Promise<AssistanceProvider> {
  if (env.useMocks) return demo.registerProvider(provider);
  const data = record(
    await rpc(
      "command_register_assistance_provider",
      {
        organizationId,
        name: provider.name.trim(),
        providerType: provider.providerType,
        phone: onlyDigits(provider.phone),
        city: provider.city.trim(),
      },
      "Não foi possível cadastrar o prestador.",
    ),
  );
  return mapProvider({ ...data, phone: onlyDigits(provider.phone), city: provider.city.trim() });
}

export async function uploadAssistanceDocument(input: {
  organizationId: string;
  requestId: string;
  documentType: DocumentType;
  file: File;
  notes: string;
}): Promise<void> {
  const fileError = validateDocumentFile(input.file);
  if (fileError) throw new Error(fileError);
  if (mentionsCauseOfDeath(input.notes)) throw new Error(CAUSE_OF_DEATH_MESSAGE);
  if (env.useMocks) return demo.attach(input);
  const path = documentObjectPath(input.organizationId, input.requestId, input.file.name);
  const upload = await supabase.storage
    .from(ASSISTANCE_BUCKET)
    .upload(path, input.file, { contentType: input.file.type, upsert: false });
  if (upload.error) throw new Error("Não foi possível enviar o arquivo. Tente de novo.");
  await rpc(
    "command_attach_assistance_document",
    {
      requestId: input.requestId,
      objectPath: path,
      documentType: input.documentType,
      fileName: input.file.name.slice(0, 200),
      notes: input.notes.trim(),
    },
    "Arquivo enviado, mas não foi possível registrá-lo no atendimento.",
  );
}

export async function documentLink(objectPath: string): Promise<string> {
  if (env.useMocks) throw new Error("Na demonstração os arquivos não são guardados.");
  const response = await supabase.storage.from(ASSISTANCE_BUCKET).createSignedUrl(objectPath, 120);
  if (response.error) throw new Error("Não foi possível abrir o arquivo.");
  return response.data.signedUrl;
}

export async function closeAssistanceRequest(
  requestId: string,
  outcome: "COMPLETED" | "CANCELLED",
  reason: string,
): Promise<void> {
  if (env.useMocks) return demo.close(requestId, outcome, reason);
  await rpc(
    "command_close_assistance_request",
    { requestId, outcome, reason: reason.trim() },
    "Não foi possível encerrar o atendimento.",
  );
}

// Configuração (frente J3): etapas e tolerância de atraso, só administrador.
// Na demonstração a tela de configuração não grava nada.

export interface AssistanceStepConfig {
  code: string;
  name: string;
  description: string;
  required: boolean;
}

export async function configureAssistanceSteps(
  organizationId: string,
  steps: AssistanceStepConfig[],
  clientConfirmed: boolean,
): Promise<void> {
  if (env.useMocks) throw new Error("Na demonstração a configuração não é gravada.");
  await rpc(
    "command_configure_assistance_steps",
    {
      organizationId,
      clientConfirmed,
      steps: steps.map((step) => ({
        code: step.code,
        name: step.name.trim(),
        description: step.description.trim(),
        required: step.required,
        active: true,
      })),
    },
    "Não foi possível salvar as etapas.",
  );
}

export async function updateAssistanceSettings(
  organizationId: string,
  overdueToleranceDays: number | null,
  clientConfirmed: boolean,
): Promise<void> {
  if (env.useMocks) throw new Error("Na demonstração a configuração não é gravada.");
  await rpc(
    "command_update_assistance_settings",
    {
      organizationId,
      clientConfirmed,
      overdueToleranceDays: overdueToleranceDays === null ? "" : String(overdueToleranceDays),
    },
    "Não foi possível salvar a tolerância de atraso.",
  );
}

// ---------------------------------------------------------------------------
// Demonstração (dados fictícios, só na memória)
// ---------------------------------------------------------------------------

interface DemoBeneficiary extends BeneficiaryOption {
  /** Dias até o fim da carência de cada benefício (negativo = já cumprida). */
  waitingDays: Record<string, number>;
  overdueSince: number | null;
}

const DEMO_ORG = "00000000-0000-4000-8000-00000000a000";
const DAY = 86_400_000;

const demoBenefits = [
  { code: "FUNERAL_ASSISTANCE", name: "Assistência Funeral" },
  { code: "TRANSFER", name: "Translado" },
  { code: "CREMATION", name: "Cremação" },
  { code: "BURIAL", name: "Sepultamento" },
];

const demoSteps: AssistanceStepTemplate[] = [
  {
    code: "RECEBER_CHAMADO",
    name: "Receber o chamado",
    description: "Registrar quem chamou, local e data do óbito.",
    position: 1,
    required: true,
    pendingClient: true,
  },
  {
    code: "CONFERIR_DOCUMENTOS",
    name: "Conferir documentos",
    description: "Certidão de óbito e documentos do falecido e do responsável.",
    position: 2,
    required: true,
    pendingClient: true,
  },
  {
    code: "ACIONAR_PRESTADOR",
    name: "Acionar prestador",
    description: "Funerária, translado, crematório ou cemitério.",
    position: 3,
    required: true,
    pendingClient: true,
  },
  {
    code: "REALIZAR_SERVICO",
    name: "Realizar o serviço",
    description: "Velório, sepultamento ou cremação, conforme o plano.",
    position: 4,
    required: true,
    pendingClient: true,
  },
  {
    code: "CONFIRMAR_COM_FAMILIA",
    name: "Confirmar com a família",
    description: "Retorno à família depois do serviço.",
    position: 5,
    required: false,
    pendingClient: true,
  },
];

function initialDemoBeneficiaries(): DemoBeneficiary[] {
  return [
    {
      personId: "00000000-0000-4000-8000-00000000a101",
      fullName: "Maria Exemplo da Silva",
      cpfLast4: "0101",
      subscriptionId: "00000000-0000-4000-8000-00000000a201",
      subscriptionStatus: "ACTIVE",
      contractNumber: "CON-000101",
      householdName: "Família Exemplo",
      relationship: "TITULAR",
      hasOpenRequest: false,
      waitingDays: { FUNERAL_ASSISTANCE: -200, TRANSFER: -200, CREMATION: -200, BURIAL: -200 },
      overdueSince: null,
    },
    {
      personId: "00000000-0000-4000-8000-00000000a102",
      fullName: "João Fictício Souza",
      cpfLast4: "0202",
      subscriptionId: "00000000-0000-4000-8000-00000000a202",
      subscriptionStatus: "WAITING_CARENCY",
      contractNumber: "CON-000102",
      householdName: "Família Fictícia",
      relationship: "TITULAR",
      hasOpenRequest: false,
      waitingDays: { FUNERAL_ASSISTANCE: -5, TRANSFER: 40, CREMATION: 40, BURIAL: -5 },
      overdueSince: null,
    },
    {
      personId: "00000000-0000-4000-8000-00000000a103",
      fullName: "Ana Demonstração Lima",
      cpfLast4: "0303",
      subscriptionId: "00000000-0000-4000-8000-00000000a203",
      subscriptionStatus: "ACTIVE",
      contractNumber: "CON-000103",
      householdName: "Família Demonstração",
      relationship: "DEPENDENTE",
      hasOpenRequest: false,
      waitingDays: { FUNERAL_ASSISTANCE: -300, TRANSFER: -300, CREMATION: -300, BURIAL: -300 },
      overdueSince: 25,
    },
  ];
}

interface DemoState {
  beneficiaries: DemoBeneficiary[];
  providers: AssistanceProvider[];
  requests: AssistanceDetail[];
  sequence: number;
}

function initialDemoState(): DemoState {
  return {
    beneficiaries: initialDemoBeneficiaries(),
    providers: [
      {
        id: "00000000-0000-4000-8000-00000000a301",
        name: "Funerária Exemplo",
        providerType: "FUNERARIA",
        phone: "5130000000",
        city: "Cidade Exemplo",
      },
    ],
    requests: [],
    sequence: 0,
  };
}

let demoState = initialDemoState();

export function resetDemoAssistance() {
  demoState = initialDemoState();
}

function clone<T>(value: T): T {
  return JSON.parse(JSON.stringify(value)) as T;
}

function brDate(time: number): string {
  return new Date(time).toLocaleDateString("pt-BR", { timeZone: "UTC" });
}

function findDemoRequest(requestId: string): AssistanceDetail {
  const request = demoState.requests.find((item) => item.id === requestId);
  if (!request) throw new Error("Atendimento não encontrado.");
  return request;
}

function demoEvaluate(request: AssistanceDetail) {
  const person = demoState.beneficiaries.find((item) => item.personId === request.person.id);
  const eventTime = request.eventDate ? new Date(request.eventDate).getTime() : Date.now();
  const base: Array<[string, string]> = [];
  if (person?.overdueSince) {
    base.push([
      "INVOICE_OVERDUE",
      `Há 1 fatura(s) em atraso; a mais antiga venceu em ${brDate(Date.now() - person.overdueSince * DAY)}.`,
    ]);
  }
  let anyDenied = false;
  let anyException = false;
  const reasons: string[] = [];
  for (const benefit of request.benefits) {
    const found = [...base];
    const days = person?.waitingDays[benefit.benefitCode];
    let ends: string | null = null;
    if (days === undefined) {
      found.push(["BENEFIT_NOT_IN_PLAN", `${benefit.benefitName} não faz parte do plano.`]);
    } else {
      const endsAt = Date.now() + days * DAY;
      ends = new Date(endsAt).toISOString().slice(0, 10);
      if (eventTime < endsAt) {
        found.push([
          "WAITING_PERIOD",
          `Carência de ${benefit.benefitName} não cumprida na data do óbito: termina em ${brDate(endsAt)}.`,
        ]);
      }
    }
    const codes = found.map(([code]) => code);
    benefit.denialCodes = codes;
    benefit.denialReason = found.map(([, message]) => message).join(" ") || null;
    benefit.waitingPeriodEndsAt = ends;
    if (codes.length === 0) benefit.status = "ELIGIBLE";
    else if (benefit.exceptionAuthorizedAt) {
      benefit.status = "EXCEPTION_AUTHORIZED";
      anyException = true;
    } else {
      benefit.status = "DENIED";
      anyDenied = true;
      reasons.push(...found.map(([, message]) => message));
    }
  }
  request.eligibilityStatus = anyDenied
    ? "DENIED"
    : anyException
      ? "EXCEPTION_AUTHORIZED"
      : "ELIGIBLE";
  if (canRecheck(request.status)) request.status = anyDenied ? "DENIED" : "AUTHORIZED";
  request.denialReason = anyDenied ? [...new Set(reasons)].join(" ") : null;
  request.referenceDate = new Date(eventTime).toISOString().slice(0, 10);
}

function demoAssertOpen(request: AssistanceDetail) {
  if (isClosed(request.status)) throw new Error("O atendimento já foi encerrado.");
}

const demo = {
  context(): AssistanceContext {
    return {
      organizationId: DEMO_ORG,
      moduleEnabled: true,
      canRead: true,
      canWrite: true,
      canAuthorizeException: true,
      canConfigure: true,
      overdueToleranceDays: null,
      tolerancePendingClient: true,
      benefits: clone(demoBenefits),
      steps: clone(demoSteps),
      providers: clone(demoState.providers),
    };
  },
  search(search: string): BeneficiaryOption[] {
    const term = search.trim().toLowerCase();
    if (term.length < 2) throw new Error("Digite ao menos 2 letras do nome.");
    return clone(
      demoState.beneficiaries
        .filter((item) => item.fullName.toLowerCase().includes(term) || item.cpfLast4 === term)
        .map((item) => ({
          ...item,
          hasOpenRequest: demoState.requests.some(
            (request) => request.person.id === item.personId && request.status !== "CANCELLED",
          ),
        })),
    );
  },
  list(): AssistanceListItem[] {
    return demoState.requests
      .map((request) => ({
        id: request.id,
        number: request.number,
        status: request.status,
        eligibilityStatus: request.eligibilityStatus,
        personName: request.person.fullName,
        eventDate: request.eventDate,
        eventCity: request.eventCity,
        openedAt: request.openedAt,
        closedAt: request.closedAt,
        benefits: request.benefits.map((benefit) => benefit.benefitName),
      }))
      .reverse();
  },
  detail(requestId: string): AssistanceDetail {
    return clone(findDemoRequest(requestId));
  },
  open(input: Record<string, unknown>): { id: string; status: AssistanceStatus } {
    const person = demoState.beneficiaries.find((item) => item.personId === input.personId);
    if (!person) throw new Error("A pessoa não é beneficiária de um plano funeral desta empresa.");
    if (
      demoState.requests.some(
        (item) => item.person.id === person.personId && item.status !== "CANCELLED",
      )
    ) {
      throw new Error("Já existe um atendimento para esta pessoa.");
    }
    demoState.sequence += 1;
    const id = `00000000-0000-4000-8000-${String(900000000000 + demoState.sequence)}`;
    const codes = Array.isArray(input.benefitCodes)
      ? (input.benefitCodes as unknown[]).map((code) => text(code))
      : [];
    const request: AssistanceDetail = {
      id,
      organizationId: DEMO_ORG,
      number: `ATE-${String(demoState.sequence).padStart(6, "0")}`,
      status: "OPEN",
      eligibilityStatus: "PENDING",
      denialReason: null,
      referenceDate: null,
      overdueToleranceDays: null,
      tolerancePendingClient: true,
      person: { id: person.personId, fullName: person.fullName, cpfLast4: person.cpfLast4 },
      subscription: {
        id: person.subscriptionId,
        status: person.subscriptionStatus,
        contractNumber: person.contractNumber,
        householdName: person.householdName,
      },
      caller: {
        name: text(input.callerName),
        phone: optional(input.callerPhone),
        relationship: optional(input.callerRelationship),
      },
      eventDate: optional(input.eventDate),
      eventLocation: optional(input.eventLocation),
      eventCity: optional(input.eventCity),
      locationType: input.locationType ? oneOf(input.locationType, locationCodes, "OUTRO") : null,
      notes: optional(input.notes),
      openedAt: new Date().toISOString(),
      openedByName: "Atendente Demonstração",
      exception: null,
      closedAt: null,
      closedByName: null,
      closureReason: null,
      benefits: demoBenefits
        .filter((benefit) => codes.includes(benefit.code))
        .map((benefit, index) => ({
          id: `${id}-b${index}`,
          benefitCode: benefit.code,
          benefitName: benefit.name,
          status: "PENDING",
          denialCodes: [],
          denialReason: null,
          waitingPeriodEndsAt: null,
          exceptionAuthorizedAt: null,
          exceptionAuthorizedByName: null,
          exceptionJustification: null,
        })),
      steps: demoSteps.map((step) => ({
        id: `${id}-s${step.position}`,
        code: step.code,
        name: step.name,
        position: step.position,
        required: step.required,
        status: "PENDING",
        providerId: null,
        providerName: null,
        scheduledAt: null,
        notes: null,
        completedAt: null,
      })),
      documents: [],
    };
    demoEvaluate(request);
    demoState.requests.push(request);
    return { id, status: request.status };
  },
  check(requestId: string) {
    const request = findDemoRequest(requestId);
    if (!canRecheck(request.status)) {
      throw new Error(
        "O atendimento já está em andamento ou encerrado; a conferência não muda mais.",
      );
    }
    demoEvaluate(request);
  },
  authorize(requestId: string, justification: string) {
    const request = findDemoRequest(requestId);
    if (request.status !== "DENIED")
      throw new Error("Só cabe exceção em atendimento com direito negado.");
    const reason = justification.trim();
    if (reason.length < 10)
      throw new Error("Escreva a justificativa da exceção (ao menos 10 caracteres).");
    if (mentionsCauseOfDeath(reason)) throw new Error(CAUSE_OF_DEATH_MESSAGE);
    const now = new Date().toISOString();
    for (const benefit of request.benefits) {
      if (benefit.status !== "DENIED") continue;
      benefit.exceptionAuthorizedAt = now;
      benefit.exceptionAuthorizedByName = "Administrador Demonstração";
      benefit.exceptionJustification = reason;
    }
    request.exception = {
      authorizedAt: now,
      authorizedByName: "Administrador Demonstração",
      justification: reason,
    };
    demoEvaluate(request);
  },
  updateStep(update: StepUpdate) {
    const request = findDemoRequest(update.requestId);
    demoAssertOpen(request);
    if (!stepsEditable(request.status)) {
      throw new Error("As etapas só andam depois do direito confirmado ou da exceção autorizada.");
    }
    const step = request.steps.find((item) => item.id === update.stepId);
    if (!step) throw new Error("Etapa não encontrada neste atendimento.");
    const notes = update.notes.trim();
    if (mentionsCauseOfDeath(notes)) throw new Error(CAUSE_OF_DEATH_MESSAGE);
    if (update.status === "SKIPPED" && step.required && !notes && !step.notes) {
      throw new Error("Explique na observação por que a etapa obrigatória foi pulada.");
    }
    const provider = demoState.providers.find((item) => item.id === update.providerId);
    step.status = update.status;
    step.providerId = provider?.id ?? null;
    step.providerName = provider?.name ?? null;
    step.notes = notes || null;
    step.completedAt =
      update.status === "DONE" || update.status === "SKIPPED" ? new Date().toISOString() : null;
    if (request.status === "AUTHORIZED") request.status = "IN_PROGRESS";
  },
  registerProvider(provider: {
    name: string;
    providerType: ProviderType;
    phone: string;
    city: string;
  }) {
    const name = provider.name.trim();
    if (name.length < 2) throw new Error("Informe o nome do prestador.");
    const existing = demoState.providers.find(
      (item) => item.name.toLowerCase() === name.toLowerCase(),
    );
    if (existing) return clone(existing);
    const created: AssistanceProvider = {
      id: `00000000-0000-4000-8000-${String(800000000000 + demoState.providers.length + 1)}`,
      name,
      providerType: provider.providerType,
      phone: onlyDigits(provider.phone) || null,
      city: provider.city.trim() || null,
    };
    demoState.providers.push(created);
    return clone(created);
  },
  attach(input: { requestId: string; documentType: DocumentType; file: File; notes: string }) {
    const request = findDemoRequest(input.requestId);
    demoAssertOpen(request);
    request.documents.push({
      id: `${request.id}-d${request.documents.length + 1}`,
      documentType: input.documentType,
      objectPath: documentObjectPath(request.organizationId, request.id, input.file.name),
      fileName: input.file.name,
      mimeType: input.file.type,
      byteSize: input.file.size,
      notes: input.notes.trim() || null,
      uploadedAt: new Date().toISOString(),
      uploadedByName: "Atendente Demonstração",
    });
  },
  close(requestId: string, outcome: "COMPLETED" | "CANCELLED", reason: string) {
    const request = findDemoRequest(requestId);
    demoAssertOpen(request);
    const text = reason.trim();
    if (mentionsCauseOfDeath(text)) throw new Error(CAUSE_OF_DEATH_MESSAGE);
    if (outcome === "CANCELLED" && text.length < 5)
      throw new Error("Informe o motivo do cancelamento.");
    if (outcome === "COMPLETED") {
      if (!stepsEditable(request.status)) {
        throw new Error(
          "Só conclui o atendimento com o direito confirmado ou a exceção autorizada.",
        );
      }
      const pending = request.steps.filter(
        (step) => step.required && step.status !== "DONE" && step.status !== "SKIPPED",
      ).length;
      if (pending > 0) {
        throw new Error(`Faltam ${pending} etapa(s) obrigatória(s) para concluir o atendimento.`);
      }
    }
    request.status = outcome;
    request.closedAt = new Date().toISOString();
    request.closedByName = "Atendente Demonstração";
    request.closureReason = text || null;
  },
};
