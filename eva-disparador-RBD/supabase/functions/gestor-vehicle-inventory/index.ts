// Estoque da revenda de veículos: preço, reserva, liberação e fotos.
//
// Autenticada (verify_jwt = true por padrão). Toda escrita no banco passa pelos
// comandos SECURITY DEFINER da migration 202610170012_vehicle_inventory.sql,
// chamados com o JWT do usuário para que permissão (assets.write) e módulo
// (vehicle_sales ou vehicle_rentals) sejam checados no banco. O upload de foto
// usa URL assinada do bucket privado gestor-vehicle-photos, criada também com o JWT do
// usuário: a política de INSERT do Storage confere organização e veículo.

import { gestorServe } from "../_shared/gestor/serve.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";
import {
  buildPhotoPath,
  byteSizeField,
  isInventoryAction,
  parsePriceInput,
  parseRegisterPhotoInput,
  parseReserveInput,
  photoExtension,
  safeFileName,
  statusForError,
  todayInSaoPaulo,
  uuidField,
  ValidationError,
  VEHICLE_PHOTOS_BUCKET,
  optionalText,
  type InventoryAction,
} from "./validation.ts";

const vehicleModules = ["vehicle_sales", "vehicle_rentals"] as const;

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

  const organizationId = String(tenant.organization_id);
  const explicit = String(body.organizationId ?? "").trim();
  if (explicit && explicit.toLowerCase() !== organizationId.toLowerCase()) {
    throw new ValidationError("Tenant e organização incompatíveis.");
  }

  const { data: modules, error: moduleError } = await service
    .from("tenant_module_entitlements")
    .select("module_code")
    .eq("tenant_id", tenant.id)
    .eq("organization_id", organizationId)
    .eq("enabled", true)
    .in("module_code", [...vehicleModules]);
  if (moduleError) throw new Error("Não foi possível validar os módulos deste tenant.");
  if (!modules?.length) throw new Error("Permissão negada: módulo de veículos não habilitado.");

  return organizationId;
}

async function userClient(request: Request) {
  const client = authenticatedClient(request);
  const { data, error } = await client.auth.getUser();
  if (error || !data.user) throw new Error("Sessão inválida.");
  return client;
}

async function rpc(
  client: ReturnType<typeof authenticatedClient>,
  functionName: string,
  input: Record<string, unknown>,
): Promise<unknown> {
  const { data, error } = await client.rpc(functionName, { input });
  if (error) throw new Error(error.message);
  return data;
}

async function handle(
  action: InventoryAction,
  body: Record<string, unknown>,
  organizationId: string,
  client: ReturnType<typeof authenticatedClient>,
): Promise<unknown> {
  const today = todayInSaoPaulo();

  switch (action) {
    case "update-price": {
      const price = parsePriceInput(body, today);
      const input: Record<string, unknown> = {
        organizationId,
        assetId: price.assetId,
        listedPriceCents: price.listedPriceCents,
        reason: price.reason,
      };
      // Campo ausente mantém o valor gravado; presente e vazio limpa.
      if (price.provided.minimumPriceCents) input.minimumPriceCents = price.minimumPriceCents;
      if (price.provided.purchasePriceCents) input.purchasePriceCents = price.purchasePriceCents;
      if (price.stockEntryDate) input.stockEntryDate = price.stockEntryDate;
      return rpc(client, "command_update_vehicle_inventory_price", input);
    }

    case "reserve": {
      const reservation = parseReserveInput(body, today);
      const idempotencyKey = String(body.idempotencyKey ?? "").trim();
      if (idempotencyKey.length < 8) throw new ValidationError("idempotencyKey é obrigatório.");
      return rpc(client, "command_reserve_vehicle", {
        organizationId,
        idempotencyKey,
        ...reservation,
      });
    }

    case "release":
      return rpc(client, "command_release_vehicle_reservation", {
        organizationId,
        assetId: uuidField(body, "assetId"),
        reason: optionalText(body, "reason", 200),
      });

    case "create-photo-upload": {
      const assetId = uuidField(body, "assetId");
      const mimeType = String(body.mimeType ?? "").toLowerCase();
      const extension = photoExtension(mimeType);
      byteSizeField(body);

      // Leitura com RLS: confirma que o usuário enxerga o veículo nesta organização.
      const { data: vehicle, error } = await client
        .from("app_vehicle_inventory")
        .select("asset_id, inventory_status")
        .eq("organization_id", organizationId)
        .eq("asset_id", assetId)
        .maybeSingle();
      if (error) throw new Error("Não foi possível validar o veículo.");
      if (!vehicle) throw new Error("Veículo não encontrado.");

      const objectPath = buildPhotoPath(organizationId, assetId, crypto.randomUUID(), extension);
      const { data: signed, error: signError } = await client.storage
        .from(VEHICLE_PHOTOS_BUCKET)
        .createSignedUploadUrl(objectPath);
      if (signError || !signed) {
        throw new Error("Permissão negada para enviar foto deste veículo.");
      }
      return {
        bucket: VEHICLE_PHOTOS_BUCKET,
        objectPath,
        token: signed.token,
        signedUrl: signed.signedUrl,
        fileName: safeFileName(body.fileName),
        mimeType,
      };
    }

    case "register-photo": {
      const photo = parseRegisterPhotoInput(body, organizationId);
      return rpc(client, "command_register_vehicle_photo", { organizationId, ...photo });
    }
  }
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  if (request.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);

  try {
    const contentLength = Number(request.headers.get("content-length") ?? "0");
    if (contentLength > 16_384) throw new ValidationError("Requisição muito grande.");

    const parsed: unknown = await request.json().catch(() => null);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw new ValidationError("Corpo JSON inválido.");
    }
    const body = parsed as Record<string, unknown>;
    const action = body.action;
    if (!isInventoryAction(action)) return jsonResponse({ error: "Ação inválida." }, 422);

    const client = await userClient(request);
    const organizationId = await resolveTenantOrganization(body);
    const result = await handle(action, body, organizationId, client);
    return jsonResponse({ ok: true, result, requestId: id }, 200);
  } catch (error) {
    return errorResponse(error, id, statusForError(error));
  }
});
