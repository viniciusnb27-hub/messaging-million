import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { gestorBucket, gestorFunction } from "../../lib/edge-functions";
import { env } from "../../lib/env";
import { resolveOrganizationId } from "../../lib/payment-settings";
import { supabase } from "../../lib/supabase";
import {
  addDays,
  assetStatusFromInventory,
  canTransition,
  daysInStock,
  estimateMargin,
  inventoryStatusFromAsset,
  MAX_RESERVATION_DAYS,
  parseIsoDate,
  todayInSaoPaulo,
  validatePriceDraft,
  validateReservationDraft,
  type InventoryStatus,
  type PriceDraft,
} from "./inventory-rules";

/**
 * Estoque de veículos: lê `gestor.app_vehicle_inventory` e `app_vehicle_photos`
 * e escreve só pela Edge Function `vehicle-inventory`. Fotos ficam no bucket
 * privado `gestor-vehicle-photos` e são exibidas por URL assinada de curta duração.
 */

export const VEHICLE_INVENTORY_VIEW = "app_vehicle_inventory";
export const VEHICLE_PHOTOS_VIEW = "app_vehicle_photos";
export const VEHICLE_INVENTORY_FUNCTION = gestorFunction("vehicle-inventory");
export const VEHICLE_PHOTOS_BUCKET = gestorBucket("vehicle-photos");
export const PHOTO_URL_TTL_SECONDS = 3600;
export const MAX_PHOTO_BYTES = 10 * 1024 * 1024;
export const ACCEPTED_PHOTO_TYPES = ["image/jpeg", "image/png", "image/webp"] as const;

export interface InventoryVehicle {
  id: string;
  code: string;
  name: string;
  assetStatus: string;
  inventoryStatus: InventoryStatus;
  make: string;
  model: string;
  trim: string | null;
  manufactureYear: number;
  modelYear: number;
  color: string | null;
  fuel: string | null;
  mileage: number;
  plateMasked: string | null;
  purchasePriceCents: bigint | null;
  listedPriceCents: bigint | null;
  minimumPriceCents: bigint | null;
  preparationCostCents: bigint;
  totalCostCents: bigint;
  estimatedMarginCents: bigint | null;
  estimatedMarginBasisPoints: number | null;
  minimumMarginCents: bigint | null;
  stockEntryDate: string;
  stockExitDate: string | null;
  daysInStock: number;
  reservationSource: "MANUAL" | "AGREEMENT" | null;
  reservedCounterpartyId: string | null;
  reservedCustomer: string | null;
  reservedUntil: string | null;
  reservationExpired: boolean;
  reservationNotes: string | null;
  photoCount: number;
  coverPhotoPath: string | null;
  coverPhotoUrl: string | null;
}

export interface VehiclePhoto {
  id: string;
  objectPath: string;
  fileName: string;
  caption: string | null;
  isCover: boolean;
  url: string | null;
}

export interface ReserveInput {
  counterpartyId: string;
  reservedUntil: string;
  notes?: string;
}

export interface InventoryRepository {
  list(tenantSlug: string): Promise<InventoryVehicle[]>;
  photos(tenantSlug: string, assetId: string): Promise<VehiclePhoto[]>;
  updatePrice(tenantSlug: string, assetId: string, draft: PriceDraft): Promise<void>;
  reserve(tenantSlug: string, assetId: string, input: ReserveInput): Promise<void>;
  release(tenantSlug: string, assetId: string, reason?: string): Promise<void>;
  uploadPhoto(
    tenantSlug: string,
    assetId: string,
    file: File,
    options: { isCover: boolean },
  ): Promise<void>;
}

export function validatePhotoFile(file: { type: string; size: number }): string | null {
  if (!(ACCEPTED_PHOTO_TYPES as readonly string[]).includes(file.type)) {
    return "Envie foto em JPG, PNG ou WebP.";
  }
  if (file.size <= 0 || file.size > MAX_PHOTO_BYTES) return "Cada foto pode ter até 10 MB.";
  return null;
}

function throwFirstError(errors: Record<string, string>): void {
  const message = Object.values(errors)[0];
  if (message) throw new Error(message);
}

// ---------------------------------------------------------------------------
// Conversão da view
// ---------------------------------------------------------------------------

type Row = Record<string, unknown>;

function text(value: unknown): string | null {
  if (value === null || value === undefined || value === "") return null;
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "bigint" || typeof value === "boolean") {
    return String(value);
  }
  return null;
}

function cents(value: unknown): bigint | null {
  const raw = text(value);
  if (raw === null || !/^-?\d+$/.test(raw)) return null;
  return BigInt(raw);
}

function integer(value: unknown, fallback = 0): number {
  const parsed = Number(text(value) ?? fallback);
  return Number.isFinite(parsed) ? Math.trunc(parsed) : fallback;
}

export function mapInventoryRow(row: Row): InventoryVehicle {
  const status =
    inventoryStatusFromAsset(text(row.asset_status)) ??
    (text(row.inventory_status) as InventoryStatus | null) ??
    "INATIVO";
  const source = text(row.reservation_source);
  return {
    id: text(row.asset_id) ?? text(row.id) ?? "",
    code: text(row.code) ?? "",
    name: text(row.name) ?? "",
    assetStatus: text(row.asset_status) ?? "",
    inventoryStatus: status,
    make: text(row.make) ?? "",
    model: text(row.model) ?? "",
    trim: text(row.trim),
    manufactureYear: integer(row.manufacture_year),
    modelYear: integer(row.model_year),
    color: text(row.color),
    fuel: text(row.fuel),
    mileage: integer(row.mileage),
    plateMasked: text(row.plate_masked),
    purchasePriceCents: cents(row.purchase_price_cents),
    listedPriceCents: cents(row.listed_price_cents),
    minimumPriceCents: cents(row.minimum_price_cents),
    preparationCostCents: cents(row.preparation_cost_cents) ?? 0n,
    totalCostCents: cents(row.total_cost_cents) ?? 0n,
    estimatedMarginCents: cents(row.estimated_margin_cents),
    estimatedMarginBasisPoints:
      text(row.estimated_margin_basis_points) === null
        ? null
        : integer(row.estimated_margin_basis_points),
    minimumMarginCents: cents(row.minimum_margin_cents),
    stockEntryDate: (text(row.stock_entry_date) ?? "").slice(0, 10),
    stockExitDate: text(row.stock_exit_date)?.slice(0, 10) ?? null,
    daysInStock: integer(row.days_in_stock),
    reservationSource: source === "MANUAL" || source === "AGREEMENT" ? source : null,
    reservedCounterpartyId: text(row.reserved_counterparty_id),
    reservedCustomer: text(row.reserved_customer),
    reservedUntil: text(row.reserved_until)?.slice(0, 10) ?? null,
    reservationExpired: row.reservation_expired === true,
    reservationNotes: text(row.reservation_notes),
    photoCount: integer(row.photo_count),
    coverPhotoPath: text(row.cover_photo_path),
    coverPhotoUrl: null,
  };
}

// ---------------------------------------------------------------------------
// Supabase
// ---------------------------------------------------------------------------

interface FunctionResponse<T> {
  ok?: boolean;
  result?: T;
  error?: { message?: string };
}

async function invokeInventory<T>(
  action: string,
  tenantSlug: string,
  payload: Record<string, unknown>,
): Promise<T> {
  const response = await supabase.functions.invoke<FunctionResponse<T>>(
    VEHICLE_INVENTORY_FUNCTION,
    { body: { action, tenantSlug, idempotencyKey: crypto.randomUUID(), ...payload } },
  );
  if (response.error) {
    // Erro HTTP da função: a mensagem segura vem no corpo { error: { message } }.
    const context: unknown = (response.error as { context?: unknown }).context;
    if (typeof Response !== "undefined" && context instanceof Response) {
      const body = (await context.json().catch(() => null)) as FunctionResponse<T> | null;
      if (body?.error?.message) throw new Error(body.error.message);
    }
    throw new Error("Operação de estoque indisponível.");
  }
  const data = response.data;
  if (!data?.ok) throw new Error(data?.error?.message ?? "Operação de estoque recusada.");
  return data.result as T;
}

async function signedUrls(paths: readonly string[]): Promise<Map<string, string>> {
  const unique = [...new Set(paths.filter(Boolean))];
  const map = new Map<string, string>();
  if (!unique.length) return map;
  const { data, error } = await supabase.storage
    .from(VEHICLE_PHOTOS_BUCKET)
    .createSignedUrls(unique, PHOTO_URL_TTL_SECONDS);
  if (error) return map;
  for (const item of data ?? []) {
    if (item.path && item.signedUrl) map.set(item.path, item.signedUrl);
  }
  return map;
}

function optionalCents(value: bigint | null): string | null {
  return value === null ? null : value.toString();
}

class SupabaseInventoryRepository implements InventoryRepository {
  async list(tenantSlug: string): Promise<InventoryVehicle[]> {
    const organizationId = await resolveOrganizationId(tenantSlug);
    const { data, error } = await supabase
      .from(VEHICLE_INVENTORY_VIEW)
      .select("*")
      .eq("organization_id", organizationId)
      .order("stock_entry_date", { ascending: true });
    if (error) throw new Error("Não foi possível carregar o estoque.");
    const vehicles = ((data ?? []) as Row[]).map(mapInventoryRow);
    const urls = await signedUrls(vehicles.map((vehicle) => vehicle.coverPhotoPath ?? ""));
    return vehicles.map((vehicle) => ({
      ...vehicle,
      coverPhotoUrl: vehicle.coverPhotoPath ? (urls.get(vehicle.coverPhotoPath) ?? null) : null,
    }));
  }

  async photos(_tenantSlug: string, assetId: string): Promise<VehiclePhoto[]> {
    const { data, error } = await supabase
      .from(VEHICLE_PHOTOS_VIEW)
      .select("id, object_path, file_name, caption, is_cover, sort_order")
      .eq("asset_id", assetId)
      .order("is_cover", { ascending: false })
      .order("sort_order", { ascending: true });
    if (error) throw new Error("Não foi possível carregar as fotos.");
    const rows = (data ?? []) as Row[];
    const urls = await signedUrls(rows.map((row) => text(row.object_path) ?? ""));
    return rows.map((row) => {
      const objectPath = text(row.object_path) ?? "";
      return {
        id: text(row.id) ?? objectPath,
        objectPath,
        fileName: text(row.file_name) ?? "foto",
        caption: text(row.caption),
        isCover: row.is_cover === true,
        url: urls.get(objectPath) ?? null,
      };
    });
  }

  async updatePrice(tenantSlug: string, assetId: string, draft: PriceDraft): Promise<void> {
    throwFirstError(validatePriceDraft(draft, todayInSaoPaulo()));
    await invokeInventory("update-price", tenantSlug, {
      assetId,
      listedPriceCents: optionalCents(draft.listedPriceCents),
      minimumPriceCents: optionalCents(draft.minimumPriceCents),
      purchasePriceCents: optionalCents(draft.purchasePriceCents),
      stockEntryDate: draft.stockEntryDate,
    });
  }

  async reserve(tenantSlug: string, assetId: string, input: ReserveInput): Promise<void> {
    await invokeInventory("reserve", tenantSlug, { assetId, ...input });
  }

  async release(tenantSlug: string, assetId: string, reason?: string): Promise<void> {
    await invokeInventory("release", tenantSlug, { assetId, reason: reason ?? "" });
  }

  async uploadPhoto(
    tenantSlug: string,
    assetId: string,
    file: File,
    options: { isCover: boolean },
  ): Promise<void> {
    const invalid = validatePhotoFile(file);
    if (invalid) throw new Error(invalid);
    const upload = await invokeInventory<{ objectPath: string; token: string }>(
      "create-photo-upload",
      tenantSlug,
      { assetId, fileName: file.name, mimeType: file.type, byteSize: file.size },
    );
    const { error } = await supabase.storage
      .from(VEHICLE_PHOTOS_BUCKET)
      .uploadToSignedUrl(upload.objectPath, upload.token, file, { contentType: file.type });
    if (error) throw new Error("Não foi possível enviar a foto.");
    await invokeInventory("register-photo", tenantSlug, {
      assetId,
      objectPath: upload.objectPath,
      fileName: file.name,
      mimeType: file.type,
      byteSize: file.size,
      isCover: options.isCover,
    });
  }
}

// ---------------------------------------------------------------------------
// Modo demonstração (dados fictícios em memória)
// ---------------------------------------------------------------------------

const mockCustomerNames: Record<string, string> = {
  "counterparty-1": "Carlos Almeida",
  "counterparty-2": "Mariana Costa",
  "counterparty-3": "Comercial Sul Ltda.",
  "counterparty-4": "João Ferreira",
};

/** Ilustração em SVG, sem arquivo externo, para as fotos de demonstração. */
export function mockPhotoDataUrl(color: string, label: string, variant = 0): string {
  const sky = ["#e8eef7", "#f4efe6", "#e9f3ee"][variant % 3] ?? "#e8eef7";
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 260"><rect width="400" height="260" fill="${sky}"/><rect y="190" width="400" height="70" fill="#cfd6df"/><path d="M70 170 Q90 120 150 112 L250 112 Q300 116 330 150 L345 170 Q350 190 330 192 L80 192 Q62 190 70 170Z" fill="${color}" stroke="#2b3440" stroke-width="3"/><path d="M150 120 L240 120 Q275 124 296 150 L132 150 Q138 126 150 120Z" fill="#b9d3ea" stroke="#2b3440" stroke-width="2"/><circle cx="125" cy="192" r="24" fill="#2b3440"/><circle cx="125" cy="192" r="10" fill="#9aa5b1"/><circle cx="290" cy="192" r="24" fill="#2b3440"/><circle cx="290" cy="192" r="10" fill="#9aa5b1"/><text x="200" y="40" font-family="sans-serif" font-size="20" text-anchor="middle" fill="#2b3440">${label}</text><text x="200" y="245" font-family="sans-serif" font-size="12" text-anchor="middle" fill="#55606c">Foto ilustrativa</text></svg>`;
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
}

interface MockVehicleSeed {
  id: string;
  code: string;
  make: string;
  model: string;
  trim: string;
  year: number;
  color: string;
  colorHex: string;
  plate: string;
  mileage: number;
  status: InventoryStatus;
  entryDaysAgo: number;
  purchase: bigint;
  listed: bigint;
  minimum: bigint | null;
  preparation: bigint;
  photos: number;
  reservedFor?: string;
  reservedDays?: number;
}

const mockSeeds: MockVehicleSeed[] = [
  {
    id: "demo-vehicle-01",
    code: "VEI-000201",
    make: "Chevrolet",
    model: "Onix",
    trim: "LT 1.0 Turbo",
    year: 2022,
    color: "Branco",
    colorHex: "#f5f5f5",
    plate: "***2C41",
    mileage: 38210,
    status: "DISPONIVEL",
    entryDaysAgo: 12,
    purchase: 6_150_000n,
    listed: 7_490_000n,
    minimum: 7_100_000n,
    preparation: 185_000n,
    photos: 3,
  },
  {
    id: "demo-vehicle-02",
    code: "VEI-000202",
    make: "Hyundai",
    model: "HB20",
    trim: "Comfort 1.0",
    year: 2021,
    color: "Prata",
    colorHex: "#c0c6cc",
    plate: "***7F09",
    mileage: 52300,
    status: "DISPONIVEL",
    entryDaysAgo: 47,
    purchase: 5_200_000n,
    listed: 6_290_000n,
    minimum: 5_990_000n,
    preparation: 240_000n,
    photos: 2,
  },
  {
    id: "demo-vehicle-03",
    code: "VEI-000203",
    make: "Fiat",
    model: "Argo",
    trim: "Drive 1.3",
    year: 2023,
    color: "Vermelho",
    colorHex: "#c0392b",
    plate: "***4A18",
    mileage: 19870,
    status: "RESERVADO",
    entryDaysAgo: 8,
    purchase: 6_400_000n,
    listed: 7_690_000n,
    minimum: 7_300_000n,
    preparation: 90_000n,
    photos: 2,
    reservedFor: "counterparty-1",
    reservedDays: 3,
  },
  {
    id: "demo-vehicle-04",
    code: "VEI-000204",
    make: "Renault",
    model: "Kwid",
    trim: "Zen 1.0",
    year: 2023,
    color: "Laranja",
    colorHex: "#e67e22",
    plate: "***8B71",
    mileage: 61200,
    status: "ALUGADO",
    entryDaysAgo: 140,
    purchase: 4_300_000n,
    listed: 5_290_000n,
    minimum: null,
    preparation: 310_000n,
    photos: 1,
  },
  {
    id: "demo-vehicle-05",
    code: "VEI-000205",
    make: "Toyota",
    model: "Corolla",
    trim: "XEi 2.0",
    year: 2020,
    color: "Preto",
    colorHex: "#2c2c2c",
    plate: "***1D23",
    mileage: 74500,
    status: "DISPONIVEL",
    entryDaysAgo: 96,
    purchase: 9_800_000n,
    listed: 11_290_000n,
    minimum: 10_700_000n,
    preparation: 420_000n,
    photos: 3,
  },
  {
    id: "demo-vehicle-06",
    code: "VEI-000206",
    make: "Fiat",
    model: "Strada",
    trim: "Freedom 1.3",
    year: 2022,
    color: "Cinza",
    colorHex: "#7f8c8d",
    plate: "***5E62",
    mileage: 45100,
    status: "MANUTENCAO",
    entryDaysAgo: 21,
    purchase: 8_100_000n,
    listed: 9_490_000n,
    minimum: 9_000_000n,
    preparation: 560_000n,
    photos: 0,
  },
  {
    id: "demo-vehicle-07",
    code: "VEI-000207",
    make: "Volkswagen",
    model: "Polo",
    trim: "Track 1.0",
    year: 2023,
    color: "Azul",
    colorHex: "#2e6fb7",
    plate: "***3G90",
    mileage: 15400,
    status: "DISPONIVEL",
    entryDaysAgo: 64,
    purchase: 7_000_000n,
    listed: 7_350_000n,
    minimum: 7_250_000n,
    preparation: 450_000n,
    photos: 1,
  },
  {
    id: "demo-vehicle-08",
    code: "VEI-000208",
    make: "Chevrolet",
    model: "Spin",
    trim: "LTZ 1.8",
    year: 2019,
    color: "Branco",
    colorHex: "#f0f0f0",
    plate: "***6H35",
    mileage: 98700,
    status: "VENDIDO",
    entryDaysAgo: 55,
    purchase: 5_600_000n,
    listed: 6_590_000n,
    minimum: 6_200_000n,
    preparation: 210_000n,
    photos: 2,
  },
];

interface MockState {
  vehicle: InventoryVehicle;
  photos: VehiclePhoto[];
}

function buildMockState(today: string): Map<string, MockState> {
  const map = new Map<string, MockState>();
  for (const seed of mockSeeds) {
    const entry = addDays(today, -seed.entryDaysAgo);
    const exit = seed.status === "VENDIDO" ? addDays(entry, Math.min(seed.entryDaysAgo, 30)) : null;
    const margin = estimateMargin({
      purchasePriceCents: seed.purchase,
      listedPriceCents: seed.listed,
      minimumPriceCents: seed.minimum,
      preparationCostCents: seed.preparation,
    });
    const label = `${seed.make} ${seed.model} ${seed.year}`;
    const photos: VehiclePhoto[] = Array.from({ length: seed.photos }, (_, index) => ({
      id: `${seed.id}-photo-${index + 1}`,
      objectPath: `demo/${seed.id}/foto-${index + 1}.svg`,
      fileName: `foto-${index + 1}.svg`,
      caption: index === 0 ? "Frente" : index === 1 ? "Lateral" : "Traseira",
      isCover: index === 0,
      url: mockPhotoDataUrl(seed.colorHex, label, index),
    }));
    const vehicle: InventoryVehicle = {
      id: seed.id,
      code: seed.code,
      name: `${seed.make} ${seed.model} ${seed.trim}`,
      assetStatus: assetStatusFromInventory(seed.status),
      inventoryStatus: seed.status,
      make: seed.make,
      model: seed.model,
      trim: seed.trim,
      manufactureYear: seed.year,
      modelYear: seed.year,
      color: seed.color,
      fuel: "Flex",
      mileage: seed.mileage,
      plateMasked: seed.plate,
      purchasePriceCents: seed.purchase,
      listedPriceCents: seed.listed,
      minimumPriceCents: seed.minimum,
      preparationCostCents: seed.preparation,
      ...margin,
      stockEntryDate: entry,
      stockExitDate: exit,
      daysInStock: daysInStock(entry, exit, today),
      reservationSource: seed.reservedFor ? "MANUAL" : null,
      reservedCounterpartyId: seed.reservedFor ?? null,
      reservedCustomer: seed.reservedFor ? (mockCustomerNames[seed.reservedFor] ?? null) : null,
      reservedUntil: seed.reservedFor ? addDays(today, seed.reservedDays ?? 3) : null,
      reservationExpired: false,
      reservationNotes: seed.reservedFor ? "Cliente volta com o sinal na sexta." : null,
      photoCount: photos.length,
      coverPhotoPath: photos[0]?.objectPath ?? null,
      coverPhotoUrl: photos[0]?.url ?? null,
    };
    map.set(seed.id, { vehicle, photos });
  }
  return map;
}

function mockDelay(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 150));
}

export class MockInventoryRepository implements InventoryRepository {
  private state: Map<string, MockState>;

  constructor(private readonly today: () => string = () => todayInSaoPaulo()) {
    this.state = buildMockState(this.today());
  }

  private get(assetId: string): MockState {
    const item = this.state.get(assetId);
    if (!item) throw new Error("Veículo não encontrado.");
    return item;
  }

  private refresh(item: MockState, patch: Partial<InventoryVehicle>): void {
    const next = { ...item.vehicle, ...patch };
    const margin = estimateMargin({
      purchasePriceCents: next.purchasePriceCents,
      listedPriceCents: next.listedPriceCents,
      minimumPriceCents: next.minimumPriceCents,
      preparationCostCents: next.preparationCostCents,
    });
    const cover = item.photos.find((photo) => photo.isCover) ?? item.photos[0];
    item.vehicle = {
      ...next,
      assetStatus: assetStatusFromInventory(next.inventoryStatus),
      ...margin,
      daysInStock: daysInStock(next.stockEntryDate, next.stockExitDate, this.today()),
      photoCount: item.photos.length,
      coverPhotoPath: cover?.objectPath ?? null,
      coverPhotoUrl: cover?.url ?? null,
    };
  }

  async list(): Promise<InventoryVehicle[]> {
    await mockDelay();
    return [...this.state.values()]
      .map((item) => item.vehicle)
      .sort((a, b) => parseIsoDate(a.stockEntryDate) - parseIsoDate(b.stockEntryDate));
  }

  async photos(_tenantSlug: string, assetId: string): Promise<VehiclePhoto[]> {
    await mockDelay();
    return [...this.get(assetId).photos];
  }

  async updatePrice(_tenantSlug: string, assetId: string, draft: PriceDraft): Promise<void> {
    await mockDelay();
    const item = this.get(assetId);
    if (item.vehicle.inventoryStatus === "VENDIDO") {
      throw new Error("Veículo vendido não aceita alteração de preço.");
    }
    throwFirstError(validatePriceDraft(draft, this.today()));
    this.refresh(item, {
      listedPriceCents: draft.listedPriceCents,
      minimumPriceCents: draft.minimumPriceCents,
      purchasePriceCents: draft.purchasePriceCents,
      stockEntryDate: draft.stockEntryDate,
    });
  }

  async reserve(_tenantSlug: string, assetId: string, input: ReserveInput): Promise<void> {
    await mockDelay();
    const item = this.get(assetId);
    throwFirstError(validateReservationDraft(input, item.vehicle.inventoryStatus, this.today()));
    this.refresh(item, {
      inventoryStatus: "RESERVADO",
      reservationSource: "MANUAL",
      reservedCounterpartyId: input.counterpartyId,
      reservedCustomer: mockCustomerNames[input.counterpartyId] ?? "Cliente",
      reservedUntil: input.reservedUntil,
      reservationExpired: false,
      reservationNotes: input.notes?.trim() || null,
    });
  }

  async release(_tenantSlug: string, assetId: string): Promise<void> {
    await mockDelay();
    const item = this.get(assetId);
    if (
      !canTransition(item.vehicle.inventoryStatus, "DISPONIVEL") ||
      item.vehicle.inventoryStatus !== "RESERVADO" ||
      item.vehicle.reservationSource !== "MANUAL"
    ) {
      throw new Error("Veículo não tem reserva manual para liberar.");
    }
    this.refresh(item, {
      inventoryStatus: "DISPONIVEL",
      reservationSource: null,
      reservedCounterpartyId: null,
      reservedCustomer: null,
      reservedUntil: null,
      reservationExpired: false,
      reservationNotes: null,
    });
  }

  async uploadPhoto(
    _tenantSlug: string,
    assetId: string,
    file: File,
    options: { isCover: boolean },
  ): Promise<void> {
    await mockDelay();
    const invalid = validatePhotoFile(file);
    if (invalid) throw new Error(invalid);
    const item = this.get(assetId);
    const isCover = options.isCover || item.photos.length === 0;
    if (isCover) item.photos = item.photos.map((photo) => ({ ...photo, isCover: false }));
    const url =
      typeof URL.createObjectURL === "function"
        ? URL.createObjectURL(file)
        : mockPhotoDataUrl("#95a5a6", item.vehicle.name);
    const photo: VehiclePhoto = {
      id: `${assetId}-photo-${item.photos.length + 1}-${Date.now()}`,
      objectPath: `demo/${assetId}/${file.name}`,
      fileName: file.name,
      caption: null,
      isCover,
      url,
    };
    item.photos = isCover ? [photo, ...item.photos] : [...item.photos, photo];
    this.refresh(item, {});
  }
}

export const inventoryRepository: InventoryRepository = env.useMocks
  ? new MockInventoryRepository()
  : new SupabaseInventoryRepository();

// ---------------------------------------------------------------------------
// Hooks
// ---------------------------------------------------------------------------

export function inventoryQueryKey(tenantSlug: string) {
  return ["vehicle-inventory", tenantSlug] as const;
}

export function useVehicleInventory(repository: InventoryRepository = inventoryRepository) {
  const { tenant } = useTenantRuntime();
  return useQuery({
    queryKey: inventoryQueryKey(tenant.slug),
    queryFn: () => repository.list(tenant.slug),
  });
}

export function useVehiclePhotos(
  assetId: string | null,
  repository: InventoryRepository = inventoryRepository,
) {
  const { tenant } = useTenantRuntime();
  return useQuery({
    queryKey: ["vehicle-photos", tenant.slug, assetId],
    queryFn: () => repository.photos(tenant.slug, assetId ?? ""),
    enabled: Boolean(assetId),
  });
}

export function useInventoryMutations(repository: InventoryRepository = inventoryRepository) {
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();
  const invalidate = async (assetId?: string) => {
    await queryClient.invalidateQueries({ queryKey: inventoryQueryKey(tenant.slug) });
    if (assetId) {
      await queryClient.invalidateQueries({ queryKey: ["vehicle-photos", tenant.slug, assetId] });
    }
  };

  const updatePrice = useMutation({
    mutationFn: ({ assetId, draft }: { assetId: string; draft: PriceDraft }) =>
      repository.updatePrice(tenant.slug, assetId, draft),
    onSuccess: (_data, variables) => invalidate(variables.assetId),
  });
  const reserve = useMutation({
    mutationFn: ({ assetId, input }: { assetId: string; input: ReserveInput }) =>
      repository.reserve(tenant.slug, assetId, input),
    onSuccess: (_data, variables) => invalidate(variables.assetId),
  });
  const release = useMutation({
    mutationFn: ({ assetId, reason }: { assetId: string; reason?: string }) =>
      repository.release(tenant.slug, assetId, reason),
    onSuccess: (_data, variables) => invalidate(variables.assetId),
  });
  const uploadPhotos = useMutation({
    mutationFn: async ({
      assetId,
      files,
      firstAsCover,
    }: {
      assetId: string;
      files: readonly File[];
      firstAsCover: boolean;
    }) => {
      for (const [index, file] of files.entries()) {
        await repository.uploadPhoto(tenant.slug, assetId, file, {
          isCover: firstAsCover && index === 0,
        });
      }
    },
    onSuccess: (_data, variables) => invalidate(variables.assetId),
  });

  return { updatePrice, reserve, release, uploadPhotos };
}

export const reservationLimitDays = MAX_RESERVATION_DAYS;
