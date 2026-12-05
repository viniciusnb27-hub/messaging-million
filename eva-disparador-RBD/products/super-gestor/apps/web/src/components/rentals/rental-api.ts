import { gestorBucket, gestorFunction } from "../../lib/edge-functions";
import { env } from "../../lib/env";
import { supabase } from "../../lib/supabase";
import { invokeAssetOperation } from "../../lib/asset-operations";
import { useMockRentalStore, type MockOnlyAction } from "./rental-mock";
import type {
  RentalCharge,
  RentalDamage,
  RentalInspection,
  RentalOperationAction,
  RentalOperationView,
  RentalPhoto,
} from "./rental-types";
import type { RentalChargeKind } from "./rental-rules";

type Row = Record<string, unknown>;

function asText(value: unknown): string {
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "bigint" || typeof value === "boolean") {
    return String(value);
  }
  return "";
}

function asError(value: unknown): Error {
  if (value instanceof Error) return value;
  if (typeof value === "string") return new Error(value);
  return new Error("Operação não disponível.");
}

/**
 * Chama a Edge Function `rental-operations`. No modo demonstração aplica a
 * mesma regra no estado local.
 */
export async function invokeRentalOperation<T = unknown>(
  action: RentalOperationAction,
  tenantSlug: string,
  payload: Record<string, unknown>,
): Promise<T> {
  if (env.useMocks) {
    const rentalId = asText(payload.agreementId);
    const state = useMockRentalStore.getState().apply(rentalId, action, payload);
    return { ok: true, result: state, demo: true } as T;
  }

  const response = await supabase.functions.invoke(gestorFunction("rental-operations"), {
    body: {
      action,
      tenantSlug,
      idempotencyKey:
        typeof payload.idempotencyKey === "string" ? payload.idempotencyKey : crypto.randomUUID(),
      ...payload,
    },
  });
  if (response.error) throw asError(response.error);
  return response.data as T;
}

/** Emite Pix ou boleto de uma parcela pelo fluxo existente (`asset-operations`). */
export async function issueRentalCharge(
  tenantSlug: string,
  agreementId: string,
  installmentId: string,
  method: "PIX" | "BOLETO",
): Promise<void> {
  if (env.useMocks) {
    useMockRentalStore.getState().apply(agreementId, "issue-charge", { installmentId });
    return;
  }
  await invokeAssetOperation("create-charge", tenantSlug, { installmentId, method });
}

/** Só no modo demonstração: simula a baixa que viria pelo webhook do gateway. */
export function simulateRentalPayment(agreementId: string, installmentId: string): void {
  const action: MockOnlyAction = "simulate-payment";
  useMockRentalStore.getState().apply(agreementId, action, { installmentId });
}

/** Envia uma foto de vistoria para o bucket privado por URL assinada. */
export async function uploadInspectionPhoto(
  tenantSlug: string,
  agreementId: string,
  inspectionId: string,
  file: File,
  caption: string,
): Promise<void> {
  if (env.useMocks) return;
  const upload = await invokeRentalOperation<{
    result: { photoId: string; objectPath: string; token: string };
  }>("request-photo-upload", tenantSlug, {
    agreementId,
    inspectionId,
    fileName: file.name,
    mimeType: file.type,
    byteSize: file.size,
    caption,
  });
  const uploaded = await supabase.storage
    .from(gestorBucket("vehicle-rental-inspections"))
    .uploadToSignedUrl(upload.result.objectPath, upload.result.token, file, {
      contentType: file.type,
    });
  if (uploaded.error) throw asError(uploaded.error);
  await invokeRentalOperation("confirm-photo-upload", tenantSlug, {
    agreementId,
    photoId: upload.result.photoId,
  });
}

// ---------------------------------------------------------------------------
// Leitura no Supabase
// ---------------------------------------------------------------------------

function big(value: unknown): bigint {
  if (value == null || value === "") return 0n;
  return BigInt(asText(value) || "0");
}

function bigOrNull(value: unknown): bigint | null {
  return value == null || value === "" ? null : BigInt(asText(value) || "0");
}

function str(value: unknown): string {
  return asText(value);
}

function strOrNull(value: unknown): string | null {
  return value == null || value === "" ? null : asText(value) || null;
}

function num(value: unknown): number {
  const parsed = Number(value ?? 0);
  return Number.isFinite(parsed) ? parsed : 0;
}

async function select(
  table: string,
  column: string,
  value: string,
  order?: string,
): Promise<Row[]> {
  let query = supabase.from(table).select("*").eq(column, value);
  if (order) query = query.order(order, { ascending: false });
  const { data, error } = await query;
  if (error) throw error;
  return (data ?? []) as Row[];
}

export async function fetchRentalOperation(
  agreementId: string,
): Promise<RentalOperationView | null> {
  if (env.useMocks) return useMockRentalStore.getState().get(agreementId);

  const detailRows = await select("app_vehicle_rental_operation_detail", "id", agreementId);
  const row = detailRows[0];
  if (!row) return null;

  const [
    charges,
    inspections,
    photos,
    fines,
    swaps,
    readings,
    timeline,
    settlements,
    mileageCharges,
    assets,
  ] = await Promise.all([
    select("app_vehicle_rental_charge_directory", "agreement_id", agreementId),
    select("vehicle_rental_inspections", "agreement_id", agreementId, "performed_at"),
    select("vehicle_rental_inspection_photos", "agreement_id", agreementId),
    select("vehicle_rental_traffic_fines", "agreement_id", agreementId, "infraction_at"),
    select("vehicle_rental_vehicle_swaps", "agreement_id", agreementId, "swapped_at"),
    select("vehicle_rental_odometer_readings", "agreement_id", agreementId),
    select("vehicle_rental_timeline", "agreement_id", agreementId, "occurred_at"),
    select("vehicle_rental_settlements", "agreement_id", agreementId),
    select("vehicle_rental_mileage_charges", "agreement_id", agreementId),
    supabase
      .from("app_asset_directory")
      .select("id, name, status, asset_type, mileage")
      .eq("asset_type", "VEHICLE"),
  ]);
  if (assets.error) throw assets.error;
  const assetRows = (assets.data ?? []) as Row[];
  const assetName = new Map(assetRows.map((asset) => [str(asset.id), str(asset.name)]));

  const photosByInspection = new Map<string, RentalPhoto[]>();
  for (const photo of photos) {
    const list = photosByInspection.get(str(photo.inspection_id)) ?? [];
    list.push({
      id: str(photo.id),
      caption: strOrNull(photo.caption),
      status: photo.status === "UPLOADED" ? "UPLOADED" : "PENDING_UPLOAD",
    });
    photosByInspection.set(str(photo.inspection_id), list);
  }

  const settlement = settlements[0];
  const readingOrder = new Map(
    readings.map((reading) => [str(reading.id), num(reading.reading_order)]),
  );
  const billedThrough = mileageCharges
    .map((charge) => str(charge.to_reading_id))
    .sort((left, right) => (readingOrder.get(right) ?? 0) - (readingOrder.get(left) ?? 0))[0];
  return {
    detail: {
      id: str(row.id),
      number: str(row.number),
      agreementStatus: str(row.agreement_status),
      startsAt: str(row.starts_at),
      endsAt: strOrNull(row.ends_at),
      firstDueDate: str(row.first_due_date),
      driver: str(row.driver),
      driverContact: strOrNull(row.driver_contact),
      rideHailingPlatform: strOrNull(row.ride_hailing_platform),
      assetId: str(row.asset_id),
      vehicle: str(row.vehicle),
      plateMasked: strOrNull(row.plate_masked),
      currentMileage: num(row.current_mileage),
      startMileage: num(row.start_mileage),
      weeklyAmountCents: big(row.weekly_amount_cents),
      mileageLimitPerPeriod:
        row.mileage_limit_per_period == null ? null : num(row.mileage_limit_per_period),
      excessMileageAmountCents: bigOrNull(row.excess_mileage_amount_cents),
      trafficFineResponsibility: str(row.traffic_fine_responsibility),
      weeksAhead: num(row.weeks_ahead),
      blockAfterDaysLate: num(row.block_after_days_late),
      excessMileageMode: row.excess_mileage_mode === "PER_PERIOD" ? "PER_PERIOD" : "ON_RETURN",
      fuelChargePerEighthCents: big(row.fuel_charge_per_eighth_cents),
      operationalStatus: str(
        row.operational_status,
      ) as RentalOperationView["detail"]["operationalStatus"],
      deliveredAt: strOrNull(row.delivered_at),
      returnedAt: strOrNull(row.returned_at),
      closedAt: strOrNull(row.closed_at),
      isBlocked: row.is_blocked === true,
      blockSource:
        row.block_source === "AUTOMATIC" || row.block_source === "MANUAL" ? row.block_source : null,
      blockedAt: strOrNull(row.blocked_at),
      blockReason: strOrNull(row.block_reason),
      manualUnblockAt: strOrNull(row.manual_unblock_at),
      deposit: {
        status: (str(row.deposit_status) ||
          "NONE") as RentalOperationView["detail"]["deposit"]["status"],
        amountCents: big(row.deposit_amount_cents),
        paidCents: big(row.deposit_paid_cents),
        appliedCents: big(row.deposit_applied_cents),
        retainedCents: big(row.deposit_retained_cents),
        refundCents: big(row.deposit_refund_cents),
        refundStatus: (str(row.deposit_refund_status) ||
          "NOT_APPLICABLE") as RentalOperationView["detail"]["deposit"]["refundStatus"],
        refundedAt: strOrNull(row.deposit_refunded_at),
      },
      openBalanceCents: big(row.open_balance_cents),
      overdueBalanceCents: big(row.overdue_balance_cents),
      daysLate: num(row.days_late),
    },
    charges: charges
      .map((charge): RentalCharge => ({
        id: str(charge.id),
        sequence: num(charge.sequence),
        kind: str(charge.charge_kind) as RentalChargeKind,
        periodIndex: charge.period_index == null ? null : num(charge.period_index),
        periodStart: strOrNull(charge.period_start),
        periodEnd: strOrNull(charge.period_end),
        description: str(charge.description),
        dueDate: str(charge.due_date),
        originalAmountCents: big(charge.original_amount_cents),
        paidAmountCents: big(charge.paid_amount_cents),
        updatedAmountCents: big(charge.updated_amount_cents),
        status: str(charge.status),
        hasInvoice: charge.invoice_id != null,
        paidAt: strOrNull(charge.paid_at),
        daysLate: num(charge.days_late),
      }))
      .sort((left, right) => left.sequence - right.sequence),
    inspections: inspections.map((inspection): RentalInspection => ({
      id: str(inspection.id),
      assetId: str(inspection.asset_id),
      vehicle: assetName.get(str(inspection.asset_id)) ?? "Veículo",
      kind: str(inspection.inspection_kind) as RentalInspection["kind"],
      performedAt: str(inspection.performed_at),
      mileage: num(inspection.mileage),
      fuelLevelEighths: num(inspection.fuel_level_eighths),
      damages: Array.isArray(inspection.damages) ? (inspection.damages as RentalDamage[]) : [],
      notes: strOrNull(inspection.notes),
      photos: photosByInspection.get(str(inspection.id)) ?? [],
    })),
    fines: fines.map((fine) => ({
      id: str(fine.id),
      noticeNumber: str(fine.notice_number),
      infractionAt: str(fine.infraction_at),
      description: str(fine.description),
      location: strOrNull(fine.location),
      vehicle: assetName.get(str(fine.asset_id)) ?? "Veículo",
      amountCents: big(fine.amount_cents),
      chargedAmountCents: big(fine.charged_amount_cents),
      status: str(fine.status),
      installmentId: strOrNull(fine.installment_id),
      dueDate: strOrNull(fine.due_date),
    })),
    swaps: swaps.map((swap) => ({
      id: str(swap.id),
      swappedAt: str(swap.swapped_at),
      fromVehicle: assetName.get(str(swap.from_asset_id)) ?? "Veículo",
      toVehicle: assetName.get(str(swap.to_asset_id)) ?? "Veículo",
      reason: str(swap.reason),
      previousWeeklyAmountCents: big(swap.previous_weekly_amount_cents),
      newWeeklyAmountCents: big(swap.new_weekly_amount_cents),
    })),
    readings: [...readings]
      .sort((left, right) => num(left.reading_order) - num(right.reading_order))
      .map((reading) => ({
        id: str(reading.id),
        assetId: str(reading.asset_id),
        kind: str(reading.reading_kind) as RentalOperationView["readings"][number]["kind"],
        mileage: num(reading.mileage),
        readAt: str(reading.read_at),
      })),
    timeline: timeline.map((event) => ({
      id: str(event.id),
      type: str(event.event_type),
      summary: str(event.summary),
      occurredAt: str(event.occurred_at),
    })),
    settlement: settlement
      ? {
          returnedAt: str(settlement.returned_at),
          depositAction: str(settlement.deposit_action) as "APPLY" | "REFUND_ALL" | "RETAIN_ALL",
          closingChargesCents: big(settlement.closing_charges_cents),
          openBalanceBeforeOffsetCents: big(settlement.open_balance_before_offset_cents),
          depositPaidCents: big(settlement.deposit_paid_cents),
          depositAppliedCents: big(settlement.deposit_applied_cents),
          depositRetainedCents: big(settlement.deposit_retained_cents),
          depositRefundCents: big(settlement.deposit_refund_cents),
          remainingDueCents: big(settlement.remaining_due_cents),
          status: settlement.status === "SETTLED" ? "SETTLED" : "PENDING_PAYMENT",
          warnings: Array.isArray(settlement.warnings) ? settlement.warnings.map(String) : [],
        }
      : null,
    availableVehicles: assetRows
      .filter((asset) => asset.status === "AVAILABLE")
      .map((asset) => ({ id: str(asset.id), name: str(asset.name), mileage: num(asset.mileage) })),
    billedThroughReadingId: billedThrough ?? null,
    billedExcessKm: mileageCharges.reduce((total, charge) => total + num(charge.excess_km), 0),
  };
}

/** URLs assinadas e temporárias das fotos de uma vistoria. */
export async function fetchInspectionPhotoUrls(
  tenantSlug: string,
  agreementId: string,
  inspectionId: string,
): Promise<Record<string, string>> {
  if (env.useMocks) return {};
  const response = await invokeRentalOperation<{ result: Record<string, string> }>(
    "photo-urls",
    tenantSlug,
    { agreementId, inspectionId },
  );
  return response.result ?? {};
}
