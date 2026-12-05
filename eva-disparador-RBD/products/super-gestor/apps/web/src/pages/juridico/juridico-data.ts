import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { invokeAssetOperation } from "../../lib/asset-operations";
import { gestorBucket } from "../../lib/edge-functions";
import { env } from "../../lib/env";
import { resolveOrganizationId } from "../../lib/payment-settings";
import { supabase } from "../../lib/supabase";
import {
  successFeeCents,
  previewInstallments,
  type LegalAdjustmentIndex,
  type LegalClientType,
  type LegalDocumentCategory,
  type LegalFeeType,
  type LegalMatterStatus,
  type LegalPracticeArea,
} from "./juridico-rules";

/**
 * Vertical jurídica: lê as tabelas gestor.legal_* (RLS por escritório e cargo)
 * e grava só pelos comandos command_legal_*. O cliente nasce na counterparty
 * (Edge Function asset-operations, ação upsert-counterparty), que cifra CPF/CNPJ
 * e contato; a tela nunca recebe o documento completo. Documentos do caso ficam
 * no bucket privado gestor-legal-documents, pasta <organização>/<caso>/.
 */

export const LEGAL_DOCUMENTS_BUCKET = gestorBucket("legal-documents");
export const DOCUMENT_URL_TTL_SECONDS = 300;

export interface LegalClient {
  id: string;
  clientType: LegalClientType;
  displayName: string;
  identifierLast4: string | null;
  status: "ACTIVE" | "INACTIVE";
  createdAt: string;
}

export interface LegalMatter {
  id: string;
  clientId: string;
  number: string;
  title: string;
  practiceArea: LegalPracticeArea;
  status: LegalMatterStatus;
  openedAt: string;
}

export interface LegalFeeAgreement {
  id: string;
  matterId: string;
  number: string;
  feeType: LegalFeeType;
  totalAmountCents: bigint | null;
  installmentCount: number;
  firstDueDate: string | null;
  successBasisPoints: number | null;
  successBaseAmountCents: bigint | null;
  adjustmentIndex: LegalAdjustmentIndex | null;
  status: string;
}

export interface LegalFeeInstallment {
  id: string;
  feeAgreementId: string;
  sequence: number;
  kind: "INSTALLMENT" | "SUCCESS";
  dueDate: string;
  amountCents: bigint;
  receivableObligationId: string;
  paymentStatus: string | null;
  paidAmountCents: bigint;
}

export interface LegalDocument {
  id: string;
  matterId: string;
  category: LegalDocumentCategory;
  objectPath: string;
  fileName: string;
  byteSize: number;
  createdAt: string;
}

export interface NewClientInput {
  clientType: LegalClientType;
  displayName: string;
  identifier: string;
  billingEmail: string;
  billingPhone: string;
}

export interface NewMatterInput {
  clientId: string;
  title: string;
  practiceArea: LegalPracticeArea;
  description?: string;
}

export interface NewFeeAgreementInput {
  matterId: string;
  feeType: LegalFeeType;
  totalAmountCents?: string;
  installmentCount?: number;
  firstDueDate?: string;
  successBasisPoints?: number;
  adjustmentIndex?: LegalAdjustmentIndex | "";
  notes?: string;
}

export interface JuridicoRepository {
  clients(organizationId: string): Promise<LegalClient[]>;
  matters(organizationId: string): Promise<LegalMatter[]>;
  feeAgreements(organizationId: string): Promise<LegalFeeAgreement[]>;
  installments(organizationId: string): Promise<LegalFeeInstallment[]>;
  documents(organizationId: string, matterId: string): Promise<LegalDocument[]>;
  createClient(tenantSlug: string, organizationId: string, input: NewClientInput): Promise<string>;
  createMatter(organizationId: string, input: NewMatterInput): Promise<string>;
  createFeeAgreement(organizationId: string, input: NewFeeAgreementInput): Promise<string>;
  generateInstallments(organizationId: string, feeAgreementId: string): Promise<void>;
  setSuccessBase(
    organizationId: string,
    feeAgreementId: string,
    baseAmountCents: string,
    dueDate: string,
  ): Promise<void>;
  issueCharge(
    organizationId: string,
    installment: Pick<LegalFeeInstallment, "id" | "receivableObligationId" | "dueDate">,
    method: "PIX" | "BOLETO",
  ): Promise<void>;
  uploadDocument(
    organizationId: string,
    matterId: string,
    file: File,
    fileName: string,
    category: LegalDocumentCategory,
  ): Promise<void>;
  documentUrl(objectPath: string): Promise<string>;
}

// ---------------------------------------------------------------------------
// Conversão das linhas
// ---------------------------------------------------------------------------

type Row = Record<string, unknown>;

function text(value: unknown): string | null {
  if (value === null || value === undefined || value === "") return null;
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "bigint") return String(value);
  return null;
}

function cents(value: unknown): bigint | null {
  const raw = text(value);
  return raw !== null && /^-?\d+$/.test(raw) ? BigInt(raw) : null;
}

function integer(value: unknown): number | null {
  const raw = text(value);
  if (raw === null) return null;
  const parsed = Number(raw);
  return Number.isFinite(parsed) ? Math.trunc(parsed) : null;
}

export function mapClientRow(row: Row): LegalClient {
  return {
    id: text(row.id) ?? "",
    clientType: text(row.client_type) === "PF" ? "PF" : "PJ",
    displayName: text(row.display_name) ?? "",
    identifierLast4: text(row.identifier_last4),
    status: text(row.status) === "INACTIVE" ? "INACTIVE" : "ACTIVE",
    createdAt: text(row.created_at) ?? "",
  };
}

export function mapMatterRow(row: Row): LegalMatter {
  return {
    id: text(row.id) ?? "",
    clientId: text(row.client_id) ?? "",
    number: text(row.number) ?? "",
    title: text(row.title) ?? "",
    practiceArea: (text(row.practice_area) ?? "OUTRO") as LegalPracticeArea,
    status: (text(row.status) ?? "OPEN") as LegalMatterStatus,
    openedAt: (text(row.opened_at) ?? "").slice(0, 10),
  };
}

export function mapFeeAgreementRow(row: Row): LegalFeeAgreement {
  return {
    id: text(row.id) ?? "",
    matterId: text(row.matter_id) ?? "",
    number: text(row.number) ?? "",
    feeType: (text(row.fee_type) ?? "FIXED") as LegalFeeType,
    totalAmountCents: cents(row.total_amount_cents),
    installmentCount: integer(row.installment_count) ?? 1,
    firstDueDate: text(row.first_due_date)?.slice(0, 10) ?? null,
    successBasisPoints: integer(row.success_basis_points),
    successBaseAmountCents: cents(row.success_base_amount_cents),
    adjustmentIndex: text(row.adjustment_index) as LegalAdjustmentIndex | null,
    status: text(row.status) ?? "DRAFT",
  };
}

export function mapInstallmentRow(row: Row): LegalFeeInstallment {
  return {
    id: text(row.id) ?? "",
    feeAgreementId: text(row.fee_agreement_id) ?? "",
    sequence: integer(row.sequence) ?? 1,
    kind: text(row.installment_kind) === "SUCCESS" ? "SUCCESS" : "INSTALLMENT",
    dueDate: (text(row.due_date) ?? "").slice(0, 10),
    amountCents: cents(row.amount_cents) ?? 0n,
    receivableObligationId: text(row.receivable_obligation_id) ?? "",
    paymentStatus: text(row.payment_status),
    paidAmountCents: cents(row.paid_amount_cents) ?? 0n,
  };
}

function mapDocumentRow(row: Row): LegalDocument {
  return {
    id: text(row.id) ?? "",
    matterId: text(row.matter_id) ?? "",
    category: (text(row.category) ?? "OUTRO") as LegalDocumentCategory,
    objectPath: text(row.object_path) ?? "",
    fileName: text(row.file_name) ?? "",
    byteSize: integer(row.byte_size) ?? 0,
    createdAt: text(row.created_at) ?? "",
  };
}

// Mensagens do banco (inglês, técnicas) viram texto para a equipe.
const COMMAND_ERRORS: ReadonlyArray<[RegExp, string]> = [
  [/permission|permiss|42501/i, "Seu cargo não permite esta ação neste escritório."],
  [/success base already informed/i, "O valor-base do êxito já foi informado."],
  [/success fee needs the base/i, "Informe o valor-base antes de cobrar o êxito."],
  [/counterparty not found|legal client not found/i, "Cliente não encontrado neste escritório."],
  [/legal matter not found/i, "Caso não encontrado neste escritório."],
  [/fee agreement not found/i, "Contrato de honorários não encontrado."],
  [/receivable is not open|no open balance/i, "Esta parcela não tem saldo em aberto."],
  [/check constraint|23514/i, "Confira os valores do contrato (tipo, valor e parcelas)."],
];

export function friendlyCommandError(error: unknown, fallback: string): Error {
  const raw =
    error instanceof Error
      ? error.message
      : typeof error === "object" && error && "message" in error
        ? (error as { message?: unknown }).message
        : "";
  const message = typeof raw === "string" ? raw : "";
  const known = COMMAND_ERRORS.find(([pattern]) => pattern.test(message));
  return new Error(known ? known[1] : fallback);
}

// ---------------------------------------------------------------------------
// Supabase
// ---------------------------------------------------------------------------

async function rpc(name: string, input: Record<string, unknown>, fallback: string) {
  const { data, error } = (await supabase.rpc(name, { input })) as {
    data: unknown;
    error: unknown;
  };
  if (error) throw friendlyCommandError(error, fallback);
  return (data ?? {}) as Row;
}

async function select(
  table: string,
  columns: string,
  organizationId: string,
  order: string,
  fallback: string,
  filter?: [string, string],
): Promise<Row[]> {
  let query = supabase.from(table).select(columns).eq("organization_id", organizationId);
  if (filter) query = query.eq(filter[0], filter[1]);
  const { data, error } = await query.order(order, { ascending: true });
  if (error) throw new Error(fallback);
  return (data ?? []) as unknown as Row[];
}

export const supabaseJuridicoRepository: JuridicoRepository = {
  async clients(organizationId) {
    const rows = await select(
      "legal_clients",
      "id, client_type, display_name, identifier_last4, status, created_at",
      organizationId,
      "display_name",
      "Não foi possível carregar os clientes.",
    );
    return rows.map(mapClientRow);
  },
  async matters(organizationId) {
    const rows = await select(
      "legal_matters",
      "id, client_id, number, title, practice_area, status, opened_at",
      organizationId,
      "number",
      "Não foi possível carregar os casos.",
    );
    return rows.map(mapMatterRow);
  },
  async feeAgreements(organizationId) {
    const rows = await select(
      "legal_fee_agreements",
      "id, matter_id, number, fee_type, total_amount_cents, installment_count, first_due_date, success_basis_points, success_base_amount_cents, adjustment_index, status",
      organizationId,
      "number",
      "Não foi possível carregar os honorários.",
    );
    return rows.map(mapFeeAgreementRow);
  },
  async installments(organizationId) {
    const rows = await select(
      "app_legal_fee_installments",
      "id, fee_agreement_id, sequence, installment_kind, due_date, amount_cents, receivable_obligation_id, payment_status, paid_amount_cents",
      organizationId,
      "due_date",
      "Não foi possível carregar as parcelas.",
    );
    return rows.map(mapInstallmentRow);
  },
  async documents(organizationId, matterId) {
    const rows = await select(
      "legal_documents",
      "id, matter_id, category, object_path, file_name, byte_size, created_at",
      organizationId,
      "created_at",
      "Não foi possível carregar os documentos.",
      ["matter_id", matterId],
    );
    return rows.map(mapDocumentRow);
  },
  async createClient(tenantSlug, organizationId, input) {
    const response = await invokeAssetOperation<{ result?: { counterpartyId?: string } }>(
      "upsert-counterparty",
      tenantSlug,
      {
        organizationId,
        displayName: input.displayName.trim(),
        legalName: input.clientType === "PJ" ? input.displayName.trim() : "",
        identifier: input.identifier.replace(/\D/g, ""),
        billingEmail: input.billingEmail.trim().toLowerCase(),
        billingPhone: input.billingPhone.replace(/\D/g, ""),
        status: "ACTIVE",
        metadata: { vertical: "juridico" },
      },
    ).catch((error: unknown) => {
      throw friendlyCommandError(error, "Não foi possível cadastrar o cliente.");
    });
    const counterpartyId = response.result?.counterpartyId;
    if (!counterpartyId) throw new Error("Não foi possível cadastrar o cliente.");
    const result = await rpc(
      "command_legal_upsert_client",
      { organizationId, counterpartyId },
      "Não foi possível cadastrar o cliente.",
    );
    return text(result.clientId) ?? "";
  },
  async createMatter(organizationId, input) {
    const result = await rpc(
      "command_legal_upsert_matter",
      { organizationId, ...input },
      "Não foi possível abrir o caso.",
    );
    return text(result.matterId) ?? "";
  },
  async createFeeAgreement(organizationId, input) {
    const result = await rpc(
      "command_legal_create_fee_agreement",
      {
        organizationId,
        matterId: input.matterId,
        feeType: input.feeType,
        totalAmountCents: input.totalAmountCents ?? "",
        installmentCount: input.installmentCount ?? 1,
        firstDueDate: input.firstDueDate ?? "",
        successBasisPoints: input.successBasisPoints ?? "",
        adjustmentIndex: input.adjustmentIndex ?? "",
        notes: input.notes ?? "",
      },
      "Não foi possível criar o contrato de honorários.",
    );
    return text(result.feeAgreementId) ?? "";
  },
  async generateInstallments(organizationId, feeAgreementId) {
    await rpc(
      "command_legal_generate_installments",
      { organizationId, feeAgreementId },
      "Não foi possível gerar as parcelas.",
    );
  },
  async setSuccessBase(organizationId, feeAgreementId, baseAmountCents, dueDate) {
    await rpc(
      "command_legal_set_success_base",
      { organizationId, feeAgreementId, baseAmountCents, dueDate },
      "Não foi possível registrar o valor-base.",
    );
  },
  async issueCharge(organizationId, installment, method) {
    // Pipeline existente do motor universal; a chave fixa por parcela e meio evita
    // cobrança dupla em clique repetido.
    await rpc(
      "command_create_universal_charge",
      {
        organizationId,
        receivableObligationId: installment.receivableObligationId,
        method,
        chargeDueDate: installment.dueDate,
        idempotencyKey: `legal-fee:${installment.id}:${method}`,
      },
      "Não foi possível gerar a cobrança.",
    );
  },
  async uploadDocument(organizationId, matterId, file, fileName, category) {
    const objectPath = `${organizationId}/${matterId}/${fileName}`;
    const { error: uploadError } = await supabase.storage
      .from(LEGAL_DOCUMENTS_BUCKET)
      .upload(objectPath, file, { contentType: file.type, upsert: false });
    if (uploadError) throw new Error("Não foi possível enviar o documento.");
    await rpc(
      "command_legal_register_document",
      {
        organizationId,
        matterId,
        objectPath,
        fileName: file.name.slice(0, 200),
        mimeType: file.type,
        byteSize: String(file.size),
        category,
      },
      "Não foi possível registrar o documento.",
    );
  },
  async documentUrl(objectPath) {
    const { data, error } = await supabase.storage
      .from(LEGAL_DOCUMENTS_BUCKET)
      .createSignedUrl(objectPath, DOCUMENT_URL_TTL_SECONDS);
    if (error || !data?.signedUrl) throw new Error("Não foi possível abrir o documento.");
    return data.signedUrl;
  },
};

// ---------------------------------------------------------------------------
// Demonstração (VITE_USE_MOCKS): dados fictícios em memória
// ---------------------------------------------------------------------------

interface DemoStore {
  clients: LegalClient[];
  matters: LegalMatter[];
  fees: LegalFeeAgreement[];
  installments: LegalFeeInstallment[];
  documents: LegalDocument[];
}

function demoId(prefix: string): string {
  return `${prefix}-${Math.random().toString(36).slice(2, 10)}`;
}

function seedDemoStore(): DemoStore {
  return {
    clients: [
      {
        id: "demo-cli-1",
        clientType: "PJ",
        displayName: "Comercial Exemplo Ltda",
        identifierLast4: "0190",
        status: "ACTIVE",
        createdAt: "2026-10-01T12:00:00Z",
      },
    ],
    matters: [
      {
        id: "demo-caso-1",
        clientId: "demo-cli-1",
        number: "CASO-000001",
        title: "Cobrança de contrato de fornecimento",
        practiceArea: "CIVEL",
        status: "OPEN",
        openedAt: "2026-10-01",
      },
    ],
    fees: [],
    installments: [],
    documents: [],
  };
}

let demoStore: DemoStore = seedDemoStore();

export function resetDemoJuridicoStore(): void {
  demoStore = seedDemoStore();
}

function demoNumber(prefix: string, count: number): string {
  return `${prefix}-${String(count + 1).padStart(6, "0")}`;
}

export const demoJuridicoRepository: JuridicoRepository = {
  async clients() {
    return [...demoStore.clients];
  },
  async matters() {
    return [...demoStore.matters];
  },
  async feeAgreements() {
    return [...demoStore.fees];
  },
  async installments() {
    return [...demoStore.installments];
  },
  async documents(_organizationId, matterId) {
    return demoStore.documents.filter((document) => document.matterId === matterId);
  },
  async createClient(_tenantSlug, _organizationId, input) {
    const id = demoId("demo-cli");
    demoStore.clients.push({
      id,
      clientType: input.clientType,
      displayName: input.displayName.trim(),
      identifierLast4: input.identifier.replace(/\D/g, "").slice(-4) || null,
      status: "ACTIVE",
      createdAt: new Date().toISOString(),
    });
    return id;
  },
  async createMatter(_organizationId, input) {
    const id = demoId("demo-caso");
    demoStore.matters.push({
      id,
      clientId: input.clientId,
      number: demoNumber("CASO", demoStore.matters.length),
      title: input.title.trim(),
      practiceArea: input.practiceArea,
      status: "OPEN",
      openedAt: new Date().toISOString().slice(0, 10),
    });
    return id;
  },
  async createFeeAgreement(_organizationId, input) {
    const id = demoId("demo-hon");
    demoStore.fees.push({
      id,
      matterId: input.matterId,
      number: demoNumber("HON", demoStore.fees.length),
      feeType: input.feeType,
      totalAmountCents: input.feeType === "SUCCESS" ? null : BigInt(input.totalAmountCents ?? "0"),
      installmentCount: input.feeType === "INSTALLMENTS" ? (input.installmentCount ?? 2) : 1,
      firstDueDate: input.firstDueDate || null,
      successBasisPoints: input.feeType === "SUCCESS" ? (input.successBasisPoints ?? null) : null,
      successBaseAmountCents: null,
      adjustmentIndex: input.adjustmentIndex || null,
      status: "DRAFT",
    });
    return id;
  },
  async generateInstallments(_organizationId, feeAgreementId) {
    const fee = demoStore.fees.find((item) => item.id === feeAgreementId);
    if (!fee || fee.feeType === "SUCCESS") return;
    if (demoStore.installments.some((item) => item.feeAgreementId === fee.id)) return;
    for (const preview of previewInstallments(
      fee.totalAmountCents ?? 0n,
      fee.installmentCount,
      fee.firstDueDate ?? "",
    )) {
      demoStore.installments.push({
        id: demoId("demo-parc"),
        feeAgreementId: fee.id,
        sequence: preview.sequence,
        kind: "INSTALLMENT",
        dueDate: preview.dueDate,
        amountCents: preview.amountCents,
        receivableObligationId: demoId("demo-obr"),
        paymentStatus: "OPEN",
        paidAmountCents: 0n,
      });
    }
    fee.status = "ACTIVE";
  },
  async setSuccessBase(_organizationId, feeAgreementId, baseAmountCents, dueDate) {
    const fee = demoStore.fees.find((item) => item.id === feeAgreementId);
    if (!fee || fee.feeType !== "SUCCESS" || fee.successBaseAmountCents !== null) return;
    fee.successBaseAmountCents = BigInt(baseAmountCents);
    fee.status = "ACTIVE";
    demoStore.installments.push({
      id: demoId("demo-parc"),
      feeAgreementId: fee.id,
      sequence: 1,
      kind: "SUCCESS",
      dueDate,
      amountCents: successFeeCents(BigInt(baseAmountCents), fee.successBasisPoints ?? 0),
      receivableObligationId: demoId("demo-obr"),
      paymentStatus: "OPEN",
      paidAmountCents: 0n,
    });
  },
  async issueCharge() {
    // Na demonstração a cobrança não sai: nenhum gateway é chamado.
  },
  async uploadDocument(_organizationId, matterId, file, fileName, category) {
    demoStore.documents.push({
      id: demoId("demo-doc"),
      matterId,
      category,
      objectPath: `demo/${matterId}/${fileName}`,
      fileName: file.name,
      byteSize: file.size,
      createdAt: new Date().toISOString(),
    });
  },
  async documentUrl() {
    throw new Error("Na demonstração os documentos não ficam disponíveis para download.");
  },
};

export function juridicoRepository(): JuridicoRepository {
  return env.useMocks ? demoJuridicoRepository : supabaseJuridicoRepository;
}

// ---------------------------------------------------------------------------
// Hooks
// ---------------------------------------------------------------------------

export function useJuridicoContext() {
  const { tenant } = useTenantRuntime();
  const tenantSlug = tenant.slug;
  const organization = useQuery({
    queryKey: ["juridico", "organization", tenantSlug],
    queryFn: () => resolveOrganizationId(tenantSlug),
    staleTime: 5 * 60_000,
  });
  return { tenantSlug, organizationId: organization.data ?? null, organization };
}

function useJuridicoList<T>(
  key: string,
  organizationId: string | null,
  load: (repository: JuridicoRepository, organizationId: string) => Promise<T[]>,
) {
  return useQuery({
    queryKey: ["juridico", key, organizationId],
    queryFn: () => load(juridicoRepository(), organizationId ?? ""),
    enabled: Boolean(organizationId),
  });
}

export function useLegalClients(organizationId: string | null) {
  return useJuridicoList("clients", organizationId, (repository, id) => repository.clients(id));
}

export function useLegalMatters(organizationId: string | null) {
  return useJuridicoList("matters", organizationId, (repository, id) => repository.matters(id));
}

export function useLegalFeeAgreements(organizationId: string | null) {
  return useJuridicoList("fees", organizationId, (repository, id) => repository.feeAgreements(id));
}

export function useLegalInstallments(organizationId: string | null) {
  return useJuridicoList("installments", organizationId, (repository, id) =>
    repository.installments(id),
  );
}

export function useLegalDocuments(organizationId: string | null, matterId: string | null) {
  return useQuery({
    queryKey: ["juridico", "documents", organizationId, matterId],
    queryFn: () => juridicoRepository().documents(organizationId ?? "", matterId ?? ""),
    enabled: Boolean(organizationId && matterId),
  });
}

/** Mutação que, ao terminar, recarrega as listas do jurídico. */
export function useJuridicoMutation<TInput>(
  run: (repository: JuridicoRepository, input: TInput) => Promise<unknown>,
) {
  const client = useQueryClient();
  return useMutation({
    mutationFn: (input: TInput) => run(juridicoRepository(), input),
    onSuccess: () => client.invalidateQueries({ queryKey: ["juridico"] }),
  });
}
