import { readFile, mkdir, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { createClient } from "@supabase/supabase-js";
import { importSchemas, type ImportType } from "./schemas.js";
import { validateCsv } from "./validator.js";
import {
  buildImportRecord,
  buildLocalReport,
  invalidRowCount,
  resolveOperator,
} from "./privacy.js";

const [command = "validate", ...args] = process.argv.slice(2);
const value = (name: string) => {
  const index = args.indexOf(name);
  return index >= 0 ? args[index + 1] : undefined;
};

const requestedType = value("--type") ?? "customers";
if (!(requestedType in importSchemas)) {
  throw new Error(
    `Tipo inválido: ${requestedType}. Tipos: ${Object.keys(importSchemas).join(", ")}`,
  );
}
const type = requestedType as ImportType;
const file = value("--file");
const tenantSlug = value("--tenant") ?? "luto-cruzeiro";
const apply = command === "apply" || args.includes("--apply");
if (!file) throw new Error("--file é obrigatório.");

function currentOsUser(): string | undefined {
  try {
    return os.userInfo().username || undefined;
  } catch {
    return undefined;
  }
}

// Quem roda o apply precisa ser identificado antes de qualquer leitura ou gravação.
const operator = apply
  ? resolveOperator({
      argument: value("--operator"),
      environment: process.env.IMPORT_OPERATOR_PROFILE_ID,
      osUser: currentOsUser(),
    })
  : undefined;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function textValue(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function responseData(response: unknown): unknown {
  return isRecord(response) ? response.data : undefined;
}

function responseErrorMessage(response: unknown): string | undefined {
  if (!isRecord(response) || !isRecord(response.error)) return undefined;
  return textValue(response.error.message);
}

function tenantFromResponse(response: unknown): { id: string; organizationId: string } | undefined {
  const data = responseData(response);
  if (!isRecord(data)) return undefined;
  const id = textValue(data.id);
  const organizationId = textValue(data.organization_id);
  return id && organizationId ? { id, organizationId } : undefined;
}

function importRunIdFromResponse(response: unknown): string | undefined {
  const data = responseData(response);
  return isRecord(data) ? textValue(data.id) : undefined;
}

function duplicateKey(value: unknown): string | undefined {
  if (typeof value === "string" || typeof value === "number" || typeof value === "bigint") {
    return String(value);
  }
  return undefined;
}

const content = await readFile(path.resolve(file), "utf8");
const schema = importSchemas[type];
const result = validateCsv(content, schema, (row: unknown) => {
  const record = row as Record<string, unknown>;
  return duplicateKey(
    record.external_id ??
      record.customer_external_id ??
      record.asset_code ??
      record.agreement_number ??
      record.external_contract_number ??
      record.invoice_number ??
      "",
  );
});

// O relatório local guarda só contagens e erros mascarados (nunca as linhas nem CPF/telefone/e-mail).
const outDir = path.resolve(".yatta/imports");
await mkdir(outDir, { recursive: true });
const reportFile = path.join(outDir, `${tenantSlug}-${type}-${result.fileHash.slice(0, 12)}.json`);
const localReport = buildLocalReport({ result, tenantSlug, importType: type });
await writeFile(reportFile, JSON.stringify(localReport, null, 2) + "\n", { mode: 0o600 });

if (!apply) {
  console.log(
    JSON.stringify(
      {
        applied: false,
        reportFile,
        importType: type,
        fileHash: result.fileHash,
        totalRows: result.totalRows,
        validRows: result.validRows.length,
        invalidRows: invalidRowCount(result),
        errors: result.errors.length,
        duplicates: result.duplicates.length,
      },
      null,
      2,
    ),
  );
  process.exit(result.errors.length === 0 && result.duplicates.length === 0 ? 0 : 1);
}

if (result.errors.length > 0 || result.duplicates.length > 0) {
  throw new Error("Importação bloqueada: corrija erros e duplicidades.");
}

const url = process.env.SUPABASE_URL;
const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
if (!url || !key) throw new Error("Credenciais Supabase obrigatórias.");
if (!operator) throw new Error("Operador não identificado.");
// No banco da EVA as tabelas e os comandos do GestorFlow ficam no schema gestor.
const client = createClient(url, key, {
  db: { schema: "gestor" },
  auth: { persistSession: false, autoRefreshToken: false },
});
const tenantResponse: unknown = await client
  .from("platform_tenants")
  .select("id,organization_id")
  .eq("slug", tenantSlug)
  .single();
const tenant = tenantFromResponse(tenantResponse);
if (!tenant) throw new Error(responseErrorMessage(tenantResponse) ?? "Tenant não encontrado.");

// O operador precisa ser membro ativo da empresa ou da equipe da plataforma.
const membershipResponse: unknown = await client
  .from("organization_memberships")
  .select("id")
  .eq("organization_id", tenant.organizationId)
  .eq("profile_id", operator.profileId)
  .eq("status", "ACTIVE")
  .maybeSingle();
let operatorAllowed = isRecord(responseData(membershipResponse));
if (!operatorAllowed) {
  const platformResponse: unknown = await client
    .from("platform_members")
    .select("id")
    .eq("profile_id", operator.profileId)
    .eq("status", "ACTIVE")
    .limit(1)
    .maybeSingle();
  operatorAllowed = isRecord(responseData(platformResponse));
}
if (!operatorAllowed) {
  throw new Error(
    "Operador sem acesso: o perfil informado não é membro ativo da empresa nem da plataforma.",
  );
}

const importRunResponse: unknown = await client
  .from("imports")
  .insert(
    buildImportRecord({
      result,
      organizationId: tenant.organizationId,
      tenantSlug,
      importType: type,
      operator,
    }),
  )
  .select("id")
  .single();
const importRunId = importRunIdFromResponse(importRunResponse);

if (!importRunId) {
  throw new Error(
    `Tabela de importação indisponível ou erro de execução: ${responseErrorMessage(importRunResponse) ?? "unknown"}`,
  );
}

/**
 * A etapa APPLY registra só o SHA-256 do arquivo, as contagens e quem rodou.
 * As linhas (com CPF, telefone e e-mail) NÃO são gravadas no banco: o comando
 * transacional de cada vertical relê o arquivo original e confere o mesmo hash.
 */
const updateResponse: unknown = await client
  .from("imports")
  .update({ status: "VALIDATED", completed_at: new Date().toISOString() })
  .eq("id", importRunId);
const updateError = responseErrorMessage(updateResponse);
if (updateError) throw new Error(`Falha ao concluir o registro da importação: ${updateError}`);

console.log(
  JSON.stringify(
    {
      applied: true,
      importRunId,
      status: "VALIDATED",
      importType: type,
      fileHash: result.fileHash,
      requestedBy: operator.profileId,
      reportFile,
      note: "Lote validado: guardados só o hash do arquivo, as contagens e quem rodou. A gravação no domínio exige o comando transacional da vertical.",
    },
    null,
    2,
  ),
);
