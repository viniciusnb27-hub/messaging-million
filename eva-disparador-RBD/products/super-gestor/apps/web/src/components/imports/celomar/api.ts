import { gestorFunction } from "../../../lib/edge-functions";
import { env } from "../../../lib/env";
import { supabase } from "../../../lib/supabase";
import type { CelomarAgreementBundle, CelomarDryRunReport, CelomarFiles } from "./types";
import { celomarFileKinds } from "./types";

/** Edge Function que grava os contratos (supabase/functions/celomar-import, publicada como gestor-celomar-import). */
export const CELOMAR_IMPORT_FUNCTION = gestorFunction("celomar-import");

export type CelomarAgreementResultStatus = "IMPORTED" | "ALREADY_IMPORTED" | "CONFLICT" | "FAILED";

export interface CelomarAgreementResult {
  number: string;
  status: CelomarAgreementResultStatus;
  agreementStatus?: string;
  message?: string;
}

export interface CelomarImportOutcome {
  importJobId: string;
  status: string;
  results: CelomarAgreementResult[];
}

export interface CelomarImportProgress {
  done: number;
  total: number;
  current?: string;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function stringValue(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

async function errorMessage(error: unknown): Promise<string> {
  if (isRecord(error) && error.context instanceof Response) {
    try {
      const body: unknown = await error.context.clone().json();
      if (isRecord(body) && isRecord(body.error)) {
        const message = stringValue(body.error.message);
        if (message) return message;
      }
    } catch {
      // corpo não é JSON; usa a mensagem genérica abaixo
    }
  }
  if (error instanceof Error) return error.message;
  return "Não foi possível gravar a importação.";
}

async function invoke(
  tenantSlug: string,
  body: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  const response = await supabase.functions.invoke(CELOMAR_IMPORT_FUNCTION, {
    body: { tenantSlug, ...body },
  });
  if (response.error) throw new Error(await errorMessage(response.error));
  const data: unknown = response.data;
  const result = isRecord(data) ? data.result : undefined;
  return isRecord(result) ? result : {};
}

/** SHA-256 dos arquivos enviados; identifica o lote (reenviar não duplica). */
export async function filesFingerprint(files: CelomarFiles): Promise<string> {
  const content = celomarFileKinds
    .map((kind) => `${kind}\n${files[kind] ?? ""}`)
    .join("\n\u0000\n");
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(content));
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

// Modo demonstração: guarda os contratos "gravados" para reproduzir a idempotência.
const mockImported = new Set<string>();

export function resetMockCelomarImport() {
  mockImported.clear();
}

async function mockImport(
  bundles: CelomarAgreementBundle[],
  onProgress?: (progress: CelomarImportProgress) => void,
): Promise<CelomarImportOutcome> {
  const results: CelomarAgreementResult[] = [];
  for (const [index, bundle] of bundles.entries()) {
    onProgress?.({ done: index, total: bundles.length, current: bundle.number });
    await new Promise((resolve) => setTimeout(resolve, 20));
    const already = mockImported.has(bundle.number);
    mockImported.add(bundle.number);
    results.push({
      number: bundle.number,
      status: already ? "ALREADY_IMPORTED" : "IMPORTED",
      agreementStatus: "ACTIVE",
    });
  }
  onProgress?.({ done: bundles.length, total: bundles.length });
  return { importJobId: "demo", status: "COMPLETED", results };
}

/**
 * Grava os contratos prontos da simulação, um por vez. Cada contrato é uma
 * transação no banco: uma falha não desfaz os anteriores e reenviar é seguro.
 */
export async function importCelomarAgreements(params: {
  tenantSlug: string;
  files: CelomarFiles;
  report: CelomarDryRunReport;
  onProgress?: (progress: CelomarImportProgress) => void;
}): Promise<CelomarImportOutcome> {
  const { tenantSlug, files, report, onProgress } = params;
  const bundles = report.ready;
  if (env.useMocks) return mockImport(bundles, onProgress);

  const start = await invoke(tenantSlug, {
    action: "start",
    fileSha256: await filesFingerprint(files),
    fileName: "celomar-contratos.csv",
    totalRows: report.agreements.length,
    validRows: report.ready.length,
    invalidRows: report.agreements.length - report.ready.length,
    report: {
      errors: report.errorCount,
      warnings: report.warningCount,
      files: report.files,
      simulatedAt: report.today,
    },
  });
  const importJobId = stringValue(start.importJobId);
  if (!importJobId) throw new Error("Não foi possível abrir o lote de importação.");

  const results: CelomarAgreementResult[] = [];
  for (const [index, bundle] of bundles.entries()) {
    onProgress?.({ done: index, total: bundles.length, current: bundle.number });
    const rowNumber = index + 1;
    try {
      const result = await invoke(tenantSlug, {
        action: "import-agreement",
        importJobId,
        rowNumber,
        bundle,
      });
      const status = stringValue(result.status);
      results.push({
        number: bundle.number,
        status:
          status === "IMPORTED" || status === "ALREADY_IMPORTED" || status === "CONFLICT"
            ? status
            : "FAILED",
        agreementStatus: stringValue(result.agreementStatus),
        message: stringValue(result.message),
      });
    } catch (error) {
      const message = error instanceof Error ? error.message : "Falha ao gravar.";
      results.push({ number: bundle.number, status: "FAILED", message });
      await invoke(tenantSlug, {
        action: "record-failure",
        importJobId,
        rowNumber,
        agreementNumber: bundle.number,
        message,
      }).catch(() => undefined);
    }
  }
  onProgress?.({ done: bundles.length, total: bundles.length });

  const finish = await invoke(tenantSlug, { action: "finish", importJobId });
  return { importJobId, status: stringValue(finish.status) ?? "COMPLETED", results };
}
