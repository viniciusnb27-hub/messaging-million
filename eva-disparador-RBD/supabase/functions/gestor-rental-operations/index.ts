// EVA Flow / Celomar: operação da locação semanal de veículos (frente 18).
//
// Mesmo modelo de asset-operations: o navegador manda a sessão do usuário, a
// função valida a entrada, confere tenant e módulo `vehicle_rentals` e chama
// os comandos SQL de 202610170018_vehicle_rental_operations.sql com o JWT do
// usuário (RLS e permissões continuam valendo). O service role só é usado
// para validar o tenant, emitir URLs assinadas do bucket privado de fotos e
// rodar a rotina agendada (`run-schedule`, protegida por segredo interno).
import { gestorServe } from "../_shared/gestor/serve.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";
import { withGatewayCancellationNotice } from "./settlement.ts";

type RentalAction =
  | "generate-charges"
  | "update-settings"
  | "record-delivery"
  | "record-inspection"
  | "record-mileage"
  | "request-photo-upload"
  | "confirm-photo-upload"
  | "photo-urls"
  | "charge-deposit"
  | "confirm-deposit-refund"
  | "add-charge"
  | "register-traffic-fine"
  | "update-traffic-fine"
  | "set-block"
  | "swap-vehicle"
  | "close-rental"
  | "run-schedule";

type Body = Record<string, unknown>;

const PHOTO_BUCKET = "gestor-vehicle-rental-inspections";
const PHOTO_URL_SECONDS = 600;
const PHOTO_TYPES = new Set(["image/jpeg", "image/png", "image/webp", "image/heic"]);
const MAX_PHOTO_BYTES = 10 * 1024 * 1024;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

class InputError extends Error {}

function text(body: Body, field: string, max = 500): string {
  const raw = body[field];
  const value = typeof raw === "string" ? raw.trim() : typeof raw === "number" ? String(raw) : "";
  if (value.length > max) throw new InputError(`${field} inválido.`);
  return value;
}

function requiredText(body: Body, field: string, max = 500): string {
  const value = text(body, field, max);
  if (!value) throw new InputError(`${field} é obrigatório.`);
  return value;
}

function uuid(body: Body, field: string, required = true): string {
  const value = text(body, field, 64);
  if (!value && !required) return "";
  if (!UUID.test(value)) throw new InputError(`${field} inválido.`);
  return value;
}

function integer(
  body: Body,
  field: string,
  min: number,
  max: number,
  required = true,
): number | null {
  const raw = body[field];
  if ((raw === undefined || raw === null || raw === "") && !required) return null;
  const value = typeof raw === "number" ? raw : Number(typeof raw === "string" ? raw : Number.NaN);
  if (!Number.isSafeInteger(value) || value < min || value > max) {
    throw new InputError(`${field} inválido.`);
  }
  return value;
}

/** Centavos sempre como texto de dígitos (bigint no banco, sem float). */
function cents(body: Body, field: string, required = true, allowZero = false): string {
  const raw = body[field];
  const value = typeof raw === "number" ? String(raw) : typeof raw === "string" ? raw.trim() : "";
  if (!value && !required) return "";
  if (!/^\d{1,13}$/.test(value) || (!allowZero && BigInt(value) === 0n)) {
    throw new InputError(`${field} inválido.`);
  }
  return value;
}

function date(body: Body, field: string, required = false): string {
  const value = text(body, field, 10);
  if (!value && !required) return "";
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) throw new InputError(`${field} inválida.`);
  const parsed = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== value) {
    throw new InputError(`${field} inválida.`);
  }
  return value;
}

function timestamp(body: Body, field: string, required = false): string {
  const value = text(body, field, 40);
  if (!value && !required) return "";
  if (Number.isNaN(Date.parse(value))) throw new InputError(`${field} inválida.`);
  return value;
}

function bool(body: Body, field: string): boolean | null {
  const raw = body[field];
  if (raw === undefined || raw === null || raw === "") return null;
  if (typeof raw === "boolean") return raw;
  if (raw === "true" || raw === "false") return raw === "true";
  throw new InputError(`${field} inválido.`);
}

function oneOf<T extends string>(
  body: Body,
  field: string,
  options: readonly T[],
  fallback?: T,
): T {
  const value = text(body, field, 40).toUpperCase();
  if (!value && fallback) return fallback;
  if (!options.includes(value as T)) throw new InputError(`${field} inválido.`);
  return value as T;
}

function damages(body: Body, field: string): Record<string, unknown>[] {
  const raw = body[field];
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw) || raw.length > 50) throw new InputError(`${field} inválido.`);
  return raw.map((item) => {
    const entry = (item ?? {}) as Body;
    const estimated = cents(entry, "estimatedCostCents", false, true);
    return {
      area: requiredText(entry, "area", 120),
      description: requiredText(entry, "description", 500),
      severity: oneOf(entry, "severity", ["LOW", "MEDIUM", "HIGH"] as const, "LOW"),
      ...(estimated ? { estimatedCostCents: estimated } : {}),
    };
  });
}

function checklist(body: Body): Record<string, unknown> {
  const raw = body.checklist;
  if (raw === undefined || raw === null) return {};
  if (typeof raw !== "object" || Array.isArray(raw)) throw new InputError("checklist inválido.");
  if (JSON.stringify(raw).length > 8_000) throw new InputError("checklist excede o limite.");
  return raw as Record<string, unknown>;
}

/** Remove chaves vazias para o SQL aplicar o padrão (nullif no comando). */
function compact(input: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(input).filter(
      ([, value]) => value !== "" && value !== null && value !== undefined,
    ),
  );
}

async function resolveOrganization(
  body: Body,
): Promise<{ organizationId: string; tenantId: string }> {
  const tenantSlug = requiredText(body, "tenantSlug", 80);
  const { data, error } = await serviceClient()
    .from("platform_tenants")
    .select("id, organization_id")
    .eq("slug", tenantSlug)
    .eq("status", "ACTIVE")
    .single();
  if (error || !data?.organization_id) throw new InputError("Tenant não encontrado.");
  const explicit = text(body, "organizationId", 64);
  if (explicit && explicit !== String(data.organization_id)) {
    throw new InputError("Tenant e organização incompatíveis.");
  }
  return { organizationId: String(data.organization_id), tenantId: String(data.id) };
}

async function assertRentalModule(tenantId: string, organizationId: string): Promise<void> {
  const { data, error } = await serviceClient()
    .from("tenant_module_entitlements")
    .select("module_code")
    .eq("tenant_id", tenantId)
    .eq("organization_id", organizationId)
    .eq("enabled", true)
    .eq("module_code", "vehicle_rentals");
  if (error) throw new Error("Não foi possível validar os módulos deste tenant.");
  if (!data?.length) throw new Error("Permissão negada: módulo não habilitado para este tenant.");
}

async function requireUser(request: Request) {
  const client = authenticatedClient(request);
  const { data, error } = await client.auth.getUser();
  if (error || !data.user) throw new Error("Sessão inválida.");
  return client;
}

async function rpc(request: Request, functionName: string, input: Record<string, unknown>) {
  const client = await requireUser(request);
  const { data, error } = await client.rpc(functionName, { input });
  if (error) throw new Error(error.message);
  return data;
}

function rpcInput(
  action: RentalAction,
  body: Body,
): { fn: string; input: Record<string, unknown> } {
  const agreementId = uuid(body, "agreementId");
  switch (action) {
    case "generate-charges":
      return {
        fn: "command_rental_generate_charges",
        input: compact({ agreementId, asOfDate: date(body, "asOfDate") }),
      };
    case "update-settings":
      return {
        fn: "command_rental_update_settings",
        input: compact({
          agreementId,
          weeksAhead: integer(body, "weeksAhead", 1, 12, false),
          blockAfterDaysLate: integer(body, "blockAfterDaysLate", 1, 90, false),
          excessMileageMode: body.excessMileageMode
            ? oneOf(body, "excessMileageMode", ["ON_RETURN", "PER_PERIOD"] as const)
            : "",
          fuelChargePerEighthCents: cents(body, "fuelChargePerEighthCents", false, true),
        }),
      };
    case "record-delivery":
      return {
        fn: "command_rental_record_delivery",
        input: compact({
          agreementId,
          deliveredAt: timestamp(body, "deliveredAt"),
          mileage: integer(body, "mileage", 0, 5_000_000, false),
          fuelLevelEighths: integer(body, "fuelLevelEighths", 0, 8),
          damages: damages(body, "damages"),
          checklist: checklist(body),
          notes: text(body, "notes", 2000),
        }),
      };
    case "record-inspection":
      return {
        fn: "command_rental_record_inspection",
        input: compact({
          agreementId,
          performedAt: timestamp(body, "performedAt"),
          mileage: integer(body, "mileage", 0, 5_000_000, false),
          fuelLevelEighths: integer(body, "fuelLevelEighths", 0, 8),
          damages: damages(body, "damages"),
          checklist: checklist(body),
          notes: text(body, "notes", 2000),
          chargeExcess: bool(body, "chargeExcess"),
          chargeDueDate: date(body, "chargeDueDate"),
        }),
      };
    case "record-mileage":
      return {
        fn: "command_rental_record_mileage",
        input: compact({
          agreementId,
          readAt: timestamp(body, "readAt"),
          mileage: integer(body, "mileage", 0, 5_000_000),
          chargeExcess: bool(body, "chargeExcess"),
          chargeDueDate: date(body, "chargeDueDate"),
        }),
      };
    case "charge-deposit":
      return {
        fn: "command_rental_charge_deposit",
        input: compact({
          agreementId,
          amountCents: cents(body, "amountCents", false),
          parts: integer(body, "parts", 1, 12, false),
          firstDueDate: date(body, "firstDueDate"),
        }),
      };
    case "confirm-deposit-refund":
      return {
        fn: "command_rental_confirm_deposit_refund",
        input: compact({
          agreementId,
          refundedAt: timestamp(body, "refundedAt"),
          reference: text(body, "reference", 200),
        }),
      };
    case "add-charge":
      return {
        fn: "command_rental_add_charge",
        input: compact({
          agreementId,
          kind: oneOf(body, "kind", ["DAMAGE", "FUEL", "CLEANING", "OTHER"] as const),
          description: requiredText(body, "description", 300),
          amountCents: cents(body, "amountCents"),
          dueDate: date(body, "dueDate"),
        }),
      };
    case "register-traffic-fine":
      return {
        fn: "command_rental_register_traffic_fine",
        input: compact({
          agreementId,
          assetId: uuid(body, "assetId", false),
          noticeNumber: requiredText(body, "noticeNumber", 40).toUpperCase(),
          infractionAt: timestamp(body, "infractionAt", true),
          infractionCode: text(body, "infractionCode", 40),
          description: requiredText(body, "description", 300),
          location: text(body, "location", 300),
          authority: text(body, "authority", 120),
          amountCents: cents(body, "amountCents"),
          adminFeeCents: cents(body, "adminFeeCents", false, true),
          driverShareBasisPoints: integer(body, "driverShareBasisPoints", 0, 10000, false),
          chargeDriver: bool(body, "chargeDriver"),
          dueDate: date(body, "dueDate"),
        }),
      };
    case "update-traffic-fine":
      return {
        fn: "command_rental_update_traffic_fine",
        input: compact({
          fineId: uuid(body, "fineId"),
          status: oneOf(body, "status", ["CONTESTED", "CHARGED", "CANCELLED"] as const),
          reason: text(body, "reason", 300),
        }),
      };
    case "set-block": {
      const blocked = bool(body, "blocked");
      if (blocked === null) throw new InputError("blocked é obrigatório.");
      return {
        fn: "command_rental_set_block",
        input: { agreementId, blocked, reason: requiredText(body, "reason", 300) },
      };
    }
    case "swap-vehicle":
      return {
        fn: "command_rental_swap_vehicle",
        input: compact({
          agreementId,
          newAssetId: uuid(body, "newAssetId"),
          swappedAt: timestamp(body, "swappedAt"),
          reason: requiredText(body, "reason", 300),
          outMileage: integer(body, "outMileage", 0, 5_000_000),
          outFuelLevelEighths: integer(body, "outFuelLevelEighths", 0, 8),
          outDamages: damages(body, "outDamages"),
          inMileage: integer(body, "inMileage", 0, 5_000_000, false),
          inFuelLevelEighths: integer(body, "inFuelLevelEighths", 0, 8),
          inDamages: damages(body, "inDamages"),
          previousVehicleStatus: oneOf(
            body,
            "previousVehicleStatus",
            ["AVAILABLE", "MAINTENANCE"] as const,
            "MAINTENANCE",
          ),
          newWeeklyAmountCents: cents(body, "newWeeklyAmountCents", false),
          notes: text(body, "notes", 2000),
        }),
      };
    case "close-rental": {
      const extras = body.extraCharges;
      if (extras !== undefined && (!Array.isArray(extras) || extras.length > 30)) {
        throw new InputError("extraCharges inválido.");
      }
      return {
        fn: "command_rental_close",
        input: compact({
          agreementId,
          returnedAt: timestamp(body, "returnedAt"),
          mileage: integer(body, "mileage", 0, 5_000_000),
          fuelLevelEighths: integer(body, "fuelLevelEighths", 0, 8),
          damages: damages(body, "damages"),
          checklist: checklist(body),
          notes: text(body, "notes", 2000),
          extraCharges: (Array.isArray(extras) ? extras : []).map((item) => {
            const entry = (item ?? {}) as Body;
            return {
              kind: oneOf(entry, "kind", ["DAMAGE", "FUEL", "CLEANING", "OTHER"] as const),
              description: requiredText(entry, "description", 300),
              amountCents: cents(entry, "amountCents"),
            };
          }),
          depositAction: oneOf(
            body,
            "depositAction",
            ["APPLY", "REFUND_ALL", "RETAIN_ALL"] as const,
            "APPLY",
          ),
          retentionReason: text(body, "retentionReason", 300),
          assetStatusAfterReturn: body.assetStatusAfterReturn
            ? oneOf(body, "assetStatusAfterReturn", ["AVAILABLE", "MAINTENANCE"] as const)
            : "",
          chargesDueDate: date(body, "chargesDueDate"),
        }),
      };
    }
    default:
      throw new InputError("Ação inválida.");
  }
}

async function runSchedule(request: Request, body: Body) {
  const expected = Deno.env.get("GESTOR_INTERNAL_API_HMAC_SECRET");
  if (!expected || request.headers.get("authorization") !== `Bearer ${expected}`) {
    return null;
  }
  const service = serviceClient();
  const explicit = text(body, "organizationId", 64);
  let organizations: string[];
  if (explicit) {
    if (!UUID.test(explicit)) throw new InputError("organizationId inválido.");
    organizations = [explicit];
  } else {
    const { data, error } = await service
      .from("tenant_module_entitlements")
      .select("organization_id")
      .eq("module_code", "vehicle_rentals")
      .eq("enabled", true);
    if (error) throw new Error("Não foi possível listar os parceiros com locação.");
    organizations = [...new Set((data ?? []).map((row) => String(row.organization_id)))];
  }
  const asOfDate = date(body, "asOfDate");
  const results = [];
  for (const organizationId of organizations) {
    const { data, error } = await service.rpc("command_rental_run_schedule", {
      input: compact({ organizationId, asOfDate }),
    });
    results.push(
      error ? { organizationId, error: error.message } : { organizationId, result: data },
    );
  }
  return results;
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  if (request.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);

  try {
    const body = (await request.json()) as Body;
    const action = text(body, "action", 40) as RentalAction;

    if (action === "run-schedule") {
      const results = await runSchedule(request, body);
      if (!results) return jsonResponse({ error: "Unauthorized" }, 401);
      return jsonResponse({ ok: true, results, requestId: id }, 200);
    }

    const { organizationId, tenantId } = await resolveOrganization(body);
    await assertRentalModule(tenantId, organizationId);
    const idempotencyKey = text(body, "idempotencyKey", 120) || crypto.randomUUID();
    if (idempotencyKey.length < 8) throw new InputError("idempotencyKey inválido.");

    if (action === "request-photo-upload") {
      const mimeType = requiredText(body, "mimeType", 40).toLowerCase();
      const byteSize = integer(body, "byteSize", 1, MAX_PHOTO_BYTES) ?? 0;
      if (!PHOTO_TYPES.has(mimeType)) throw new InputError("Envie fotos JPG, PNG, WEBP ou HEIC.");
      const registered = (await rpc(request, "command_rental_register_inspection_photo", {
        organizationId,
        idempotencyKey,
        inspectionId: uuid(body, "inspectionId"),
        mimeType,
        byteSize,
        caption: text(body, "caption", 200),
      })) as { photoId: string; objectPath: string };
      const { data, error } = await serviceClient()
        .storage.from(PHOTO_BUCKET)
        .createSignedUploadUrl(registered.objectPath);
      if (error || !data) throw new Error("Não foi possível preparar o envio da foto.");
      return jsonResponse(
        {
          ok: true,
          result: {
            photoId: registered.photoId,
            objectPath: registered.objectPath,
            token: data.token,
            signedUrl: data.signedUrl,
          },
          requestId: id,
        },
        201,
      );
    }

    if (action === "confirm-photo-upload") {
      const photoId = uuid(body, "photoId");
      const client = await requireUser(request);
      const { data: photo, error } = await client
        .from("vehicle_rental_inspection_photos")
        .select("id, object_path")
        .eq("id", photoId)
        .eq("organization_id", organizationId)
        .maybeSingle();
      if (error || !photo) throw new InputError("Foto não encontrada.");
      const path = String(photo.object_path);
      const folder = path.slice(0, path.lastIndexOf("/"));
      const fileName = path.slice(path.lastIndexOf("/") + 1);
      const { data: listed, error: listError } = await serviceClient()
        .storage.from(PHOTO_BUCKET)
        .list(folder, { search: fileName, limit: 1 });
      if (listError || !listed?.some((item) => item.name === fileName)) {
        throw new InputError("Arquivo da foto não encontrado no armazenamento.");
      }
      const result = await rpc(request, "command_rental_confirm_inspection_photo", {
        organizationId,
        photoId,
      });
      return jsonResponse({ ok: true, result, requestId: id }, 200);
    }

    if (action === "photo-urls") {
      const inspectionId = uuid(body, "inspectionId");
      // Leitura com o JWT do usuário: a RLS decide quais fotos ele pode ver.
      const client = await requireUser(request);
      const { data: photos, error } = await client
        .from("vehicle_rental_inspection_photos")
        .select("id, object_path")
        .eq("inspection_id", inspectionId)
        .eq("organization_id", organizationId)
        .eq("status", "UPLOADED");
      if (error) throw new Error("Não foi possível carregar as fotos.");
      const paths = (photos ?? []).map((photo) => String(photo.object_path));
      if (!paths.length) return jsonResponse({ ok: true, result: {}, requestId: id }, 200);
      const { data: signed, error: signError } = await serviceClient()
        .storage.from(PHOTO_BUCKET)
        .createSignedUrls(paths, PHOTO_URL_SECONDS);
      if (signError) throw new Error("Não foi possível assinar as fotos.");
      const byPath = new Map((signed ?? []).map((item) => [item.path, item.signedUrl]));
      const result = Object.fromEntries(
        (photos ?? [])
          .map((photo) => [String(photo.id), byPath.get(String(photo.object_path))])
          .filter(([, url]) => Boolean(url)),
      );
      return jsonResponse({ ok: true, result, requestId: id }, 200);
    }

    const { fn, input } = rpcInput(action, body);
    const result = await rpc(request, fn, { ...input, organizationId, idempotencyKey });
    return jsonResponse(
      {
        ok: true,
        result: action === "close-rental" ? withGatewayCancellationNotice(result) : result,
        requestId: id,
      },
      200,
    );
  } catch (error) {
    const message = error instanceof Error ? error.message : "Falha inesperada.";
    const status =
      error instanceof InputError
        ? 422
        : message.includes("Sessão")
          ? 401
          : /permission|permiss|module is not enabled/i.test(message)
            ? 403
            : /not found|não encontr/i.test(message)
              ? 404
              : /idempotency key reused/i.test(message)
                ? 409
                : /cannot|must|invalid|required|only|already|before|after|positive|between|limit/i.test(
                      message,
                    )
                  ? 422
                  : 500;
    return errorResponse(error, id, status);
  }
});
