import { mkdir, writeFile } from "node:fs/promises";
import path from "node:path";

const output = path.resolve(process.argv[2] ?? ".generated/celomar-demo");
await mkdir(output, { recursive: true });

function csv(rows) {
  if (!rows.length) return "";
  const headers = Object.keys(rows[0]);
  const escape = (value) => {
    const text = String(value ?? "");
    return /[",\n]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
  };
  return (
    [
      headers.join(","),
      ...rows.map((row) => headers.map((header) => escape(row[header])).join(",")),
    ].join("\n") + "\n"
  );
}

function digits(value, length) {
  return String(value).padStart(length, "0").slice(-length);
}

const counterparties = [];
const vehicles = [];
const properties = [];
const vehicleSales = [];
const propertyLeases = [];
const vehicleRentals = [];
const receivables = [];

for (let index = 1; index <= 220; index += 1) {
  counterparties.push({
    external_id: `CLI-${digits(index, 4)}`,
    party_type: "PERSON",
    display_name: `Cliente Sintético ${digits(index, 4)}`,
    legal_name: "",
    trade_name: "",
    identifier_type: "CPF",
    identifier: digits(10000000000 + index, 11),
    billing_phone: `4199${digits(1000000 + index, 7)}`,
    billing_email: `cliente${index}@example.test`,
    status: "ACTIVE",
  });
}

for (let index = 1; index <= 180; index += 1) {
  const rented = index > 150;
  vehicles.push({
    asset_code: `VEI-${digits(index, 4)}`,
    name: `Veículo Sintético ${digits(index, 4)}`,
    status: rented ? "RENTED" : "SOLD",
    plate: `TST${index % 10}A${digits(index, 2)}`.slice(0, 7),
    renavam: digits(90000000000 + index, 11),
    chassis: `SINTETICO${digits(index, 8)}`,
    make: index % 2 ? "Marca Alfa" : "Marca Beta",
    model: `Modelo ${index % 12}`,
    trim: "Demo",
    manufacture_year: 2022 + (index % 4),
    model_year: 2022 + (index % 4),
    color: index % 2 ? "Branco" : "Prata",
    fuel: "FLEX",
    usage_type: rented ? "RIDE_HAILING" : "STOCK",
    mileage: 10000 + index * 137,
    acquisition_date: "2026-01-10",
    acquisition_cost_cents: String(4000000 + index * 500),
    current_value_cents: String(5000000 + index * 700),
  });
}

for (let index = 1; index <= 40; index += 1) {
  properties.push({
    asset_code: `IMO-${digits(index, 4)}`,
    name: `Imóvel Sintético ${digits(index, 4)}`,
    status: "LEASED",
    property_type: index % 3 === 0 ? "COMMERCIAL" : "APARTMENT",
    street: `Rua de Teste ${index}`,
    number: String(100 + index),
    complement: index % 2 ? "Apto 10" : "",
    neighborhood: "Bairro Demonstração",
    city: "Curitiba",
    state: "PR",
    postal_code: digits(80000000 + index, 8),
    registry: `MAT-DEMO-${digits(index, 6)}`,
    area_square_meters: String(45 + index),
    bedrooms: index % 3 === 0 ? "0" : "2",
    bathrooms: "1",
    parking_spaces: "1",
    furnished: "false",
    acquisition_date: "2025-05-01",
    acquisition_cost_cents: String(20000000 + index * 100000),
    current_value_cents: String(26000000 + index * 120000),
  });
}

for (let index = 1; index <= 150; index += 1) {
  const agreement = `VDA-${digits(index, 4)}`;
  const financed = 4800000 + index * 1000;
  vehicleSales.push({
    agreement_number: agreement,
    asset_code: `VEI-${digits(index, 4)}`,
    counterparty_external_id: `CLI-${digits(index, 4)}`,
    seller_external_id: "",
    sale_mode: "INSTALLMENT",
    sale_price_cents: String(financed + 1000000),
    down_payment_cents: "1000000",
    financed_principal_cents: String(financed),
    installment_count: "24",
    first_due_date: "2026-10-10",
    frequency: "MONTHLY",
    late_fee_basis_points: "200",
    daily_interest_basis_points: "33",
    grace_days: "0",
    status: "ACTIVE",
  });
  for (let sequence = 1; sequence <= 3; sequence += 1) {
    receivables.push({
      agreement_number: agreement,
      sequence: String(sequence),
      due_date: `2026-${digits(9 + sequence, 2)}-10`,
      original_amount_cents: String(Math.floor(financed / 24)),
      paid_amount_cents: sequence === 1 ? String(Math.floor(financed / 24)) : "0",
      correction_cents: "0",
      status: sequence === 1 ? "PAID" : "OPEN",
      source_invoice_number: "",
    });
  }
}

for (let index = 1; index <= 40; index += 1) {
  propertyLeases.push({
    agreement_number: `LOC-I-${digits(index, 4)}`,
    asset_code: `IMO-${digits(index, 4)}`,
    counterparty_external_id: `CLI-${digits(150 + index, 4)}`,
    monthly_rent_cents: String(150000 + index * 2500),
    security_deposit_cents: String(150000 + index * 2500),
    guarantee_type: "DEPOSIT",
    starts_at: "2026-10-01",
    ends_at: "2027-09-30",
    due_day: "10",
    adjustment_mode: "INDEX",
    adjustment_reference: "IPCA",
    late_fee_basis_points: "200",
    daily_interest_basis_points: "33",
    status: "ACTIVE",
  });
}

for (let index = 1; index <= 30; index += 1) {
  vehicleRentals.push({
    agreement_number: `LOC-V-${digits(index, 4)}`,
    asset_code: `VEI-${digits(150 + index, 4)}`,
    counterparty_external_id: `CLI-${digits(190 + index, 4)}`,
    driver_external_id: `CLI-${digits(190 + index, 4)}`,
    rental_frequency: "WEEKLY",
    rental_amount_cents: String(60000 + index * 1000),
    security_deposit_cents: "130000",
    starts_at: "2026-10-01",
    ends_at: "",
    due_day: "5",
    start_mileage: String(20000 + index * 300),
    mileage_limit_per_period: "",
    excess_mileage_amount_cents: "",
    maintenance_responsibility: "OWNER",
    insurance_responsibility: "OWNER",
    traffic_fine_responsibility: "DRIVER",
    ride_hailing_platform: "UBER",
    status: "ACTIVE",
  });
}

const files = {
  "counterparties.csv": counterparties,
  "vehicles.csv": vehicles,
  "properties.csv": properties,
  "vehicle-sales.csv": vehicleSales,
  "property-leases.csv": propertyLeases,
  "vehicle-rentals.csv": vehicleRentals,
  "asset-open-receivables.csv": receivables,
};

for (const [name, rows] of Object.entries(files)) {
  await writeFile(path.join(output, name), csv(rows));
}

const manifest = {
  synthetic: true,
  generatedAt: new Date().toISOString(),
  counts: Object.fromEntries(Object.entries(files).map(([name, rows]) => [name, rows.length])),
  warning: "Dados inteiramente sintéticos. Não usar como cadastro real.",
};
await writeFile(path.join(output, "manifest.json"), JSON.stringify(manifest, null, 2) + "\n");
console.log(JSON.stringify({ output, ...manifest }, null, 2));
