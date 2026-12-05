// Venda do plano funerário e de telemedicina (Cruzeiro Life).
//
// Autenticada (verify_jwt = true). Ações:
// - quote: calcula o preço no servidor a partir do catálogo da empresa, para
//   uma família cadastrada (householdId) ou uma simulação sem dados pessoais
//   (beneficiaries com papel e coberturas). Não grava nada.
// - sell: recalcula o preço e chama command_create_order, que cria pedido,
//   contratos, assinaturas, beneficiários e fim da carência.
//
// Segurança:
// - o navegador nunca manda preço: campos de valor são recusados e o preço sai
//   do catálogo com o motor de packages/domain (cópia em ./pricing.ts);
// - a empresa vem do tenantSlug e precisa ter os módulos funeral_assistance ou
//   telemedicine (ou ser o produto CRUZEIRO_LIFE): o conteúdo da Cruzeiro não
//   aparece para os demais tenants;
// - as leituras usam o JWT do usuário (RLS) e o usuário precisa ser membro
//   ativo da empresa;
// - command_create_order só aceita service_role e confere, com o usuário do
//   JWT (actorProfileId), a permissão sales.write e que família, oferta,
//   vendedor, produtos e pessoas são da mesma empresa;
// - erros do banco viram mensagens fixas em português; nada do banco vaza.

import { gestorServe } from "../_shared/gestor/serve.ts";
import { corsHeaders, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";
import {
  assembleCatalog,
  assertSellAllowed,
  buildOrderCommand,
  buildSaleQuote,
  describeError,
  parsePlanSaleRequest,
  quoteView,
  resolveCoverage,
  SaleDatabaseError,
  SaleInputError,
  todayInSaoPaulo,
  type Catalog,
  type CatalogRows,
  type HouseholdMemberRow,
  type HouseholdRow,
  type OfferItemRow,
  type OfferRow,
  type PlanSaleRequest,
  type PricingComponentRow,
  type PricingRuleRow,
  type ProductRow,
  type ProductVersionRow,
} from "./sale.ts";

const funeralModules = ["funeral_assistance", "telemedicine"] as const;
const CRUZEIRO_LIFE_PRODUCT_CODE = "CRUZEIRO_LIFE";
const MAX_BODY_BYTES = 32_768;

type UserClient = ReturnType<typeof authenticatedClient>;

async function authenticate(request: Request): Promise<{ client: UserClient; userId: string }> {
  const header = request.headers.get("authorization") ?? "";
  const token = header.toLowerCase().startsWith("bearer ") ? header.slice(7).trim() : "";
  if (!token) throw new SaleInputError("Entre na sua conta para continuar.", 401);
  const client = authenticatedClient(request);
  const { data, error } = await client.auth.getUser(token);
  if (error || !data.user) throw new SaleInputError("Sessão expirada. Entre de novo.", 401);
  return { client, userId: data.user.id };
}

/** Empresa do tenant, só se ela vende planos (funeral ou telemedicina). */
async function resolveOrganization(planRequest: PlanSaleRequest): Promise<string> {
  const service = serviceClient();
  const { data: tenant, error } = await service
    .from("platform_tenants")
    .select("id, organization_id, config")
    .eq("slug", planRequest.tenantSlug)
    .eq("status", "ACTIVE")
    .maybeSingle();
  if (error) throw new Error("tenant lookup failed");
  if (!tenant?.organization_id) throw new SaleInputError("Empresa não encontrada.", 404);

  const organizationId = String(tenant.organization_id).toLowerCase();
  if (planRequest.organizationId && planRequest.organizationId !== organizationId) {
    throw new SaleInputError("Empresa e tenant não conferem.");
  }

  const config = (tenant.config ?? {}) as { product?: { commercialProductCode?: unknown } };
  if (config.product?.commercialProductCode === CRUZEIRO_LIFE_PRODUCT_CODE) return organizationId;

  const { data: modules, error: moduleError } = await service
    .from("tenant_module_entitlements")
    .select("module_code")
    .eq("tenant_id", tenant.id)
    .eq("organization_id", organizationId)
    .eq("enabled", true)
    .in("module_code", [...funeralModules]);
  if (moduleError) throw new Error("module lookup failed");
  if (!modules?.length) {
    throw new SaleInputError("A venda de planos não está habilitada para esta empresa.", 403);
  }
  return organizationId;
}

async function assertActiveMember(client: UserClient, organizationId: string, userId: string) {
  const { data, error } = await client
    .from("organization_memberships")
    .select("id")
    .eq("organization_id", organizationId)
    .eq("profile_id", userId)
    .eq("status", "ACTIVE")
    .maybeSingle();
  if (error) throw new Error("membership lookup failed");
  if (!data) throw new SaleInputError("Você não tem acesso a esta empresa.", 403);
}

function rows<T>(result: { data: unknown; error: unknown }, scope: string): T[] {
  if (result.error) throw new Error(`${scope} lookup failed`);
  return (result.data ?? []) as T[];
}

async function loadCatalog(
  client: UserClient,
  organizationId: string,
  planRequest: PlanSaleRequest,
  today: string,
): Promise<Catalog> {
  let offerQuery = client
    .from("offers")
    .select("id, code, name, offer_type, status, effective_from, effective_to")
    .eq("organization_id", organizationId);
  offerQuery = planRequest.offerId
    ? offerQuery.eq("id", planRequest.offerId)
    : offerQuery.eq("code", planRequest.offerCode ?? "");
  const offerResult = await offerQuery.maybeSingle();
  if (offerResult.error) throw new Error("offer lookup failed");
  const offer = (offerResult.data ?? null) as OfferRow | null;
  if (!offer) throw new SaleInputError("Oferta não encontrada ou inativa nesta empresa.", 404);

  const offerItems = rows<OfferItemRow>(
    await client
      .from("offer_items")
      .select("product_version_id, pricing_rule_id, sort_order")
      .eq("organization_id", organizationId)
      .eq("offer_id", offer.id),
    "offer items",
  );
  const versionIds = offerItems.map((item) => item.product_version_id);
  const ruleIds = offerItems.map((item) => item.pricing_rule_id);

  const versions = versionIds.length
    ? rows<ProductVersionRow>(
        await client
          .from("product_versions")
          .select("id, product_id, name, status, waiting_period_days, terms_snapshot")
          .eq("organization_id", organizationId)
          .in("id", versionIds),
        "product versions",
      )
    : [];
  const productIds = [...new Set(versions.map((version) => version.product_id))];
  const products = productIds.length
    ? rows<ProductRow>(
        await client
          .from("products")
          .select("id, name, product_type, status")
          .eq("organization_id", organizationId)
          .in("id", productIds),
        "products",
      )
    : [];
  const rules = ruleIds.length
    ? rows<PricingRuleRow>(
        await client
          .from("pricing_rules")
          .select("id, product_version_id, status, effective_from, effective_to, metadata")
          .eq("organization_id", organizationId)
          .in("id", ruleIds),
        "pricing rules",
      )
    : [];
  const components = ruleIds.length
    ? rows<PricingComponentRow>(
        await client
          .from("pricing_components")
          .select(
            "id, pricing_rule_id, code, label, component_type, amount_cents, basis_points, installments, base_component_code, applies_to_roles, required, selected_by_default, sort_order, metadata",
          )
          .eq("organization_id", organizationId)
          .in("pricing_rule_id", ruleIds),
        "pricing components",
      )
    : [];

  const catalogRows: CatalogRows = { offer, offerItems, versions, products, rules, components };
  return assembleCatalog(catalogRows, today);
}

async function loadHousehold(client: UserClient, organizationId: string, householdId: string) {
  const householdResult = await client
    .from("households")
    .select("id, status, primary_person_id")
    .eq("organization_id", organizationId)
    .eq("id", householdId)
    .maybeSingle();
  if (householdResult.error) throw new Error("household lookup failed");
  const row = (householdResult.data ?? null) as HouseholdRow | null;
  if (!row) return { row: null, members: [] as HouseholdMemberRow[] };
  const members = rows<HouseholdMemberRow>(
    await client
      .from("household_members")
      .select("person_id, relationship, is_primary, left_at")
      .eq("household_id", householdId),
    "household members",
  );
  return { row, members };
}

function safeRequestId(id: string): string {
  return /^[A-Za-z0-9._:-]{1,100}$/.test(id) ? id : crypto.randomUUID();
}

gestorServe(async (request) => {
  const id = safeRequestId(requestId(request));
  // 204 não pode ter corpo (o Response do Deno recusa).
  if (request.method === "OPTIONS")
    return new Response(null, { status: 204, headers: corsHeaders });
  if (request.method !== "POST") {
    return jsonResponse(
      { error: { code: "METHOD_NOT_ALLOWED", message: "Método não permitido.", requestId: id } },
      405,
    );
  }

  try {
    const contentLength = Number(request.headers.get("content-length") ?? "0");
    if (contentLength > MAX_BODY_BYTES) throw new SaleInputError("Requisição muito grande.", 413);

    const { client, userId } = await authenticate(request);

    const parsed: unknown = await request.json().catch(() => null);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw new SaleInputError("Corpo JSON inválido.");
    }
    const planRequest = parsePlanSaleRequest(parsed as Record<string, unknown>);

    const organizationId = await resolveOrganization(planRequest);
    await assertActiveMember(client, organizationId, userId);

    const today = todayInSaoPaulo();
    const catalog = await loadCatalog(client, organizationId, planRequest, today);
    const household = planRequest.householdId
      ? await loadHousehold(client, organizationId, planRequest.householdId)
      : undefined;
    const people = resolveCoverage(
      planRequest,
      catalog.items.map((item) => item.productCode),
      household,
    );
    const quote = buildSaleQuote(catalog, people, planRequest.selectedComponentCodes);
    const view = { organizationId, ...quoteView(catalog, quote) };

    if (planRequest.action === "quote") {
      return jsonResponse({ ok: true, result: view, requestId: id }, 200);
    }

    assertSellAllowed(Deno.env.get("GESTOR_APP_ENV"), catalog);
    const input = buildOrderCommand(planRequest, catalog, quote, {
      organizationId,
      actorProfileId: userId,
      correlationId: crypto.randomUUID(),
      requestId: id,
    });
    const { data, error } = await serviceClient().rpc("command_create_order", { input });
    if (error) throw new SaleDatabaseError(error);

    const order = (data ?? {}) as Record<string, unknown>;
    return jsonResponse(
      {
        ok: true,
        result: {
          ...view,
          order: {
            id: order.id,
            number: order.number,
            status: order.status,
            sellerId: order.sellerId ?? null,
            contractIds: order.contractIds ?? [],
            subscriptions: order.subscriptions ?? [],
            duplicate: order.duplicate === true,
          },
        },
        requestId: id,
      },
      order.duplicate === true ? 200 : 201,
    );
  } catch (error) {
    const view = describeError(error);
    if (view.status >= 500) {
      // Só o tipo e o código do erro: sem corpo, sem dados pessoais.
      console.error(
        JSON.stringify({
          function: "plan-sale",
          requestId: id,
          kind: error instanceof SaleDatabaseError ? "database" : "internal",
          code: error instanceof SaleDatabaseError ? error.databaseCode : undefined,
        }),
      );
    }
    return jsonResponse(
      { error: { code: view.code, message: view.message, requestId: id } },
      view.status,
    );
  }
});
