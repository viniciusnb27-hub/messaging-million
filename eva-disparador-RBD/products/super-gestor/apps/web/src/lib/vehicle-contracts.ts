import type { ChargeTerms, ScheduleFrequency } from "@yatta/domain";
// Entrada do @yatta/documents sem dependências do Node.
import {
  buildVehicleRentalContractData,
  buildVehicleSaleContractData,
  createVehicleContractDocument,
  type ContractVehicleInput,
  type RentalFrequency,
  type Responsibility,
  type VehicleContractDocument,
  type VehicleContractKind,
  type VehicleRentalContractInput,
  type VehicleSaleContractInput,
} from "@yatta/documents/browser";
import {
  vehicleRentalTemplate as rentalTemplate,
  vehicleSaleTemplate as saleTemplate,
} from "@yatta/documents/vehicle-contract-templates";
import {
  vehicleRentals as mockVehicleRentals,
  vehicleSales as mockVehicleSales,
} from "../data/assets-mock-data";
import { env } from "./env";
import { gestorFunction } from "./edge-functions";
import { supabase } from "./supabase";

export type { VehicleContractDocument, VehicleContractKind };

type Row = Record<string, unknown>;

export interface VehicleContractRows {
  agreement: Row;
  organization: Row | null;
  counterparty: Row | null;
  asset: Row | null;
  vehicle: Row | null;
  /** `vehicle_sales` ou `vehicle_rentals`, conforme o tipo. */
  detail: Row;
  /** `receivable_plans` do acordo, com os termos gravados no cadastro. */
  plan: Row | null;
  /**
   * Dados decifrados no servidor pela Edge Function `contract-data`. Sem eles
   * (modo mock ou falha da função), o contrato sai com os dados mascarados.
   */
  sensitive?: ContractSensitiveData | null;
}

export interface ContractAddressData {
  postalCode?: string | null;
  street?: string | null;
  number?: string | null;
  complement?: string | null;
  district?: string | null;
  city?: string | null;
  state?: string | null;
}

/** Bloco `sensitive` da resposta da Edge Function `contract-data`. */
export interface ContractSensitiveData {
  vehicle?: { plate?: string | null; renavam?: string | null; chassis?: string | null };
  counterparty?: {
    identifier?: string | null;
    identifierType?: string | null;
    driverLicenseNumber?: string | null;
    address?: ContractAddressData | null;
  };
  organization?: { taxId?: string | null };
}

// ---------------------------------------------------------------------------
// Leitura defensiva das colunas
// ---------------------------------------------------------------------------

function str(row: Row | null | undefined, key: string): string | null {
  const value = row?.[key];
  if (value === null || value === undefined) return null;
  if (typeof value === "string") return value.trim() ? value : null;
  if (typeof value === "number" || typeof value === "bigint") return String(value);
  return null;
}

function int(row: Row | null | undefined, key: string): number | null {
  const value = row?.[key];
  if (value === null || value === undefined || value === "") return null;
  const parsed = Number(value);
  return Number.isFinite(parsed) ? Math.trunc(parsed) : null;
}

function cents(row: Row | null | undefined, key: string): bigint | null {
  const value = row?.[key];
  if (value === null || value === undefined || value === "") return null;
  if (typeof value === "bigint") return value;
  if (typeof value === "number" && Number.isSafeInteger(value)) return BigInt(value);
  if (typeof value === "string" && /^-?\d+$/.test(value)) return BigInt(value);
  return null;
}

function isoDate(value: string | null): string | null {
  return value ? value.slice(0, 10) : null;
}

function jsonField(row: Row | null | undefined, key: string): Row {
  const value = row?.[key];
  return value && typeof value === "object" && !Array.isArray(value) ? (value as Row) : {};
}

/** Lê um valor opcional do snapshot de termos ou dos metadados do acordo. */
function agreementOption(agreement: Row, key: string): unknown {
  const terms = jsonField(agreement, "terms_snapshot");
  if (terms[key] !== undefined) return terms[key];
  return jsonField(agreement, "metadata")[key];
}

function documentLabel(type: string | null, last4: string | null): string | null {
  if (!last4) return null;
  return `${type ?? "Documento"} final ${last4}`;
}

function clean(value: string | null | undefined): string | null {
  const trimmed = value?.trim();
  return trimmed ? trimmed : null;
}

/** "CPF 123.456.789-00" / "CNPJ 12.345.678/0001-90" (aceita CNPJ alfanumérico). */
export function formatDocument(
  type: string | null,
  value: string | null | undefined,
): string | null {
  const raw = clean(value)
    ?.toUpperCase()
    .replace(/[^0-9A-Z]/g, "");
  if (!raw) return null;
  if (raw.length === 11 && type !== "CNPJ") {
    return `CPF ${raw.replace(/^(\d{3})(\d{3})(\d{3})(\d{2})$/, "$1.$2.$3-$4")}`;
  }
  if (raw.length === 14) {
    return `CNPJ ${raw.replace(/^(.{2})(.{3})(.{3})(.{4})(.{2})$/, "$1.$2.$3/$4-$5")}`;
  }
  return `${type ?? "Documento"} ${raw}`;
}

/** Endereço em uma linha: "Rua X, 100, ap 1, Centro, Cascavel/PR, CEP 85801-000". */
export function formatAddress(address: ContractAddressData | null | undefined): string | null {
  if (!address) return null;
  const street = clean(address.street);
  const city = clean(address.city);
  const state = clean(address.state);
  const postalCode = clean(address.postalCode)?.replace(/\D/g, "") ?? null;
  const parts = [
    street,
    clean(address.number) ?? (street ? "s/n" : null),
    clean(address.complement),
    clean(address.district),
    city && state ? `${city}/${state}` : (city ?? state),
    postalCode?.length === 8 ? `CEP ${postalCode.slice(0, 5)}-${postalCode.slice(5)}` : null,
  ].filter((part): part is string => Boolean(part));
  return street || city ? parts.join(", ") : null;
}

/** Endereço gravado em texto no cadastro (migration 202610170020). */
function counterpartyAddress(counterparty: Row | null): ContractAddressData | null {
  if (!counterparty) return null;
  return {
    postalCode: str(counterparty, "postal_code"),
    street: str(counterparty, "street"),
    number: str(counterparty, "number"),
    complement: str(counterparty, "complement"),
    district: str(counterparty, "district"),
    city: str(counterparty, "city"),
    state: str(counterparty, "state"),
  };
}

function responsibility(value: string | null, fallback: Responsibility): Responsibility {
  return value === "OWNER" || value === "DRIVER" || value === "SHARED" ? value : fallback;
}

function contractDate(agreement: Row): string {
  return (
    isoDate(str(agreement, "signed_at")) ??
    isoDate(str(agreement, "starts_at")) ??
    isoDate(str(agreement, "created_at")) ??
    new Date().toISOString().slice(0, 10)
  );
}

function organizationInput(organization: Row | null, sensitive?: ContractSensitiveData | null) {
  return {
    legalName: str(organization, "legal_name") ?? "",
    tradeName: str(organization, "trade_name"),
    documentLabel:
      formatDocument("CNPJ", sensitive?.organization?.taxId) ??
      documentLabel("CNPJ", str(organization, "tax_id_last4")),
  };
}

function partyInput(counterparty: Row | null, sensitive?: ContractSensitiveData | null) {
  const identifierType =
    clean(sensitive?.counterparty?.identifierType) ?? str(counterparty, "identifier_type");
  return {
    name: str(counterparty, "legal_name") ?? str(counterparty, "display_name") ?? "",
    documentLabel:
      formatDocument(identifierType, sensitive?.counterparty?.identifier) ??
      documentLabel(identifierType, str(counterparty, "identifier_last4")),
    address:
      formatAddress(sensitive?.counterparty?.address) ??
      formatAddress(counterpartyAddress(counterparty)),
    phone: str(counterparty, "billing_contact_masked"),
    email: str(counterparty, "billing_email_masked"),
  };
}

function driverLicenseLabel(
  counterparty: Row | null,
  sensitive?: ContractSensitiveData | null,
): string | null {
  const full = clean(sensitive?.counterparty?.driverLicenseNumber);
  if (full) return full;
  const last4 = str(counterparty, "driver_license_last4");
  return last4 ? `final ${last4}` : null;
}

function vehicleInput(
  asset: Row | null,
  vehicle: Row | null,
  sensitive?: ContractSensitiveData | null,
): ContractVehicleInput {
  const chassisLast6 = str(vehicle, "chassis_last6");
  return {
    make: str(vehicle, "make") ?? str(asset, "name") ?? "",
    model: str(vehicle, "model") ?? "",
    trim: str(vehicle, "trim"),
    manufactureYear: int(vehicle, "manufacture_year") ?? 0,
    modelYear: int(vehicle, "model_year") ?? 0,
    color: str(vehicle, "color"),
    fuel: str(vehicle, "fuel"),
    // Placa, Renavam e chassi completos ficam cifrados no banco e só chegam
    // decifrados pela Edge Function contract-data. Sem ela, o contrato usa a
    // placa mascarada e o final do chassi.
    plate: clean(sensitive?.vehicle?.plate) ?? str(vehicle, "plate_masked"),
    renavam: clean(sensitive?.vehicle?.renavam),
    chassis: clean(sensitive?.vehicle?.chassis) ?? (chassisLast6 ? `final ${chassisLast6}` : null),
    mileage: int(vehicle, "mileage"),
  };
}

/**
 * Termos gravados no plano de recebíveis (migration 202610170003). Antes dela,
 * a mora era diária (`daily_interest_basis_points`) e o desconto se chamava
 * `early_discount_basis_points`.
 */
export function chargeTermsFromPlan(plan: Row | null): ChargeTerms {
  const rate = int(plan, "financing_monthly_rate_basis_points") ?? 0;
  const method = str(plan, "amortization_method");
  const monthlyLate = int(plan, "late_interest_monthly_basis_points");
  const dailyLate = int(plan, "daily_interest_basis_points") ?? 0;
  return {
    financingMonthlyRateBasisPoints: rate,
    amortizationMethod: method === "PRICE" || (method === null && rate > 0) ? "PRICE" : "LINEAR",
    lateFeeBasisPoints: int(plan, "late_fee_basis_points") ?? 0,
    lateInterestMonthlyBasisPoints: monthlyLate && monthlyLate > 0 ? monthlyLate : dailyLate * 30,
    graceDays: int(plan, "grace_days") ?? 0,
    earlyPaymentDiscountBasisPoints:
      int(plan, "early_payment_discount_basis_points") ??
      int(plan, "early_discount_basis_points") ??
      0,
  };
}

export function vehicleSaleInputFromRows(rows: VehicleContractRows): VehicleSaleContractInput {
  const { agreement, detail: sale, plan } = rows;
  const frequency = (str(sale, "installment_frequency") ?? "MONTHLY") as ScheduleFrequency;
  const tradeInValue = cents(sale, "trade_in_value_cents");
  const forumCity = agreementOption(agreement, "forumCity");
  return {
    agreementId: String(agreement.id),
    contractNumber: str(agreement, "number") ?? "",
    contractDate: contractDate(agreement),
    seller: organizationInput(rows.organization, rows.sensitive),
    buyer: partyInput(rows.counterparty, rows.sensitive),
    vehicle: vehicleInput(rows.asset, rows.vehicle, rows.sensitive),
    salePriceCents: cents(sale, "sale_price_cents") ?? 0n,
    downPaymentCents: cents(sale, "down_payment_cents") ?? 0n,
    financedPrincipalCents: cents(sale, "financed_principal_cents") ?? 0n,
    tradeIn:
      tradeInValue && tradeInValue > 0n
        ? { description: str(sale, "trade_in_asset_description") ?? "", valueCents: tradeInValue }
        : null,
    installmentCount: int(sale, "installment_count") ?? int(plan, "installment_count") ?? 1,
    firstDueDate: isoDate(str(sale, "first_due_date") ?? str(plan, "first_due_date")),
    frequency,
    terms: chargeTermsFromPlan(plan),
    deliveryDate: isoDate(str(sale, "delivery_date")),
    forumCity: typeof forumCity === "string" ? forumCity : null,
  };
}

export function vehicleRentalInputFromRows(rows: VehicleContractRows): VehicleRentalContractInput {
  const { agreement, detail: rental, plan } = rows;
  const terms = chargeTermsFromPlan(plan);
  const frequency = (str(rental, "rental_frequency") ?? "WEEKLY") as RentalFrequency;
  const option = (key: string) => {
    const value = agreementOption(agreement, key);
    return typeof value === "number" && Number.isSafeInteger(value) ? value : null;
  };
  const forumCity = agreementOption(agreement, "forumCity");
  return {
    agreementId: String(agreement.id),
    contractNumber: str(agreement, "number") ?? "",
    contractDate: contractDate(agreement),
    lessor: organizationInput(rows.organization, rows.sensitive),
    lessee: {
      ...partyInput(rows.counterparty, rows.sensitive),
      driverLicense: driverLicenseLabel(rows.counterparty, rows.sensitive),
      driverLicenseExpiresAt: isoDate(str(rental, "driver_license_expires_at")),
    },
    vehicle: vehicleInput(rows.asset, rows.vehicle, rows.sensitive),
    frequency,
    rentalAmountCents: cents(rental, "rental_amount_cents") ?? 0n,
    securityDepositCents: cents(rental, "security_deposit_cents") ?? 0n,
    startMileage: int(rental, "start_mileage") ?? 0,
    mileageLimitPerPeriod: int(rental, "mileage_limit_per_period"),
    excessMileageAmountCents: cents(rental, "excess_mileage_amount_cents"),
    maintenanceResponsibility: responsibility(str(rental, "maintenance_responsibility"), "OWNER"),
    insuranceResponsibility: responsibility(str(rental, "insurance_responsibility"), "OWNER"),
    trafficFineResponsibility: responsibility(str(rental, "traffic_fine_responsibility"), "DRIVER"),
    rideHailingPlatform: str(rental, "ride_hailing_platform"),
    startsAt: isoDate(str(agreement, "starts_at")),
    endsAt: isoDate(str(agreement, "ends_at")),
    firstDueDate: isoDate(str(plan, "first_due_date")),
    terms: {
      lateFeeBasisPoints: terms.lateFeeBasisPoints,
      lateInterestMonthlyBasisPoints: terms.lateInterestMonthlyBasisPoints,
      graceDays: terms.graceDays,
    },
    blockAfterDaysLate: option("blockAfterDaysLate"),
    terminationNoticeDays: option("terminationNoticeDays"),
    forumCity: typeof forumCity === "string" ? forumCity : null,
  };
}

// ---------------------------------------------------------------------------
// Supabase
// ---------------------------------------------------------------------------

async function single(table: string, column: string, value: unknown): Promise<Row | null> {
  if (value === null || value === undefined) return null;
  const { data, error } = await supabase
    .from(table)
    .select("*")
    .eq(column, value)
    .maybeSingle<Row>();
  if (error) throw new Error(`Não foi possível ler ${table}: ${error.message}`);
  return data ?? null;
}

/**
 * Plano original do acordo. Depois da 202610170011 o acordo pode ter planos de
 * renegociação e cobranças avulsas; a minuta usa o primeiro plano não avulso.
 */
async function originalPlan(agreementId: string): Promise<Row | null> {
  const { data, error } = await supabase
    .from("receivable_plans")
    .select("*")
    .eq("agreement_id", agreementId)
    .neq("schedule_type", "STANDALONE_CHARGE")
    .order("created_at", { ascending: true })
    .limit(1);
  if (error) throw new Error(`Não foi possível ler receivable_plans: ${error.message}`);
  return ((data as Row[] | null) ?? [])[0] ?? null;
}

/** Leitura direta (RLS): placa e CPF mascarados, sem Renavam. Fallback da função. */
async function loadRows(
  agreementId: string,
  kind: VehicleContractKind,
): Promise<VehicleContractRows> {
  const agreement = await single("asset_agreements", "id", agreementId);
  if (!agreement) throw new Error("Acordo não encontrado ou sem permissão de leitura.");
  if (agreement.agreement_type !== kind) {
    throw new Error("O acordo não corresponde ao tipo de contrato solicitado.");
  }
  const detailTable = kind === "VEHICLE_SALE" ? "vehicle_sales" : "vehicle_rentals";
  const [detail, organization, asset, vehicle, plan] = await Promise.all([
    single(detailTable, "agreement_id", agreementId),
    single("organizations", "id", agreement.organization_id),
    single("business_assets", "id", agreement.asset_id),
    single("vehicles", "asset_id", agreement.asset_id),
    originalPlan(agreementId),
  ]);
  if (!detail) throw new Error("Dados da venda ou locação não encontrados.");
  const counterpartyId =
    kind === "VEHICLE_RENTAL"
      ? (detail.driver_counterparty_id ?? agreement.counterparty_id)
      : agreement.counterparty_id;
  const counterparty = await single("counterparties", "id", counterpartyId);
  return { agreement, organization, counterparty, asset, vehicle, detail, plan };
}

export const CONTRACT_DATA_FUNCTION = gestorFunction("contract-data");

interface ContractDataResponse {
  ok?: boolean;
  contract?: Partial<VehicleContractRows> & { sensitive?: ContractSensitiveData | null };
  error?: { message?: string };
}

function isRow(value: unknown): value is Row {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function rowOrNull(value: unknown): Row | null {
  return isRow(value) ? value : null;
}

/**
 * Dados completos pela Edge Function contract-data: placa, Renavam, chassi,
 * CPF/CNPJ, CNH e endereço decifrados no servidor, com auditoria do acesso.
 */
export async function loadContractData(
  agreementId: string,
  kind: VehicleContractKind,
): Promise<VehicleContractRows> {
  const response = await supabase.functions.invoke<ContractDataResponse>(CONTRACT_DATA_FUNCTION, {
    body: { agreementId },
  });
  if (response.error) throw new Error("Dados completos do contrato indisponíveis.");
  const contract = response.data?.contract;
  if (!response.data?.ok || !contract || !isRow(contract.agreement) || !isRow(contract.detail)) {
    throw new Error(response.data?.error?.message ?? "Resposta inválida de contract-data.");
  }
  if (contract.agreement.agreement_type !== kind) {
    throw new Error("O acordo não corresponde ao tipo de contrato solicitado.");
  }
  return {
    agreement: contract.agreement,
    organization: rowOrNull(contract.organization),
    counterparty: rowOrNull(contract.counterparty),
    asset: rowOrNull(contract.asset),
    vehicle: rowOrNull(contract.vehicle),
    detail: contract.detail,
    plan: rowOrNull(contract.plan),
    sensitive: isRow(contract.sensitive) ? contract.sensitive : null,
  };
}

/** Função contract-data primeiro; se falhar, leitura direta com dados mascarados. */
export async function loadVehicleContractRows(
  agreementId: string,
  kind: VehicleContractKind,
): Promise<VehicleContractRows> {
  try {
    return await loadContractData(agreementId, kind);
  } catch (error) {
    console.warn("contract-data indisponível; contrato com dados mascarados.", error);
    return loadRows(agreementId, kind);
  }
}

// ---------------------------------------------------------------------------
// Dados de demonstração (VITE_USE_MOCKS)
// ---------------------------------------------------------------------------

function demoRows(agreementId: string, kind: VehicleContractKind): VehicleContractRows {
  const organization = {
    legal_name: "Celomar Veículos Ltda.",
    trade_name: "Celomar",
    tax_id_last4: "0190",
  };
  const today = new Date().toISOString().slice(0, 10);
  const nextMonth = new Date();
  nextMonth.setMonth(nextMonth.getMonth() + 1);
  if (kind === "VEHICLE_SALE") {
    const row = mockVehicleSales.find((item) => item.id === agreementId) ?? mockVehicleSales[0];
    const installments = Number(row.installments) || 1;
    const installment = row.mode === "INSTALLMENT" && installments > 1;
    return {
      agreement: { id: agreementId, number: row.number, starts_at: today, agreement_type: kind },
      organization,
      counterparty: {
        display_name: row.customer,
        identifier_type: "CPF",
        identifier_last4: "8900",
      },
      asset: { name: row.vehicle },
      vehicle: {
        make: row.vehicle.split(" ")[0],
        model: row.vehicle.split(" ").slice(1, -1).join(" "),
        manufacture_year: Number(row.vehicle.split(" ").at(-1)) || 2022,
        model_year: Number(row.vehicle.split(" ").at(-1)) || 2022,
        plate_masked: "***1D23",
        chassis_last6: "123456",
        mileage: 43280,
      },
      detail: {
        sale_price_cents: 5_800_000,
        down_payment_cents: installment ? 1_000_000 : 5_800_000,
        financed_principal_cents: installment ? 4_800_000 : 0,
        installment_count: installment ? installments : 1,
        installment_frequency: "MONTHLY",
        first_due_date: nextMonth.toISOString().slice(0, 10),
        delivery_date: today,
      },
      plan: {
        financing_monthly_rate_basis_points: installment ? 199 : 0,
        amortization_method: installment ? "PRICE" : "LINEAR",
        late_fee_basis_points: 200,
        late_interest_monthly_basis_points: 100,
        grace_days: 3,
        early_payment_discount_basis_points: 0,
      },
    };
  }
  const row = mockVehicleRentals.find((item) => item.id === agreementId) ?? mockVehicleRentals[0];
  return {
    agreement: {
      id: agreementId,
      number: row.number,
      starts_at: today,
      agreement_type: kind,
      terms_snapshot: { blockAfterDaysLate: 3, terminationNoticeDays: 7 },
    },
    organization,
    counterparty: { display_name: row.driver, identifier_type: "CPF", identifier_last4: "4455" },
    asset: { name: row.vehicle },
    vehicle: {
      make: row.vehicle.split(" ")[0],
      model: row.vehicle.split(" ").slice(1, -1).join(" "),
      manufacture_year: Number(row.vehicle.split(" ").at(-1)) || 2023,
      model_year: Number(row.vehicle.split(" ").at(-1)) || 2023,
      plate_masked: "***4E56",
      chassis_last6: "654321",
    },
    detail: {
      rental_frequency: row.frequency,
      rental_amount_cents: 65_000,
      security_deposit_cents: 100_000,
      start_mileage: Number(row.mileage.replace(/\D/g, "")) || 0,
      mileage_limit_per_period: 2000,
      excess_mileage_amount_cents: 50,
      maintenance_responsibility: "OWNER",
      insurance_responsibility: "OWNER",
      traffic_fine_responsibility: "DRIVER",
      ride_hailing_platform: "Uber e 99",
    },
    plan: {
      first_due_date: today,
      late_fee_basis_points: 200,
      late_interest_monthly_basis_points: 100,
      grace_days: 1,
    },
  };
}

// ---------------------------------------------------------------------------
// Geração
// ---------------------------------------------------------------------------

export function renderVehicleContractFromRows(
  rows: VehicleContractRows,
  kind: VehicleContractKind,
): Promise<VehicleContractDocument> {
  if (kind === "VEHICLE_SALE") {
    return createVehicleContractDocument({
      kind,
      template: saleTemplate,
      data: buildVehicleSaleContractData(vehicleSaleInputFromRows(rows)),
    });
  }
  return createVehicleContractDocument({
    kind,
    template: rentalTemplate,
    data: buildVehicleRentalContractData(vehicleRentalInputFromRows(rows)),
  });
}

/** Lê o acordo (ou os dados de demonstração) e monta o contrato em HTML. */
export async function generateVehicleContract(
  agreementId: string,
  kind: VehicleContractKind,
): Promise<VehicleContractDocument> {
  const rows = env.useMocks
    ? demoRows(agreementId, kind)
    : await loadVehicleContractRows(agreementId, kind);
  return renderVehicleContractFromRows(rows, kind);
}
