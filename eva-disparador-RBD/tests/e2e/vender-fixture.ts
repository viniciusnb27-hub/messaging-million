import type { Page } from "./network-guard";
import {
  FLAG_VENDER_CAMPO,
  FLAG_VENDER_V1,
  VENDER_ROUTES,
} from "../../src/lib/eva/vender/contract";
import {
  MOCK_EMPRESA_ID,
  MOCK_FIELD_SALES,
  MOCK_FIELD_TODAY,
  MOCK_LEAD_CARDS,
  MOCK_LEAD_ID,
  MOCK_PLANS,
  MOCK_POSTSALE,
  MOCK_PROPOSAL_SENT,
} from "../../src/components/eva/vender/mock";

// Sessão sintética de vendedor para os e2e do modo vendedor (Trem V1). Nada sai da máquina:
// toda chamada ao Supabase é respondida aqui, com os dados de `mock.ts`.

/**
 * Troque para `true` quando as telas reais das frentes A a I estiverem na branch do trem
 * (a coordenação faz isso no fim). Enquanto estiver `false`, os specs `vender-*` se declaram
 * pulados com o motivo abaixo, para não derrubar o CI por tela que ainda não existe.
 */
export const VENDER_TELAS_PRONTAS = false;
export const MOTIVO_TELAS_PENDENTES =
  "Depende das telas /vender/* (frentes A a I do Trem V1). Troque VENDER_TELAS_PRONTAS para true em tests/e2e/vender-fixture.ts quando elas estiverem na branch.";

export const SUPABASE = "http://127.0.0.1:54331";
export const APP_ORIGIN = `http://127.0.0.1:${process.env.EVA_E2E_PORT ?? "3101"}`;
export const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
] as const;

const USER_ID = "vender-seller-e2e";
const EMPRESA = {
  id: MOCK_EMPRESA_ID,
  name: "Empresa Sintética",
  slug: "vender-e2e",
  active: true,
};

function jwt(userId: string) {
  const enc = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return `${enc({ alg: "none", typ: "JWT" })}.${enc({ sub: userId, role: "authenticated", exp: Math.floor(Date.now() / 1000) + 3600 })}.synthetic-signature`;
}

export type SellerOptions = {
  /** Flag `eva.vender_v1` (padrão: ligada). */
  venderV1?: boolean;
  /** Flag `eva.vender_campo` (padrão: desligada). */
  venderCampo?: boolean;
  /** `sales_enabled` do MobiPedidos (padrão: false, que é o estado de hoje). */
  mobipedidosSalesEnabled?: boolean;
  /** Respostas extras de RPC, por nome. Vencem as respostas padrão. */
  rpc?: Record<string, unknown>;
  /** Chamadas de RPC que a tela fez, na ordem (preenchido pelo fixture). */
  calls?: Array<{ name: string; body: unknown }>;
};

/** Respostas padrão das RPCs que as telas do vendedor leem. Nomes seguem `contract.ts` (RPC). */
export function defaultSellerRpc(options: SellerOptions): Record<string, unknown> {
  return {
    eva_seller_postsale_queue: { enabled: true, items: MOCK_POSTSALE },
    eva_product_plans_list: { enabled: true, items: planRows() },
    eva_field_mission_today: MOCK_FIELD_TODAY,
    eva_field_sales_today: MOCK_FIELD_SALES,
    eva_field_visit_set_status: { ok: true },
    eva_field_checkin: { ok: true },
    eva_product_sale_check: (productCode: string | undefined) =>
      productCode === "MOBIPEDIDOS" && !options.mobipedidosSalesEnabled
        ? { available: false, reason: "sales_disabled" }
        : { available: true },
    eva_product_proposals_list: [MOCK_PROPOSAL_SENT],
    eva_seller_action_queue: MOCK_LEAD_CARDS,
    eva_seller_set_next_action: { ok: true },
  };
}

function planRows() {
  return MOCK_PLANS.map((plan) => ({
    productCode: plan.productCode,
    planCode: plan.planCode,
    label: plan.label,
    monthlyCents: plan.referenceMonthlyCents ?? 0,
    billingInterval: "MONTH",
    status: "ACTIVE",
  }));
}

export async function asSeller(page: Page, options: SellerOptions = {}) {
  const json = (body: unknown, headers: Record<string, string> = {}) => ({
    status: 200,
    contentType: "application/json",
    headers,
    body: JSON.stringify(body),
  });
  const featureFlags = {
    [FLAG_VENDER_V1]: options.venderV1 ?? true,
    [FLAG_VENDER_CAMPO]: options.venderCampo ?? false,
  };
  const rpcAnswers = { ...defaultSellerRpc(options), ...options.rpc };
  const user = {
    id: USER_ID,
    aud: "authenticated",
    role: "authenticated",
    email: `${USER_ID}@example.test`,
  };
  const session = {
    access_token: jwt(USER_ID),
    refresh_token: "synthetic-refresh",
    token_type: "bearer",
    expires_in: 3600,
    expires_at: Math.floor(Date.now() / 1000) + 3600,
    user,
  };
  await page.addInitScript(
    ({ session, empresaId, userId }) => {
      localStorage.setItem("sb-127-auth-token", JSON.stringify(session));
      localStorage.setItem(`eva:selected-empresa:${userId}`, empresaId);
    },
    { session, empresaId: EMPRESA.id, userId: USER_ID },
  );
  await page.route("**/*", async (route) => {
    const url = route.request().url();
    if (!url.startsWith(SUPABASE)) {
      if (new URL(url).origin === APP_ORIGIN) return route.continue();
      return route.abort();
    }
    if (url.includes("/auth/v1/user")) return route.fulfill(json(user));
    if (url.includes("/rest/v1/user_roles")) return route.fulfill(json([{ role: "seller" }]));
    if (url.includes("/rest/v1/profiles")) return route.fulfill(json({ active: true }));
    if (url.includes("/rest/v1/crm_empresa_members"))
      return route.fulfill(json([{ role: "seller", crm_empresas: EMPRESA }]));
    if (url.includes("/rest/v1/rpc/eva_list_available_empresas"))
      return route.fulfill(json([{ ...EMPRESA, role: "seller" }]));
    if (url.includes("/rest/v1/rpc/eva_my_runtime_context"))
      return route.fulfill(
        json({
          userId: USER_ID,
          empresaId: EMPRESA.id,
          roles: ["seller"],
          positionKeys: [],
          capabilities: ["sales.workspace.read", "sales.field.sell"],
          businessUnitIds: [],
          primaryBusinessUnitId: null,
          featureFlags,
          ownerCLevel: false,
          degraded: false,
        }),
      );
    if (url.includes("/rest/v1/rpc/eva_my_operations"))
      return route.fulfill(json([{ empresa_id: EMPRESA.id, role: "seller" }]));
    const rpc = /\/rest\/v1\/rpc\/([a-z0-9_]+)/.exec(url);
    if (rpc) {
      const body = route.request().postDataJSON() as unknown;
      options.calls?.push({ name: rpc[1], body });
      const answer = rpcAnswers[rpc[1]];
      if (typeof answer === "function") {
        const productCode = (body as { p_product_code?: string } | null)?.p_product_code;
        return route.fulfill(json((answer as (code?: string) => unknown)(productCode)));
      }
      if (answer !== undefined) return route.fulfill(json(answer));
    }
    if (url.includes("/rest/v1/") || url.includes("/functions/v1/")) return route.fulfill(json([]));
    return route.abort();
  });
}

/** Rotas do modo vendedor que a varredura de rolagem lateral percorre. */
export const VENDER_ROUTES_SCAN: readonly string[] = [
  VENDER_ROUTES.home,
  VENDER_ROUTES.lead(MOCK_LEAD_ID),
  `${VENDER_ROUTES.lead(MOCK_LEAD_ID)}?aba=venda`,
  `${VENDER_ROUTES.lead(MOCK_LEAD_ID)}?aba=cliente`,
  VENDER_ROUTES.sales,
  VENDER_ROUTES.customers,
  VENDER_ROUTES.field,
];
