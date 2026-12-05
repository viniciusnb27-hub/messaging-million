#!/usr/bin/env node
// Seed de dados FICTÍCIOS do Celomar num projeto Supabase de testes.
//
// Normalmente chamado por scripts/supabase-seed-celomar.sh. Usa os CSVs de
// scripts/generate-celomar-demo.mjs e grava tudo pela Edge Function
// gestor-asset-operations (mesmo caminho da tela), para que hashes, cifragem,
// permissões e snapshot dos termos de cobrança sejam os de produção.
//
// Variáveis de ambiente:
//   SUPABASE_URL                 obrigatório
//   SUPABASE_ANON_KEY            obrigatório (chave pública)
//   SUPABASE_SERVICE_ROLE_KEY    obrigatório para criar o operador de testes e
//                                gravar o gateway ASAAS/SANDBOX do tenant
//   SEED_DATA_DIR                pasta com os CSVs (padrão .generated/celomar-seed)
//   SEED_TENANT_SLUG             padrão celomar-patrimonio
//   SEED_OPERATOR_EMAIL          padrão operador.teste@celomar.example.test
//   SEED_OPERATOR_PASSWORD       opcional; sem ele, uma senha aleatória é usada
//                                só nesta execução e nunca é impressa
//   SEED_ACCESS_TOKEN            opcional; JWT de um usuário já existente
//   SEED_VEHICLE_SALES           padrão 6 (vendas parceladas com juros)
//   SEED_CASH_SALES              padrão 1
//   SEED_VEHICLE_RENTALS         padrão 4 (locações semanais)
//   SEED_ACTIVATE                padrão true (ativa os contratos criados)
//
// Nenhum segredo é impresso. Os dados são sintéticos (CPFs gerados, e-mails
// em example.test) e as chaves de idempotência são fixas, então rodar de novo
// não duplica registros.
import { readFile } from "node:fs/promises";
import { randomBytes } from "node:crypto";
import path from "node:path";

const env = process.env;
const supabaseUrl = (env.SUPABASE_URL ?? "").replace(/\/+$/, "");
const anonKey = env.SUPABASE_ANON_KEY ?? "";
const serviceRoleKey = env.SUPABASE_SERVICE_ROLE_KEY ?? "";
const dataDir = path.resolve(env.SEED_DATA_DIR ?? ".generated/celomar-seed");
const tenantSlug = env.SEED_TENANT_SLUG ?? "celomar-patrimonio";
const operatorEmail = env.SEED_OPERATOR_EMAIL ?? "operador.teste@celomar.example.test";
const counts = {
  installmentSales: intEnv("SEED_VEHICLE_SALES", 6, 0, 150),
  cashSales: intEnv("SEED_CASH_SALES", 1, 0, 20),
  rentals: intEnv("SEED_VEHICLE_RENTALS", 4, 0, 30),
};
const activate = (env.SEED_ACTIVATE ?? "true") !== "false";

function intEnv(name, fallback, min, max) {
  const raw = env[name];
  if (raw === undefined || raw === "") return fallback;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new Error(`${name} deve ser inteiro entre ${min} e ${max}.`);
  }
  return value;
}

function fail(message) {
  console.error(`Erro: ${message}`);
  process.exit(1);
}

if (!supabaseUrl) fail("defina SUPABASE_URL.");
if (!anonKey) fail("defina SUPABASE_ANON_KEY.");

// ---------------------------------------------------------------- CSV ----
function parseCsv(text) {
  const rows = [];
  let field = "";
  let row = [];
  let quoted = false;
  for (let index = 0; index < text.length; index += 1) {
    const char = text[index];
    if (quoted) {
      if (char === '"' && text[index + 1] === '"') {
        field += '"';
        index += 1;
      } else if (char === '"') quoted = false;
      else field += char;
    } else if (char === '"') quoted = true;
    else if (char === ",") {
      row.push(field);
      field = "";
    } else if (char === "\n") {
      row.push(field);
      rows.push(row);
      row = [];
      field = "";
    } else if (char !== "\r") field += char;
  }
  if (field || row.length) {
    row.push(field);
    rows.push(row);
  }
  const [header, ...body] = rows;
  return body.map((values) => Object.fromEntries(header.map((key, i) => [key, values[i] ?? ""])));
}

async function loadCsv(name) {
  try {
    return parseCsv(await readFile(path.join(dataDir, name), "utf8"));
  } catch {
    fail(`não encontrei ${name} em ${dataDir}. Rode scripts/generate-celomar-demo.mjs antes.`);
  }
}

// ------------------------------------------------------------ helpers ----
/** CPF válido e determinístico a partir do índice (os do CSV demo não têm DV). */
function syntheticCpf(index) {
  const base = String(100000000 + index * 7919).slice(-9);
  const digits = base.split("").map(Number);
  for (const length of [9, 10]) {
    let sum = 0;
    for (let i = 0; i < length; i += 1) sum += digits[i] * (length + 1 - i);
    const rest = (sum * 10) % 11;
    digits.push(rest === 10 ? 0 : rest);
  }
  return digits.join("");
}

function isoDate(date) {
  return date.toISOString().slice(0, 10);
}

function addDays(date, days) {
  const copy = new Date(date);
  copy.setUTCDate(copy.getUTCDate() + days);
  return copy;
}

function nextMonthDay(day) {
  const now = new Date();
  return isoDate(new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() + 1, day)));
}

async function http(method, url, { headers = {}, body } = {}) {
  // No banco da EVA as tabelas e os comandos do GestorFlow ficam no schema gestor.
  const profile = url.includes("/rest/v1/")
    ? { "accept-profile": "gestor", "content-profile": "gestor" }
    : {};
  const response = await fetch(url, {
    method,
    headers: { "content-type": "application/json", apikey: anonKey, ...profile, ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  let json;
  try {
    json = text ? JSON.parse(text) : {};
  } catch {
    json = { raw: text.slice(0, 200) };
  }
  return { status: response.status, ok: response.ok, json };
}

// --------------------------------------------------------------- auth ----
async function ensureOperatorToken() {
  if (env.SEED_ACCESS_TOKEN) return env.SEED_ACCESS_TOKEN;
  const password = env.SEED_OPERATOR_PASSWORD || randomBytes(24).toString("base64url");

  if (serviceRoleKey) {
    const admin = { apikey: serviceRoleKey, authorization: `Bearer ${serviceRoleKey}` };
    const created = await http("POST", `${supabaseUrl}/auth/v1/admin/users`, {
      headers: admin,
      body: {
        email: operatorEmail,
        password,
        email_confirm: true,
        // Só o nome no user_metadata (editável pelo usuário). Vínculo e papel
        // vão no app_metadata, que só o service_role escreve (202610170023);
        // no banco da EVA as chaves do GestorFlow têm o prefixo gestor_.
        user_metadata: { full_name: "Operador de Testes Celomar" },
        app_metadata: { gestor_tenant_slug: tenantSlug, gestor_tenant_role: "OWNER" },
      },
    });
    if (created.ok) {
      console.log(`Operador de testes criado: ${operatorEmail}`);
    } else if (created.status === 422 || /already/i.test(JSON.stringify(created.json))) {
      if (!env.SEED_OPERATOR_PASSWORD) {
        fail(
          `o operador ${operatorEmail} já existe. Defina SEED_OPERATOR_PASSWORD ` +
            "com a senha dele ou SEED_ACCESS_TOKEN.",
        );
      }
      // Operador já existente: garante o vínculo por convite do backend, que é
      // consumido na hora quando o e-mail já está confirmado.
      const invitation = await http(
        "POST",
        `${supabaseUrl}/rest/v1/rpc/command_create_organization_invitation`,
        {
          headers: admin,
          body: {
            input: { tenantSlug, email: operatorEmail, roleCode: "OWNER", expiresInDays: 1 },
          },
        },
      );
      if (!invitation.ok) {
        fail(`não consegui garantir o acesso do operador de testes (HTTP ${invitation.status}).`);
      }
    } else {
      fail(`não consegui criar o operador de testes (HTTP ${created.status}).`);
    }
  } else if (!env.SEED_OPERATOR_PASSWORD) {
    fail("defina SUPABASE_SERVICE_ROLE_KEY (para criar o operador) ou SEED_OPERATOR_PASSWORD.");
  }

  const session = await http("POST", `${supabaseUrl}/auth/v1/token?grant_type=password`, {
    body: { email: operatorEmail, password },
  });
  if (!session.ok || !session.json.access_token) {
    fail(`login do operador falhou (HTTP ${session.status}).`);
  }
  return session.json.access_token;
}

// ------------------------------------------------------------ gateway ----
/**
 * Grava o gateway do Celomar (Asaas em SANDBOX) em
 * gestor.organization_payment_settings. Organização sem linha nessa tabela é
 * tratada como MANUAL (sem gateway externo), então o seed precisa gravá-la. Roda
 * com service_role, depois do provisionamento do tenant. A chave Asaas sandbox do
 * Celomar é cadastrada depois, na tela de Integrações (fica só no Vault).
 */
async function configurePaymentGateway() {
  if (!serviceRoleKey) {
    console.warn(
      "Sem SUPABASE_SERVICE_ROLE_KEY: gateway ASAAS/SANDBOX não gravado " +
        "(o tenant seguirá como MANUAL até ser configurado na tela de Integrações).",
    );
    return;
  }
  const admin = { apikey: serviceRoleKey, authorization: `Bearer ${serviceRoleKey}` };
  const organizations = await http(
    "GET",
    `${supabaseUrl}/rest/v1/organizations?select=id&slug=eq.${encodeURIComponent(tenantSlug)}`,
    { headers: admin },
  );
  const organizationId = Array.isArray(organizations.json) ? organizations.json[0]?.id : undefined;
  if (!organizations.ok || !organizationId) {
    fail(
      `organização ${tenantSlug} não encontrada (HTTP ${organizations.status}). Provisione o tenant antes.`,
    );
  }
  const result = await http("POST", `${supabaseUrl}/rest/v1/rpc/command_set_payment_gateway`, {
    headers: admin,
    body: { input: { organizationId, gateway: "ASAAS", asaasEnvironment: "SANDBOX" } },
  });
  if (!result.ok) {
    const message = result.json?.message ?? JSON.stringify(result.json);
    fail(
      `não consegui gravar o gateway ASAAS/SANDBOX (HTTP ${result.status}): ${String(message).slice(0, 200)}`,
    );
  }
  console.log("Gateway de pagamento do tenant: ASAAS (SANDBOX).");
}

// ---------------------------------------------------------- operações ----
let accessToken = "";
const summary = { counterparties: 0, vehicles: 0, sales: 0, rentals: 0, activated: 0, errors: 0 };

async function operation(action, payload, label) {
  const result = await http("POST", `${supabaseUrl}/functions/v1/gestor-asset-operations`, {
    headers: { authorization: `Bearer ${accessToken}` },
    body: { action, tenantSlug, ...payload },
  });
  if (!result.ok || result.json.ok !== true) {
    summary.errors += 1;
    const message = result.json.error ?? result.json.message ?? JSON.stringify(result.json);
    console.warn(
      `  falhou ${action} ${label}: HTTP ${result.status} ${String(message).slice(0, 200)}`,
    );
    return undefined;
  }
  return result.json.result ?? {};
}

async function upsertCustomer(row, index) {
  const result = await operation(
    "upsert-counterparty",
    {
      idempotencyKey: `seed-celomar:counterparty:${row.external_id}`,
      externalReference: row.external_id,
      identifier: syntheticCpf(index),
      displayName: row.display_name,
      billingPhone: row.billing_phone,
      billingEmail: row.billing_email,
      metadata: { synthetic: true, seed: "celomar" },
    },
    row.external_id,
  );
  if (result?.counterpartyId) summary.counterparties += 1;
  return result?.counterpartyId;
}

async function createVehicle(row, usageType) {
  const result = await operation(
    "create-vehicle",
    {
      idempotencyKey: `seed-celomar:vehicle:${row.asset_code}`,
      code: row.asset_code,
      name: row.name,
      status: "AVAILABLE",
      plate: row.plate,
      renavam: row.renavam,
      chassis: row.chassis,
      make: row.make,
      model: row.model,
      trim: row.trim,
      manufactureYear: Number(row.manufacture_year),
      modelYear: Number(row.model_year),
      color: row.color,
      fuel: row.fuel,
      usageType,
      mileage: Number(row.mileage),
      acquisitionDate: row.acquisition_date,
      acquisitionCostCents: row.acquisition_cost_cents,
      currentValueCents: row.current_value_cents,
      metadata: { synthetic: true, seed: "celomar" },
    },
    row.asset_code,
  );
  if (result?.assetId) summary.vehicles += 1;
  return result?.assetId;
}

async function maybeActivate(agreementId, label) {
  if (!activate || !agreementId) return;
  const result = await operation(
    "activate-agreement",
    { idempotencyKey: `seed-celomar:activate:${label}`, agreementId },
    label,
  );
  if (result) summary.activated += 1;
}

// Termos de cobrança variados para exercitar o cadastro por cobrança (docs/28 §2).
const saleTermsCycle = [
  { financingMonthlyRateBasisPoints: 199, installmentCount: 24, graceDays: 0 },
  { financingMonthlyRateBasisPoints: 149, installmentCount: 36, graceDays: 3 },
  { financingMonthlyRateBasisPoints: 249, installmentCount: 12, graceDays: 0 },
  { financingMonthlyRateBasisPoints: 0, installmentCount: 10, graceDays: 5 },
];

async function main() {
  const customers = await loadCsv("counterparties.csv");
  const vehicles = await loadCsv("vehicles.csv");
  const sales = await loadCsv("vehicle-sales.csv");
  const rentals = await loadCsv("vehicle-rentals.csv");

  const target = new URL(supabaseUrl).host;
  console.log(`Seed Celomar (dados fictícios) em ${target}, tenant ${tenantSlug}.`);
  console.log(
    `Vendas parceladas: ${counts.installmentSales}, à vista: ${counts.cashSales}, ` +
      `locações semanais: ${counts.rentals}.`,
  );

  await configurePaymentGateway();
  accessToken = await ensureOperatorToken();
  const customerById = new Map(customers.map((row, i) => [row.external_id, { row, index: i + 1 }]));
  const vehicleByCode = new Map(vehicles.map((row) => [row.asset_code, row]));

  // Vendas parceladas com juros + vendas à vista.
  const totalSales = counts.installmentSales + counts.cashSales;
  for (let i = 0; i < totalSales; i += 1) {
    const sale = sales[i];
    const installment = i < counts.installmentSales;
    const customer = customerById.get(sale.counterparty_external_id);
    const vehicle = vehicleByCode.get(sale.asset_code);
    if (!customer || !vehicle) continue;

    const counterpartyId = await upsertCustomer(customer.row, customer.index);
    const assetId = await createVehicle(vehicle, "STOCK");
    if (!counterpartyId || !assetId) continue;

    const terms = saleTermsCycle[i % saleTermsCycle.length];
    const price = Number(sale.sale_price_cents);
    const downPayment = installment ? Number(sale.down_payment_cents) : 0;
    const financed = terms.financingMonthlyRateBasisPoints > 0;
    const result = await operation(
      "create-vehicle-sale",
      {
        idempotencyKey: `seed-celomar:sale:${sale.agreement_number}`,
        agreementNumber: `SEED-${sale.agreement_number}`,
        assetId,
        counterpartyId,
        saleMode: installment ? "INSTALLMENT" : "CASH",
        salePriceCents: String(price),
        downPaymentCents: String(downPayment),
        receivablePrincipalCents: String(price - downPayment),
        installmentCount: installment ? terms.installmentCount : 1,
        frequency: installment ? "MONTHLY" : "ONCE",
        startsAt: isoDate(new Date()),
        firstDueDate: nextMonthDay(10),
        // Termos definidos no cadastro da cobrança (contrato docs/28 §2).
        financingMonthlyRateBasisPoints: installment ? terms.financingMonthlyRateBasisPoints : 0,
        amortizationMethod: installment && financed ? "PRICE" : "LINEAR",
        lateFeeBasisPoints: 200,
        lateInterestMonthlyBasisPoints: 100,
        graceDays: terms.graceDays,
        earlyPaymentDiscountBasisPoints: 0,
        metadata: { synthetic: true, seed: "celomar" },
      },
      sale.agreement_number,
    );
    if (result?.agreementId) {
      summary.sales += 1;
      await maybeActivate(result.agreementId, sale.agreement_number);
    }
  }

  // Locações semanais para motoristas de aplicativo.
  for (let i = 0; i < counts.rentals; i += 1) {
    const rental = rentals[i];
    const customer = customerById.get(rental.counterparty_external_id);
    const vehicle = vehicleByCode.get(rental.asset_code);
    if (!customer || !vehicle) continue;

    const counterpartyId = await upsertCustomer(customer.row, customer.index);
    const assetId = await createVehicle(vehicle, "RIDE_HAILING");
    if (!counterpartyId || !assetId) continue;

    const startsAt = new Date();
    const result = await operation(
      "create-vehicle-rental",
      {
        idempotencyKey: `seed-celomar:rental:${rental.agreement_number}`,
        agreementNumber: `SEED-${rental.agreement_number}`,
        assetId,
        counterpartyId,
        driverCounterpartyId: counterpartyId,
        frequency: "WEEKLY",
        rentalAmountCents: rental.rental_amount_cents,
        securityDepositCents: rental.security_deposit_cents,
        startsAt: isoDate(startsAt),
        firstDueDate: isoDate(addDays(startsAt, 7)),
        startMileage: rental.start_mileage,
        maintenanceResponsibility: rental.maintenance_responsibility,
        insuranceResponsibility: rental.insurance_responsibility,
        trafficFineResponsibility: rental.traffic_fine_responsibility,
        rideHailingPlatform: i % 2 ? "99" : "UBER",
        // Locação: juros de parcelamento 0; multa, mora e carência valem.
        financingMonthlyRateBasisPoints: 0,
        amortizationMethod: "LINEAR",
        lateFeeBasisPoints: 200,
        lateInterestMonthlyBasisPoints: 100,
        graceDays: 1,
        earlyPaymentDiscountBasisPoints: 0,
        metadata: { synthetic: true, seed: "celomar" },
      },
      rental.agreement_number,
    );
    if (result?.agreementId) {
      summary.rentals += 1;
      await maybeActivate(result.agreementId, rental.agreement_number);
    }
  }

  console.log(JSON.stringify({ ok: summary.errors === 0, synthetic: true, ...summary }, null, 2));
  if (summary.errors > 0) process.exit(1);
}

await main();
