#!/usr/bin/env node
// Seed de dados FICTÍCIOS da Luto Cruzeiro do Sul (Cruzeiro Life) num projeto
// Supabase de testes.
//
// Normalmente chamado por scripts/supabase-seed-luto.sh, depois da provisão
// do tenant (tenants/luto-cruzeiro.test.json). Grava:
//   * 3 vendedores, pelo comando command_create_seller (mesmo caminho da tela
//     de vendedores);
//   * 6 famílias com titular e dependentes, com os mesmos campos que
//     create_manual_customer_family grava (CPF só como hash + 4 últimos
//     dígitos, família, membros, endereço, conta do cliente e vendedor dono);
//   * 4 vendas dos planos do catálogo provisionado (FUNERAL_ONLY,
//     TELEMEDICINE_ONLY e COMBO), com a mesma lógica da Edge Function
//     plan-sale: o catálogo é lido com as mesmas consultas, o preço sai de
//     supabase/functions/plan-sale/sale.ts (motor de packages/domain) e o
//     pedido é criado por command_create_order (pedido, contratos,
//     assinaturas, beneficiários e carência).
//
// Não cria usuário no Auth e não envia convite: tudo roda com o service_role.
// As vendas ficam sem usuário vendedor logado (actorProfileId vazio), como uma
// venda registrada pelo servidor.
//
// Variáveis de ambiente:
//   SUPABASE_URL                 obrigatório
//   SUPABASE_SERVICE_ROLE_KEY    obrigatório (só no seu terminal, nunca em arquivo)
//   SEED_TENANT_SLUG             padrão luto-cruzeiro
//   SEED_SALES                   padrão true (false = só vendedores e famílias)
//
// Idempotente: os ids das famílias saem de um hash fixo (empresa + chave do
// seed) e são gravados com "ignore duplicates"; vendedores são procurados pelo
// código de indicação antes de criar; a venda usa chave de idempotência fixa
// e é pulada se a família já tem pedido. Rodar de novo não duplica nada.
// Dados sintéticos: nomes com "Teste", CPFs gerados (válidos só no dígito
// verificador), endereço fictício. Nenhum segredo é impresso.
import { createHash } from "node:crypto";
import { spawnSync } from "node:child_process";
import { pathToFileURL } from "node:url";

export const SEED_TAG = "luto";
const metadata = { synthetic: true, seed: SEED_TAG };

// ---------------------------------------------------------------- dados ----
export const SEED_SELLERS = [
  { key: "vendedor-1", fullName: "Paula Teste Vendas", referralCode: "TESTE01" },
  { key: "vendedor-2", fullName: "Rafael Teste Vendas", referralCode: "TESTE02" },
  { key: "vendedor-3", fullName: "Sabrina Teste Vendas", referralCode: "TESTE03" },
];
export const SEED_TEAM_NAME = "Equipe de Teste";

/** Famílias fictícias. cpfIndex gera um CPF sintético determinístico. */
export const SEED_FAMILIES = [
  {
    key: "familia-1",
    seller: "vendedor-1",
    titular: { fullName: "Ana Teste Almeida", birthDate: "1975-03-12", cpfIndex: 1 },
    dependents: [
      {
        fullName: "Carlos Teste Almeida",
        birthDate: "1973-08-02",
        relationship: "CONJUGE",
        cpfIndex: 2,
      },
      { fullName: "Bruna Teste Almeida", birthDate: "2005-11-20", relationship: "FILHA" },
    ],
  },
  {
    key: "familia-2",
    seller: "vendedor-2",
    titular: { fullName: "Daniel Teste Barbosa", birthDate: "1968-01-30", cpfIndex: 3 },
    dependents: [
      {
        fullName: "Elisa Teste Barbosa",
        birthDate: "1970-06-14",
        relationship: "CONJUGE",
        cpfIndex: 4,
      },
    ],
  },
  {
    key: "familia-3",
    seller: "vendedor-3",
    titular: { fullName: "Fernanda Teste Cardoso", birthDate: "1982-09-05", cpfIndex: 5 },
    dependents: [
      { fullName: "Gabriel Teste Cardoso", birthDate: "2010-02-18", relationship: "FILHO" },
      { fullName: "Helena Teste Cardoso", birthDate: "2013-07-09", relationship: "FILHA" },
      { fullName: "Igor Teste Cardoso", birthDate: "2016-12-01", relationship: "FILHO" },
    ],
  },
  {
    key: "familia-4",
    seller: "vendedor-1",
    titular: { fullName: "João Teste Duarte", birthDate: "1955-04-22", cpfIndex: 6 },
    dependents: [],
  },
  {
    key: "familia-5",
    seller: "vendedor-2",
    titular: { fullName: "Larissa Teste Esteves", birthDate: "1990-10-11", cpfIndex: 7 },
    dependents: [
      {
        fullName: "Marcos Teste Esteves",
        birthDate: "1960-05-27",
        relationship: "PAI",
        cpfIndex: 8,
      },
    ],
  },
  {
    key: "familia-6",
    seller: "vendedor-3",
    titular: { fullName: "Nelson Teste Ferreira", birthDate: "1979-12-15", cpfIndex: 9 },
    dependents: [
      { fullName: "Olga Teste Ferreira", birthDate: "1981-03-03", relationship: "CONJUGE" },
      { fullName: "Pedro Teste Ferreira", birthDate: "2008-08-08", relationship: "FILHO" },
    ],
  },
];

/**
 * Vendas pela lógica da plan-sale. members (opcional) escolhe a cobertura de
 * cada pessoa pela posição na família (0 = titular); sem members, a família
 * inteira fica coberta nos produtos da oferta.
 */
export const SEED_SALES = [
  { key: "venda-1", family: "familia-1", offerCode: "COMBO", seller: "vendedor-1", billingDay: 10 },
  {
    key: "venda-2",
    family: "familia-2",
    offerCode: "FUNERAL_ONLY",
    seller: "vendedor-2",
    billingDay: 5,
  },
  {
    key: "venda-3",
    family: "familia-3",
    offerCode: "COMBO",
    seller: "vendedor-3",
    billingDay: 15,
    members: [
      { index: 0, funeral: true, telemedicine: true },
      { index: 1, funeral: true, telemedicine: true },
      { index: 2, funeral: true, telemedicine: true },
      { index: 3, funeral: true, telemedicine: false },
    ],
  },
  {
    key: "venda-4",
    family: "familia-5",
    offerCode: "TELEMEDICINE_ONLY",
    seller: "vendedor-2",
    billingDay: 20,
  },
];

// ------------------------------------------------------------- helpers ----
/** CPF com dígitos verificadores válidos, determinístico a partir do índice. */
export function syntheticCpf(index) {
  const base = String(900000000 + index * 7919).slice(-9);
  const digits = base.split("").map(Number);
  for (const length of [9, 10]) {
    let sum = 0;
    for (let i = 0; i < length; i += 1) sum += digits[i] * (length + 1 - i);
    const rest = (sum * 10) % 11;
    digits.push(rest === 10 ? 0 : rest);
  }
  return digits.join("");
}

/** uuid fixo (formato v4) para a mesma empresa e a mesma chave do seed. */
export function seedUuid(organizationId, key) {
  const hex = createHash("sha256")
    .update(`seed-${SEED_TAG}:${organizationId}:${key}`)
    .digest("hex")
    .slice(0, 32)
    .split("");
  hex[12] = "4";
  hex[16] = ((parseInt(hex[16], 16) & 0x3) | 0x8).toString(16);
  const s = hex.join("");
  return `${s.slice(0, 8)}-${s.slice(8, 12)}-${s.slice(12, 16)}-${s.slice(16, 20)}-${s.slice(20)}`;
}

function sha256Hex(value) {
  return createHash("sha256").update(value).digest("hex");
}

/** Entradas de command_create_seller (service_role). */
export function sellerInputs(organizationId) {
  return SEED_SELLERS.map((seller) => ({
    key: seller.key,
    referralCode: seller.referralCode,
    input: {
      organizationId,
      fullName: seller.fullName,
      referralCode: seller.referralCode,
      teamName: SEED_TEAM_NAME,
      teamRole: "SELLER",
      idempotencyKey: `seed-${SEED_TAG}:seller:${seller.key}`,
    },
  }));
}

/**
 * Linhas das famílias, com os mesmos campos de create_manual_customer_family
 * (202609210001). sellerIds: chave do vendedor -> id.
 */
export function familyRows(organizationId, sellerIds) {
  const rows = {
    people: [],
    addresses: [],
    households: [],
    household_members: [],
    customer_accounts: [],
    customer_account_members: [],
  };
  const families = [];

  for (const family of SEED_FAMILIES) {
    const id = (suffix) => seedUuid(organizationId, `${family.key}:${suffix}`);
    const householdId = id("household");
    const accountId = id("account");
    const addressId = id("address");
    const displayName = `Família de ${family.titular.fullName}`;
    const members = [{ ...family.titular, relationship: "TITULAR" }, ...family.dependents];
    const personIds = members.map((_, index) => id(`person-${index}`));
    const ownerSellerId = sellerIds[family.seller] ?? null;

    members.forEach((member, index) => {
      const cpf = member.cpfIndex ? syntheticCpf(member.cpfIndex) : null;
      rows.people.push({
        id: personIds[index],
        organization_id: organizationId,
        full_name: member.fullName,
        birth_date: member.birthDate,
        cpf_hash: cpf ? sha256Hex(cpf) : null,
        cpf_last4: cpf ? cpf.slice(-4) : null,
        source: "MANUAL",
        status: "ACTIVE",
      });
    });

    rows.addresses.push({
      id: addressId,
      organization_id: organizationId,
      person_id: personIds[0],
      street: "Rua Fictícia de Teste",
      number: String(100 + families.length * 10),
      neighborhood: "Bairro de Teste",
      city: "Curitiba",
      state: "PR",
      postal_code: "80000000",
    });

    rows.households.push({
      id: householdId,
      organization_id: organizationId,
      display_name: displayName,
      primary_person_id: personIds[0],
      primary_address_id: addressId,
      status: "ACTIVE",
    });

    members.forEach((member, index) => {
      rows.household_members.push({
        household_id: householdId,
        person_id: personIds[index],
        relationship: member.relationship ?? "DEPENDENTE",
        is_primary: index === 0,
      });
    });

    rows.customer_accounts.push({
      id: accountId,
      organization_id: organizationId,
      account_kind: "HOUSEHOLD",
      household_id: householdId,
      display_name: displayName,
      owner_seller_id: ownerSellerId,
      metadata,
    });

    members.forEach((member, index) => {
      rows.customer_account_members.push({
        id: id(`account-member-${index}`),
        organization_id: organizationId,
        customer_account_id: accountId,
        person_id: personIds[index],
        role: index === 0 ? "TITULAR" : "MEMBER",
        relationship: member.relationship ?? "DEPENDENTE",
        is_primary: index === 0,
        metadata,
      });
    });

    families.push({ key: family.key, householdId, personIds });
  }

  return { rows, families };
}

/** Tabelas na ordem de gravação (pais antes dos filhos) e a chave de conflito. */
export const FAMILY_TABLES = [
  ["people", "id"],
  ["addresses", "id"],
  ["households", "id"],
  ["household_members", "household_id,person_id"],
  ["customer_accounts", "id"],
  ["customer_account_members", "id"],
];

let saleModule;
/** Regras da venda da plan-sale (TypeScript; Node 22 precisa de --experimental-strip-types). */
export async function loadSaleModule() {
  saleModule ??= await import(
    new URL("../supabase/functions/plan-sale/sale.ts", import.meta.url).href
  );
  return saleModule;
}

/**
 * Data usada para conferir a vigência do catálogo: a maior entre hoje em São
 * Paulo (a da plan-sale) e hoje em UTC. A provisão grava effective_from com o
 * current_date do banco (UTC); entre 21h e 0h de São Paulo o catálogo recém
 * provisionado ainda "começa amanhã" para a plan-sale. command_create_order já
 * aceita os dois (greatest(hoje na empresa, current_date)).
 */
export function saleCatalogDate(todayInSaoPaulo, now = new Date()) {
  const saoPaulo = todayInSaoPaulo(now);
  const utc = now.toISOString().slice(0, 10);
  return saoPaulo > utc ? saoPaulo : utc;
}

/**
 * Monta a entrada de command_create_order como a plan-sale faz em "sell":
 * catálogo da oferta, pessoas cobertas, preço do servidor e itens.
 * catalogRows: linhas lidas com as mesmas colunas da plan-sale (loadCatalog).
 * household: { row, members } como loadHousehold da plan-sale.
 */
export async function buildSaleCommand({
  organizationId,
  tenantSlug = "luto-cruzeiro",
  sale,
  family,
  sellerId,
  catalogRows,
  household,
  today,
  now,
}) {
  const {
    assembleCatalog,
    resolveCoverage,
    buildSaleQuote,
    buildOrderCommand,
    parsePlanSaleRequest,
  } = await loadSaleModule();
  const body = {
    action: "sell",
    tenantSlug,
    offerCode: sale.offerCode,
    householdId: family.householdId,
    billingDay: sale.billingDay,
    idempotencyKey: `seed-${SEED_TAG}:sale:${sale.key}`,
  };
  if (sellerId) body.sellerId = sellerId;
  if (sale.members) {
    body.members = sale.members.map((member) => ({
      personId: family.personIds[member.index],
      funeral: member.funeral,
      telemedicine: member.telemedicine,
    }));
  }
  const request = parsePlanSaleRequest(body);
  const catalog = assembleCatalog(catalogRows, today);
  const people = resolveCoverage(
    request,
    catalog.items.map((item) => item.productCode),
    household,
  );
  const quote = buildSaleQuote(catalog, people, request.selectedComponentCodes, now);
  const command = buildOrderCommand(request, catalog, quote, {
    organizationId,
    actorProfileId: "",
    correlationId: seedUuid(organizationId, `${sale.key}:correlation`),
    requestId: `seed-${SEED_TAG}:${sale.key}`,
  });
  // Sem usuário logado: a venda é do servidor (command_create_order só
  // confere a permissão quando há actorProfileId).
  delete command.actorProfileId;
  return { command, catalog, quote };
}

// ---------------------------------------------------------------- REST ----
function restClient(supabaseUrl, serviceRoleKey) {
  // No banco da EVA as tabelas e os comandos do GestorFlow ficam no schema gestor.
  const headers = {
    "content-type": "application/json",
    apikey: serviceRoleKey,
    authorization: `Bearer ${serviceRoleKey}`,
    "accept-profile": "gestor",
    "content-profile": "gestor",
  };
  async function http(method, pathAndQuery, { body, prefer } = {}) {
    const response = await fetch(`${supabaseUrl}/rest/v1/${pathAndQuery}`, {
      method,
      headers: prefer ? { ...headers, prefer } : headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const text = await response.text();
    let json;
    try {
      json = text ? JSON.parse(text) : null;
    } catch {
      json = { raw: text.slice(0, 200) };
    }
    if (!response.ok) {
      const message = json?.message ?? JSON.stringify(json);
      throw new Error(
        `${method} ${pathAndQuery.split("?")[0]}: HTTP ${response.status} ${String(message).slice(0, 200)}`,
      );
    }
    return json;
  }
  return {
    select: (table, query) => http("GET", `${table}?${query}`),
    rpc: (name, args) => http("POST", `rpc/${name}`, { body: args }),
    upsertIgnore: (table, onConflict, rows) =>
      http("POST", `${table}?on_conflict=${onConflict}`, {
        body: rows,
        prefer: "resolution=ignore-duplicates,return=minimal",
      }),
  };
}

const inList = (ids) => `in.(${ids.map((id) => encodeURIComponent(id)).join(",")})`;

/** Mesmas consultas de loadCatalog na plan-sale (aqui com service_role). */
async function loadCatalogRows(db, organizationId, offerCode) {
  const org = `organization_id=eq.${organizationId}`;
  const [offer] = await db.select(
    "offers",
    `select=id,code,name,offer_type,status,effective_from,effective_to&${org}&code=eq.${offerCode}`,
  );
  if (!offer) throw new Error(`oferta ${offerCode} não encontrada. Provisione o tenant antes.`);
  const offerItems = await db.select(
    "offer_items",
    `select=product_version_id,pricing_rule_id,sort_order&${org}&offer_id=eq.${offer.id}`,
  );
  const versionIds = offerItems.map((item) => item.product_version_id);
  const ruleIds = offerItems.map((item) => item.pricing_rule_id);
  const versions = await db.select(
    "product_versions",
    `select=id,product_id,name,status,waiting_period_days,terms_snapshot&${org}&id=${inList(versionIds)}`,
  );
  const productIds = [...new Set(versions.map((version) => version.product_id))];
  const products = await db.select(
    "products",
    `select=id,name,product_type,status&${org}&id=${inList(productIds)}`,
  );
  const rules = await db.select(
    "pricing_rules",
    `select=id,product_version_id,status,effective_from,effective_to,metadata&${org}&id=${inList(ruleIds)}`,
  );
  const components = await db.select(
    "pricing_components",
    "select=id,pricing_rule_id,code,label,component_type,amount_cents,basis_points,installments," +
      `base_component_code,applies_to_roles,required,selected_by_default,sort_order,metadata&${org}` +
      `&pricing_rule_id=${inList(ruleIds)}`,
  );
  return { offer, offerItems, versions, products, rules, components };
}

async function main() {
  const env = process.env;
  const supabaseUrl = (env.SUPABASE_URL ?? "").replace(/\/+$/, "");
  const serviceRoleKey = env.SUPABASE_SERVICE_ROLE_KEY ?? "";
  const tenantSlug = env.SEED_TENANT_SLUG ?? "luto-cruzeiro";
  const withSales = (env.SEED_SALES ?? "true") !== "false";
  if (!supabaseUrl) throw new Error("defina SUPABASE_URL.");
  if (!serviceRoleKey) throw new Error("defina SUPABASE_SERVICE_ROLE_KEY.");

  const db = restClient(supabaseUrl, serviceRoleKey);
  console.log(`Seed Luto (dados fictícios) em ${new URL(supabaseUrl).host}, tenant ${tenantSlug}.`);

  const [tenant] = await db.select(
    "platform_tenants",
    `select=organization_id,status&slug=eq.${encodeURIComponent(tenantSlug)}`,
  );
  if (!tenant?.organization_id || tenant.status !== "ACTIVE") {
    throw new Error(`tenant ${tenantSlug} não provisionado. Rode a provisão antes.`);
  }
  const organizationId = tenant.organization_id;
  const summary = {
    sellers: 0,
    sellersExisting: 0,
    families: SEED_FAMILIES.length,
    people: 0,
    sales: 0,
    salesSkipped: 0,
  };

  // Vendedores: procura pelo código de indicação; cria os que faltam.
  const sellerIds = {};
  for (const { key, referralCode, input } of sellerInputs(organizationId)) {
    const [existing] = await db.select(
      "sellers",
      `select=id&organization_id=eq.${organizationId}&referral_code=eq.${referralCode}`,
    );
    if (existing) {
      sellerIds[key] = existing.id;
      summary.sellersExisting += 1;
      continue;
    }
    const created = await db.rpc("command_create_seller", { input });
    sellerIds[key] = created.sellerId;
    summary.sellers += 1;
  }

  // Famílias, titulares e dependentes.
  const { rows, families } = familyRows(organizationId, sellerIds);
  for (const [table, onConflict] of FAMILY_TABLES) {
    await db.upsertIgnore(table, onConflict, rows[table]);
  }
  summary.people = rows.people.length;

  // Vendas pela lógica da plan-sale.
  if (withSales) {
    const { todayInSaoPaulo } = await loadSaleModule();
    const today = saleCatalogDate(todayInSaoPaulo);
    const catalogs = new Map();
    for (const sale of SEED_SALES) {
      const family = families.find((item) => item.key === sale.family);
      const already = await db.select(
        "orders",
        `select=id&organization_id=eq.${organizationId}&household_id=eq.${family.householdId}&limit=1`,
      );
      if (already.length > 0) {
        summary.salesSkipped += 1;
        continue;
      }
      if (!catalogs.has(sale.offerCode)) {
        catalogs.set(sale.offerCode, await loadCatalogRows(db, organizationId, sale.offerCode));
      }
      const [householdRow] = await db.select(
        "households",
        `select=id,status,primary_person_id&organization_id=eq.${organizationId}&id=eq.${family.householdId}`,
      );
      const members = await db.select(
        "household_members",
        `select=person_id,relationship,is_primary,left_at&household_id=eq.${family.householdId}`,
      );
      const { command } = await buildSaleCommand({
        organizationId,
        tenantSlug,
        sale,
        family,
        sellerId: sellerIds[sale.seller],
        catalogRows: catalogs.get(sale.offerCode),
        household: { row: householdRow ?? null, members },
        today,
      });
      const order = await db.rpc("command_create_order", { input: command });
      if (order?.duplicate) summary.salesSkipped += 1;
      else summary.sales += 1;
    }
  }

  console.log(JSON.stringify({ ok: true, synthetic: true, organizationId, ...summary }, null, 2));
}

function isTypeScriptLoadError(error) {
  return error?.code === "ERR_UNKNOWN_FILE_EXTENSION";
}

const invokedDirectly = process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href;
if (invokedDirectly) {
  try {
    await loadSaleModule();
  } catch (error) {
    if (!isTypeScriptLoadError(error) || process.execArgv.includes("--experimental-strip-types")) {
      throw error;
    }
    // Node 22 sem suporte a TypeScript ligado: roda de novo com a opção.
    const child = spawnSync(
      process.execPath,
      ["--experimental-strip-types", "--no-warnings", ...process.argv.slice(1)],
      { stdio: "inherit" },
    );
    process.exit(child.status ?? 1);
  }
  try {
    await main();
  } catch (error) {
    console.error(`Erro: ${error instanceof Error ? error.message : String(error)}`);
    process.exit(1);
  }
}
