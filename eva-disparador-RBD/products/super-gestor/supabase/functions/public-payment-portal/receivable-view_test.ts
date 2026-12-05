import { decryptJson, encryptJson } from "../_shared/crypto.ts";
import {
  maskedPlatesByAsset,
  maskVehiclePlate,
  PUBLIC_RECEIVABLE_COLUMNS,
  publicReceivable,
  vehicleAssetIds,
} from "./receivable-view.ts";

// Chave fictícia só para os testes.
const KEY = "chave-de-teste-nao-real";
const ASSET = "00000000-0000-4000-8000-0000000000a1";

function assertEquals(actual: unknown, expected: unknown, label = "value") {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${label}: expected ${e}, received ${a}.`);
}

const baseRow = {
  receivable_source: "LEGACY_ASSET",
  receivable_id: "00000000-0000-4000-8000-0000000000f1",
  agreement_number: "VEN-0001",
  agreement_type: "VEHICLE_SALE",
  asset_name: "Chevrolet Onix LT 2023",
  sequence: 3,
  due_date: "2026-11-10",
  original_amount_cents: 150000,
  paid_amount_cents: 0,
  status: "OPEN",
  days_late: 0,
  days_until_due: 24,
  discount_cents: 0,
  late_fee_cents: 0,
  interest_cents: 0,
  correction_cents: 0,
  updated_amount_cents: 150000,
};

Deno.test("plate is masked with three letters and the last two characters", () => {
  assertEquals(maskVehiclePlate("RTA4F21"), "RTA-**21");
  assertEquals(maskVehiclePlate("abc-1234"), "ABC-**34");
  assertEquals(maskVehiclePlate("XYZ"), undefined);
  assertEquals(maskVehiclePlate(null), undefined);
});

Deno.test("vehicle receivable carries model, masked plate and installment count", async () => {
  const vehicles = [
    {
      asset_id: ASSET,
      encrypted_vehicle_data: await encryptJson(
        { plate: "RTA4F21", renavam: "12345678901", chassis: "9BWZZZ377VT004251" },
        KEY,
      ),
    },
  ];
  const plates = await maskedPlatesByAsset(vehicles, (ciphertext) => decryptJson(ciphertext, KEY));
  const row = {
    ...baseRow,
    vehicle_asset_id: ASSET,
    vehicle_model: "Chevrolet Onix LT",
    installment_count: 24,
  };
  assertEquals(vehicleAssetIds([row, row, baseRow]), [ASSET]);
  const item = publicReceivable(row, plates);
  assertEquals(item.vehicleModel, "Chevrolet Onix LT");
  assertEquals(item.vehiclePlate, "RTA-**21");
  assertEquals(item.installmentCount, 24);
  const serialized = JSON.stringify(item);
  for (const forbidden of ["RTA4F21", "12345678901", "9BWZZZ", ASSET, "vehicle_asset_id"]) {
    if (serialized.includes(forbidden)) throw new Error(`response leaks ${forbidden}`);
  }
});

Deno.test("receivable without vehicle data keeps the previous shape", () => {
  const item = publicReceivable(
    { ...baseRow, agreement_type: "FUNERAL_PLAN", installment_count: null },
    new Map(),
  );
  assertEquals(Object.keys(item).includes("vehicleModel"), false);
  assertEquals(Object.keys(item).includes("vehiclePlate"), false);
  assertEquals(Object.keys(item).includes("installmentCount"), false);
  assertEquals(item.originalAmountCents, "150000");
  assertEquals(item.sequence, 3);
});

Deno.test("undecryptable vehicle data only omits the plate", async () => {
  const plates = await maskedPlatesByAsset(
    [
      { asset_id: ASSET, encrypted_vehicle_data: "v1.invalido.x" },
      { asset_id: "outro", encrypted_vehicle_data: null },
    ],
    (ciphertext) => decryptJson(ciphertext, KEY),
  );
  assertEquals(plates.size, 0);
});

Deno.test("portal reads the vehicle columns of the directory", () => {
  for (const column of ["vehicle_asset_id", "vehicle_model", "installment_count"]) {
    if (!PUBLIC_RECEIVABLE_COLUMNS.split(",").includes(column)) {
      throw new Error(`missing column ${column}`);
    }
  }
});
