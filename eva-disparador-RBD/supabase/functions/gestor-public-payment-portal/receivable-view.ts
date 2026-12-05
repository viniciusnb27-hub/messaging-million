// Parcela devolvida pelo portal público de segunda via (ações verify e list).
//
// Para parcelas de venda e locação de veículo o portal acrescenta o modelo, a
// placa mascarada e o total de parcelas do plano. A placa só existe cifrada
// (vehicles.encrypted_vehicle_data); é decifrada aqui no servidor e sai sempre
// mascarada ("RTA4F21" -> "RTA-**21"). Nenhum outro dado do veículo (Renavam,
// chassi) nem id interno do bem sai na resposta.

export type Row = Record<string, unknown>;

export interface PublicReceivable {
  installmentId: string;
  receivableSource: unknown;
  agreementNumber: unknown;
  agreementType: unknown;
  assetName: unknown;
  vehicleModel?: string;
  vehiclePlate?: string;
  sequence: number;
  installmentCount?: number;
  dueDate: unknown;
  originalAmountCents: string;
  paidAmountCents: string;
  status: unknown;
  daysLate: number;
  daysUntilDue: number;
  discountCents: string;
  lateFeeCents: string;
  interestCents: string;
  correctionCents: string;
  updatedAmountCents: string;
}

// Colunas lidas de app_public_payment_directory_v2 (vehicle_* e
// installment_count vêm da migration 202610170022).
export const PUBLIC_RECEIVABLE_COLUMNS = [
  "receivable_source",
  "receivable_id",
  "agreement_number",
  "agreement_type",
  "asset_name",
  "vehicle_asset_id",
  "vehicle_model",
  "installment_count",
  "sequence",
  "due_date",
  "original_amount_cents",
  "paid_amount_cents",
  "status",
  "days_late",
  "days_until_due",
  "discount_cents",
  "late_fee_cents",
  "interest_cents",
  "correction_cents",
  "updated_amount_cents",
].join(",");

const PLATE = /^[A-Z]{3}\d[A-Z0-9]\d{2}$/;

// Placa mascarada: três letras e os dois últimos caracteres. Placa fora do
// padrão (antigo ou Mercosul) não é exibida.
export function maskVehiclePlate(value: unknown): string | undefined {
  const plate = String(value ?? "")
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, "");
  if (!PLATE.test(plate)) return undefined;
  return `${plate.slice(0, 3)}-**${plate.slice(-2)}`;
}

export type Decrypt = (ciphertext: string) => Promise<Record<string, unknown>>;

// Placas mascaradas por id do bem. Falha ao decifrar um veículo só omite a placa
// dele; a lista de parcelas continua.
export async function maskedPlatesByAsset(vehicles: Row[], decrypt: Decrypt) {
  const plates = new Map<string, string>();
  for (const vehicle of vehicles) {
    const ciphertext = vehicle.encrypted_vehicle_data;
    if (typeof ciphertext !== "string" || !ciphertext) continue;
    try {
      const masked = maskVehiclePlate((await decrypt(ciphertext)).plate);
      if (masked) plates.set(String(vehicle.asset_id), masked);
    } catch {
      // Cifra inválida ou chave trocada: segue sem a placa.
    }
  }
  return plates;
}

export function vehicleAssetIds(rows: Row[]): string[] {
  return [
    ...new Set(
      rows.map((row) => (row.vehicle_asset_id ? String(row.vehicle_asset_id) : "")).filter(Boolean),
    ),
  ];
}

function positiveInteger(value: unknown): number | undefined {
  const parsed = Number(value);
  return Number.isInteger(parsed) && parsed > 0 ? parsed : undefined;
}

export function publicReceivable(row: Row, plates: Map<string, string>): PublicReceivable {
  const vehicleModel = typeof row.vehicle_model === "string" ? row.vehicle_model.trim() : "";
  const vehiclePlate = row.vehicle_asset_id ? plates.get(String(row.vehicle_asset_id)) : undefined;
  const installmentCount = positiveInteger(row.installment_count);
  return {
    installmentId: String(row.receivable_id),
    receivableSource: row.receivable_source,
    agreementNumber: row.agreement_number,
    agreementType: row.agreement_type,
    assetName: row.asset_name,
    ...(vehicleModel ? { vehicleModel } : {}),
    ...(vehiclePlate ? { vehiclePlate } : {}),
    sequence: Number(row.sequence ?? 1),
    ...(installmentCount ? { installmentCount } : {}),
    dueDate: row.due_date,
    originalAmountCents: String(row.original_amount_cents ?? 0),
    paidAmountCents: String(row.paid_amount_cents ?? 0),
    status: row.status,
    daysLate: Number(row.days_late ?? 0),
    daysUntilDue: Number(row.days_until_due ?? 0),
    discountCents: String(row.discount_cents ?? 0),
    lateFeeCents: String(row.late_fee_cents ?? 0),
    interestCents: String(row.interest_cents ?? 0),
    correctionCents: String(row.correction_cents ?? 0),
    updatedAmountCents: String(row.updated_amount_cents ?? 0),
  };
}
