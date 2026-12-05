// Registro do termo assinado em papel (fase 1 da assinatura da Luto Cruzeiro do Sul).
//
// Autenticada (verify_jwt = true). Só para empresas com módulo funeral_assistance
// ou telemedicine. Fluxo:
//   1. "create-upload" (JSON): devolve URL assinada para enviar o PDF ao bucket
//      privado contract-documents, na pasta <organization_id>/<contract_id>/.
//      A URL é criada com o JWT do usuário: a política de INSERT do Storage
//      exige contracts.write na empresa.
//   2. "register" (JSON com objectPath, ou multipart/form-data com o arquivo no
//      campo "file"): o servidor baixa o PDF com o JWT do usuário (a política de
//      leitura confere empresa e papel), confere tipo e tamanho, calcula o
//      SHA-256 e chama gestor.command_register_paper_signature como
//      service_role, informando quem registrou. O banco confere de novo a
//      permissão contracts.write da pessoa e leva o contrato a SIGNED pelo
//      mesmo caminho da assinatura eletrônica.
// O código de integridade nunca vem do navegador: só o servidor o calcula.

import { gestorServe } from "../_shared/gestor/serve.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";
import {
  assertContractAwaitingSignature,
  assertPdfBytes,
  buildDocumentPath,
  CONTRACT_DOCUMENTS_BUCKET,
  isSignatureRegisterAction,
  MAX_JSON_BYTES,
  MAX_MULTIPART_BYTES,
  MAX_PDF_BYTES,
  optionalText,
  parseCreateUploadInput,
  parseRegisterInput,
  parseSignedAt,
  PDF_MIME_TYPE,
  PLAN_MODULES,
  safeFileName,
  sha256Hex,
  statusForError,
  uuidField,
  ValidationError,
} from "./validation.ts";

type UserClient = ReturnType<typeof authenticatedClient>;

async function resolveTenantOrganization(body: Record<string, unknown>): Promise<string> {
  const tenantSlug = String(body.tenantSlug ?? "").trim();
  if (!tenantSlug) throw new ValidationError("tenantSlug é obrigatório.");

  const service = serviceClient();
  const { data: tenant, error } = await service
    .from("platform_tenants")
    .select("id, organization_id")
    .eq("slug", tenantSlug)
    .eq("status", "ACTIVE")
    .maybeSingle();
  if (error) throw new Error("Não foi possível validar o tenant.");
  if (!tenant?.organization_id) throw new Error("Tenant não encontrado.");

  const organizationId = String(tenant.organization_id).toLowerCase();
  const explicit = String(body.organizationId ?? "").trim();
  if (explicit && explicit.toLowerCase() !== organizationId) {
    throw new ValidationError("Tenant e organização incompatíveis.");
  }

  const { data: modules, error: moduleError } = await service
    .from("tenant_module_entitlements")
    .select("module_code")
    .eq("tenant_id", tenant.id)
    .eq("organization_id", organizationId)
    .eq("enabled", true)
    .in("module_code", [...PLAN_MODULES]);
  if (moduleError) throw new Error("Não foi possível validar os módulos deste tenant.");
  if (!modules?.length) throw new Error("Permissão negada: módulo de planos não habilitado.");

  return organizationId;
}

async function userContext(request: Request): Promise<{ client: UserClient; userId: string }> {
  const client = authenticatedClient(request);
  const { data, error } = await client.auth.getUser();
  if (error || !data.user) throw new Error("Sessão inválida.");
  return { client, userId: data.user.id };
}

/** Leitura com RLS: o usuário precisa enxergar o contrato nesta empresa. */
async function loadContract(client: UserClient, organizationId: string, contractId: string) {
  const { data, error } = await client
    .from("contracts")
    .select("id, status, order_id")
    .eq("organization_id", organizationId)
    .eq("id", contractId)
    .maybeSingle();
  if (error) throw new Error("Não foi possível validar o contrato.");
  assertContractAwaitingSignature(data);
}

async function registerSignature(
  userId: string,
  organizationId: string,
  input: {
    contractId: string;
    objectPath: string;
    fileName: string;
    signedAt: string;
    notes: string;
    bytes: Uint8Array;
  },
  id: string,
): Promise<unknown> {
  assertPdfBytes(input.bytes);
  const sha256 = await sha256Hex(input.bytes);

  const { data, error } = await serviceClient().rpc("command_register_paper_signature", {
    input: {
      organizationId,
      contractId: input.contractId,
      actorProfileId: userId,
      objectPath: input.objectPath,
      sha256,
      byteSize: input.bytes.length,
      fileName: input.fileName,
      signedAt: input.signedAt,
      notes: input.notes || null,
      requestId: id,
    },
  });
  if (error) throw new Error(error.message);
  return data;
}

async function handleJson(request: Request, id: string): Promise<unknown> {
  const contentLength = Number(request.headers.get("content-length") ?? "0");
  if (contentLength > MAX_JSON_BYTES) throw new ValidationError("Requisição muito grande.");

  const parsed: unknown = await request.json().catch(() => null);
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new ValidationError("Corpo JSON inválido.");
  }
  const body = parsed as Record<string, unknown>;
  const action = body.action;
  if (!isSignatureRegisterAction(action)) throw new ValidationError("Ação inválida.");

  const { client, userId } = await userContext(request);
  const organizationId = await resolveTenantOrganization(body);

  if (action === "create-upload") {
    const upload = parseCreateUploadInput(body);
    await loadContract(client, organizationId, upload.contractId);
    const objectPath = buildDocumentPath(organizationId, upload.contractId, crypto.randomUUID());
    const { data: signed, error } = await client.storage
      .from(CONTRACT_DOCUMENTS_BUCKET)
      .createSignedUploadUrl(objectPath);
    if (error || !signed) throw new Error("Permissão negada para enviar documento deste contrato.");
    return {
      bucket: CONTRACT_DOCUMENTS_BUCKET,
      objectPath,
      token: signed.token,
      signedUrl: signed.signedUrl,
      fileName: upload.fileName,
      mimeType: PDF_MIME_TYPE,
      maxBytes: MAX_PDF_BYTES,
    };
  }

  const input = parseRegisterInput(body, organizationId);
  await loadContract(client, organizationId, input.contractId);
  const { data: file, error } = await client.storage
    .from(CONTRACT_DOCUMENTS_BUCKET)
    .download(input.objectPath);
  if (error || !file) throw new Error("Arquivo não encontrado no armazenamento.");
  if (file.size > MAX_PDF_BYTES) throw new ValidationError("PDF muito grande (máximo 10 MB).");
  const bytes = new Uint8Array(await file.arrayBuffer());
  return registerSignature(userId, organizationId, { ...input, bytes }, id);
}

async function handleMultipart(request: Request, id: string): Promise<unknown> {
  const contentLength = Number(request.headers.get("content-length") ?? "0");
  if (contentLength > MAX_MULTIPART_BYTES)
    throw new ValidationError("PDF muito grande (máximo 10 MB).");

  const form = await request.formData().catch(() => null);
  if (!form) throw new ValidationError("Formulário inválido.");
  const body: Record<string, unknown> = {};
  for (const field of [
    "action",
    "tenantSlug",
    "organizationId",
    "contractId",
    "signedAt",
    "notes",
  ]) {
    const value = form.get(field);
    if (typeof value === "string") body[field] = value;
  }
  if ((body.action ?? "register") !== "register") {
    throw new ValidationError("Envio de arquivo só vale para a ação register.");
  }
  const file = form.get("file");
  if (!file || typeof file === "string") throw new ValidationError("Arquivo PDF é obrigatório.");
  if (file.size > MAX_PDF_BYTES) throw new ValidationError("PDF muito grande (máximo 10 MB).");
  if (file.type && file.type.toLowerCase() !== PDF_MIME_TYPE) {
    throw new ValidationError("O arquivo precisa ser PDF.");
  }

  const { client, userId } = await userContext(request);
  const organizationId = await resolveTenantOrganization(body);
  const contractId = uuidField(body, "contractId");
  const signedAt = parseSignedAt(body.signedAt);
  const notes = optionalText(body, "notes", 500);
  await loadContract(client, organizationId, contractId);

  const bytes = new Uint8Array(await file.arrayBuffer());
  assertPdfBytes(bytes);

  // Envio com o JWT do usuário: a política de INSERT do bucket confere empresa e papel.
  const objectPath = buildDocumentPath(organizationId, contractId, crypto.randomUUID());
  const { error: uploadError } = await client.storage
    .from(CONTRACT_DOCUMENTS_BUCKET)
    .upload(objectPath, bytes, { contentType: PDF_MIME_TYPE, upsert: false });
  if (uploadError) throw new Error("Permissão negada para enviar documento deste contrato.");

  return registerSignature(
    userId,
    organizationId,
    { contractId, objectPath, fileName: safeFileName(file.name), signedAt, notes, bytes },
    id,
  );
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  if (request.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);

  try {
    const contentType = (request.headers.get("content-type") ?? "").toLowerCase();
    const result = contentType.startsWith("multipart/form-data")
      ? await handleMultipart(request, id)
      : await handleJson(request, id);
    return jsonResponse({ ok: true, result, requestId: id }, 200);
  } catch (error) {
    return errorResponse(error, id, statusForError(error));
  }
});
