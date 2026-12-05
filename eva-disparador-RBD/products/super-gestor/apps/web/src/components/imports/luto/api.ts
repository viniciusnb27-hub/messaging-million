/**
 * Gravação da carteira da Luto (frente H25 / L25) pela Edge Function
 * `luto-import` (supabase/functions/luto-import, publicada como gestor-luto-import).
 *
 * Fluxo: simulação (validate.ts) -> preparar (stage) -> aprovação de um
 * administrador -> gravação em lote (commit). Só as famílias prontas da
 * simulação vão. O CPF sai do navegador só nesta chamada (HTTPS); a função
 * troca o CPF pelo resumo com pepper e pela cópia cifrada antes de chegar ao
 * banco. Nada aqui guarda CPF (nem em localStorage nem em log).
 *
 * Formato: o dos modelos da L10. O arquivo real da carteira ainda vai chegar
 * do cliente (PENDENTE_CLIENTE).
 */
import { gestorFunction } from "../../../lib/edge-functions";
import { env } from "../../../lib/env";
import { supabase } from "../../../lib/supabase";
import {
  lutoFileKinds,
  type LutoContract,
  type LutoDryRunReport,
  type LutoFiles,
  type LutoParsedPortfolio,
} from "./types";

export const LUTO_IMPORT_FUNCTION = gestorFunction("luto-import");
/** Famílias por chamada de preparo (a função aceita até 200). */
export const LUTO_STAGE_CHUNK = 100;

export type LutoImportJobStatus = "STAGED" | "APPROVED" | "COMMITTED" | "ROLLED_BACK" | "EXPIRED";
export type LutoImportItemStatus = "NEW" | "ALREADY_IMPORTED" | "CONFLICT";

export interface LutoImportOptions {
  /** Criar o acordo das mensalidades futuras (cobrança automática). Padrão: não. */
  createFutureBilling: boolean;
  /** Liberar a cobrança das mensalidades em aberto importadas. Padrão: não. */
  releaseOpenInstallments: boolean;
}

export interface LutoImportItem {
  familyCode: string;
  status: LutoImportItemStatus;
  commitStatus?: string;
  contracts: Array<{ number: string; status: LutoImportItemStatus }>;
  messages: string[];
}

export interface LutoImportJob {
  importJobId: string;
  status: LutoImportJobStatus;
  families: number;
  contracts: number;
  conflicts: number;
  options: Partial<LutoImportOptions>;
  summary: Record<string, number>;
  items: LutoImportItem[];
  /** Quem está logado pode aprovar (admin.full). */
  canApprove?: boolean;
  alreadyCommitted?: boolean;
}

/** Família no formato que a função luto-import recebe (com CPF aberto). */
export interface LutoImportFamily {
  familyCode: string;
  sourceLine: number;
  holder: { name: string; cpf: string; birthDate?: string; phone?: string; email?: string };
  address?: {
    postalCode?: string;
    street: string;
    number?: string;
    complement?: string;
    neighborhood?: string;
    city: string;
    state: string;
  };
  dependents: Array<{
    name: string;
    cpf?: string;
    birthDate: string;
    relationship: string;
    funeralCovered: boolean;
    telemedicineCovered?: boolean;
    includedAt?: string;
  }>;
  contracts: Array<Record<string, unknown>>;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function compact<T extends Record<string, unknown>>(value: T): T {
  return Object.fromEntries(Object.entries(value).filter(([, item]) => item !== undefined)) as T;
}

/** Monta as famílias prontas da simulação para a gravação. */
export function buildLutoFamilies(
  report: LutoDryRunReport,
  portfolio: LutoParsedPortfolio,
): LutoImportFamily[] {
  const ready = new Set(
    report.families.filter((family) => family.ready).map((family) => family.code),
  );
  const families: LutoImportFamily[] = [];
  for (const [code, holder] of portfolio.holders) {
    if (!ready.has(code)) continue;
    const contracts = (portfolio.contractsByFamily.get(code) ?? []).map(
      (contract: LutoContract) => {
        const plan = portfolio.plans.get(contract.planCode);
        const seller = contract.sellerCode ? portfolio.sellers.get(contract.sellerCode) : undefined;
        return compact({
          number: contract.number,
          status: contract.status,
          adhesionDate: contract.adhesionDate,
          cancellationDate: contract.cancellationDate,
          dueDay: contract.dueDay,
          monthlyCents: contract.monthlyCents ?? plan?.monthlyCents,
          paymentMethod: contract.paymentMethod,
          lateFeeBasisPoints: contract.lateFeeBasisPoints,
          lateInterestMonthlyBasisPoints: contract.lateInterestMonthlyBasisPoints,
          sourceLine: contract.line,
          plan: plan
            ? compact({
                code: plan.code,
                name: plan.name,
                monthlyCents: plan.monthlyCents,
                adhesionCents: plan.adhesionCents,
                adhesionInstallments: plan.adhesionInstallments,
                maxDependents: plan.maxDependents,
                graceDays: plan.graceDays,
                includesTelemedicine: plan.includesTelemedicine,
              })
            : undefined,
          seller: contract.sellerCode
            ? {
                code: contract.sellerCode,
                name: seller?.name ?? `Vendedor ${contract.sellerCode}`,
                active: seller?.active ?? true,
              }
            : undefined,
          installments: (portfolio.installmentsByContract.get(contract.number) ?? []).map(
            (installment) =>
              compact({
                competence: installment.competence,
                dueDate: installment.dueDate,
                amountCents: installment.amountCents,
                paidCents: installment.paidCents,
                paidAt: installment.paidAt,
                paymentMethod: installment.paymentMethod,
              }),
          ),
        });
      },
    );
    families.push({
      familyCode: code,
      sourceLine: holder.line,
      holder: compact({
        name: holder.name,
        cpf: holder.cpf,
        birthDate: holder.birthDate,
        phone: holder.phone,
        email: holder.email,
      }),
      address: holder.address ? compact({ ...holder.address }) : undefined,
      dependents: (portfolio.dependentsByFamily.get(code) ?? []).map((dependent) =>
        compact({
          name: dependent.name,
          cpf: dependent.cpf,
          birthDate: dependent.birthDate,
          relationship: dependent.relationship,
          funeralCovered: dependent.funeralCovered,
          telemedicineCovered: dependent.telemedicineCovered,
          includedAt: dependent.includedAt,
        }),
      ),
      contracts,
    });
  }
  return families.sort((left, right) => left.sourceLine - right.sourceLine);
}

/** SHA-256 dos arquivos enviados; identifica o lote. */
export async function lutoFilesFingerprint(files: LutoFiles): Promise<string> {
  const content = lutoFileKinds.map((kind) => `${kind}\n${files[kind] ?? ""}`).join("\n\u0000\n");
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(content));
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

async function errorMessage(error: unknown): Promise<string> {
  if (isRecord(error) && error.context instanceof Response) {
    try {
      const body: unknown = await error.context.clone().json();
      if (isRecord(body) && isRecord(body.error) && typeof body.error.message === "string") {
        return body.error.message;
      }
    } catch {
      // corpo não é JSON; usa a mensagem genérica abaixo
    }
  }
  return "Não foi possível falar com o servidor da importação.";
}

function str(value: unknown): string {
  return typeof value === "string" ? value : typeof value === "number" ? String(value) : "";
}

function toJob(value: unknown): LutoImportJob {
  const data = isRecord(value) ? value : {};
  const items = Array.isArray(data.items) ? data.items : [];
  return {
    importJobId: str(data.importJobId),
    status: (data.status as LutoImportJobStatus) ?? "STAGED",
    families: Number(data.families ?? 0),
    contracts: Number(data.contracts ?? 0),
    conflicts: Number(data.conflicts ?? 0),
    options: isRecord(data.options) ? data.options : {},
    summary: isRecord(data.summary) ? (data.summary as Record<string, number>) : {},
    canApprove: typeof data.canApprove === "boolean" ? data.canApprove : undefined,
    alreadyCommitted: data.alreadyCommitted === true,
    items: items.filter(isRecord).map((item) => ({
      familyCode: str(item.familyCode),
      status: (item.status as LutoImportItemStatus) ?? "NEW",
      commitStatus: typeof item.commitStatus === "string" ? item.commitStatus : undefined,
      contracts: (Array.isArray(item.contracts) ? item.contracts : [])
        .filter(isRecord)
        .map((contract) => ({
          number: str(contract.number),
          status: (contract.status as LutoImportItemStatus) ?? "NEW",
        })),
      messages: (Array.isArray(item.messages) ? item.messages : []).map(str),
    })),
  };
}

async function invoke(tenantSlug: string, body: Record<string, unknown>): Promise<unknown> {
  const response = await supabase.functions.invoke(LUTO_IMPORT_FUNCTION, {
    body: { tenantSlug, ...body },
  });
  if (response.error) throw new Error(await errorMessage(response.error));
  const data: unknown = response.data;
  return isRecord(data) ? data.result : undefined;
}

// Modo demonstração: reproduz o fluxo sem servidor (sem CPF em lugar nenhum).
const mockState = {
  imported: new Set<string>(),
  jobs: new Map<string, LutoImportJob>(),
};

export function resetMockLutoImport() {
  mockState.imported.clear();
  mockState.jobs.clear();
}

function mockStage(families: LutoImportFamily[]): LutoImportJob {
  const importJobId = `demo-${mockState.jobs.size + 1}`;
  const items = families.map<LutoImportItem>((family) => {
    const already = mockState.imported.has(family.familyCode);
    return {
      familyCode: family.familyCode,
      status: already ? "ALREADY_IMPORTED" : "NEW",
      contracts: family.contracts.map((contract) => ({
        number: String(contract.number),
        status: already ? "ALREADY_IMPORTED" : "NEW",
      })),
      messages: [],
    };
  });
  const job: LutoImportJob = {
    importJobId,
    status: "STAGED",
    families: families.length,
    contracts: families.reduce((sum, family) => sum + family.contracts.length, 0),
    conflicts: 0,
    options: {},
    summary: {},
    items,
    canApprove: true,
  };
  mockState.jobs.set(importJobId, job);
  return job;
}

/** Prepara o lote, em partes. Não grava família, contrato nem mensalidade. */
export async function stageLutoPortfolio(params: {
  tenantSlug: string;
  files: LutoFiles;
  report: LutoDryRunReport;
  portfolio: LutoParsedPortfolio;
  onProgress?: (done: number, total: number) => void;
}): Promise<LutoImportJob> {
  const { tenantSlug, files, report, portfolio, onProgress } = params;
  const families = buildLutoFamilies(report, portfolio);
  if (families.length === 0) throw new Error("Nenhuma família pronta para gravar.");
  if (env.useMocks) {
    onProgress?.(families.length, families.length);
    return mockStage(families);
  }

  const fileSha256 = await lutoFilesFingerprint(files);
  let job: LutoImportJob | undefined;
  for (let start = 0; start < families.length; start += LUTO_STAGE_CHUNK) {
    onProgress?.(start, families.length);
    const chunk = families.slice(start, start + LUTO_STAGE_CHUNK);
    job = toJob(
      await invoke(tenantSlug, {
        action: "stage",
        ...(job ? { importJobId: job.importJobId } : { fileSha256 }),
        fileName: "carteira-luto.csv",
        simulatedAt: report.today,
        totalFamilies: families.length,
        families: chunk,
      }),
    );
    if (job.alreadyCommitted) break;
  }
  onProgress?.(families.length, families.length);
  if (!job?.importJobId) throw new Error("Não foi possível preparar o lote.");
  return toJob(await invoke(tenantSlug, { action: "status", importJobId: job.importJobId }));
}

/** Aprovação do administrador e gravação em lote (uma transação no banco). */
export async function approveAndCommitLutoPortfolio(params: {
  tenantSlug: string;
  job: LutoImportJob;
  options: LutoImportOptions;
}): Promise<LutoImportJob> {
  const { tenantSlug, job, options } = params;
  if (env.useMocks) {
    const stored = mockState.jobs.get(job.importJobId) ?? job;
    let contractsImported = 0;
    for (const item of stored.items) {
      if (item.status === "NEW") contractsImported += item.contracts.length;
      mockState.imported.add(item.familyCode);
    }
    const committed: LutoImportJob = {
      ...stored,
      status: "COMMITTED",
      options,
      summary: {
        familiesImported: stored.items.filter((item) => item.status === "NEW").length,
        familiesAlreadyImported: stored.items.filter((item) => item.status === "ALREADY_IMPORTED")
          .length,
        contractsImported,
      },
    };
    mockState.jobs.set(job.importJobId, committed);
    return committed;
  }
  await invoke(tenantSlug, {
    action: "approve",
    importJobId: job.importJobId,
    expectedFamilies: job.families,
    options,
  });
  return toJob(await invoke(tenantSlug, { action: "commit", importJobId: job.importJobId }));
}

/** Depois da gravação: liberar a cobrança (só administrador). */
export async function releaseLutoImportBilling(params: {
  tenantSlug: string;
  importJobId: string;
  openInstallments: boolean;
  futureBilling: boolean;
  contractNumbers?: string[];
}): Promise<Record<string, unknown>> {
  const { tenantSlug, ...body } = params;
  if (env.useMocks) return { openInstallmentsReleased: 0, futureAgreementsCreated: 0 };
  const result = await invoke(tenantSlug, { action: "release", ...body });
  return isRecord(result) ? result : {};
}

/** Desfaz o lote pelo import_job_id (só administrador; nada é apagado). */
export async function rollbackLutoImport(params: {
  tenantSlug: string;
  importJobId: string;
  reason: string;
}): Promise<LutoImportJob> {
  const { tenantSlug, ...body } = params;
  if (env.useMocks) {
    const stored = mockState.jobs.get(body.importJobId);
    for (const item of stored?.items ?? []) mockState.imported.delete(item.familyCode);
    return { ...(stored ?? toJob({ importJobId: body.importJobId })), status: "ROLLED_BACK" };
  }
  return toJob(await invoke(tenantSlug, { action: "rollback", ...body }));
}

// ---------------------------------------------------------------------------
// Lotes já preparados ou gravados (frente J3)
// ---------------------------------------------------------------------------

export interface LutoImportBatch {
  importJobId: string;
  status: LutoImportJobStatus;
  families: number;
  contracts: number;
  conflicts: number;
  summary: Record<string, number>;
  createdAt: string;
  committedAt: string | null;
  rolledBackAt: string | null;
  rollbackReason: string | null;
}

const batchStatuses: readonly LutoImportJobStatus[] = [
  "STAGED",
  "APPROVED",
  "COMMITTED",
  "ROLLED_BACK",
];

export function toLutoImportBatches(value: unknown): LutoImportBatch[] {
  return (Array.isArray(value) ? value : []).filter(isRecord).map((row) => ({
    importJobId: str(row.import_job_id),
    status: batchStatuses.find((status) => status === row.status) ?? "STAGED",
    families: Number(row.families ?? 0),
    contracts: Number(row.contracts ?? 0),
    conflicts: Number(row.conflicts ?? 0),
    summary: isRecord(row.summary) ? (row.summary as Record<string, number>) : {},
    createdAt: str(row.created_at),
    committedAt: typeof row.committed_at === "string" ? row.committed_at : null,
    rolledBackAt: typeof row.rolled_back_at === "string" ? row.rolled_back_at : null,
    rollbackReason: typeof row.rollback_reason === "string" ? row.rollback_reason : null,
  }));
}

/**
 * Lotes da carteira da empresa, do mais novo para o mais antigo. Leitura pela
 * política de luto_portfolio_imports (quem pode gerenciar importações); a
 * tabela não tem CPF nem dado pessoal.
 */
export async function listLutoImportBatches(organizationId: string): Promise<LutoImportBatch[]> {
  const response = (await supabase
    .from("luto_portfolio_imports")
    .select(
      "import_job_id, status, families, contracts, conflicts, summary, created_at, committed_at, rolled_back_at, rollback_reason",
    )
    .eq("organization_id", organizationId)
    .order("created_at", { ascending: false })
    .limit(50)) as { data: unknown; error: unknown };
  if (response.error) throw new Error("Não foi possível carregar os lotes importados.");
  return toLutoImportBatches(response.data);
}
