import type { Page } from "./network-guard";
import { EVA_V11_MODULES } from "../../src/lib/eva/v11/modules";

// Sessão sintética da Diretoria com dados de mentira nas RPCs que as telas da Diretoria leem
// (Cockpit, Visão geral, BI, Saúde, Metas, Equipe, Logs e os hubs). Serve ao teste de layout em
// 375px e 1440px: prova que as telas cabem e mostram o essencial com dados, não dados reais.
export const SUPABASE = "http://127.0.0.1:54331";
export const APP_ORIGIN = `http://127.0.0.1:${process.env.EVA_E2E_PORT ?? "3101"}`;
const USER_ID = "diretoria-layout-e2e";
export const EMPRESA = {
  id: "empresa-layout-e2e",
  name: "Empresa Sintética",
  slug: "layout-e2e",
  active: true,
};

const featureFlags = Object.fromEntries(
  EVA_V11_MODULES.filter((module) => module.flag && !module.key.startsWith("vender.")).map(
    (module) => [module.flag, true],
  ),
);

function jwt(userId: string) {
  const enc = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return `${enc({ alg: "none", typ: "JWT" })}.${enc({ sub: userId, role: "authenticated", exp: Math.floor(Date.now() / 1000) + 3600 })}.synthetic-signature`;
}

const now = Date.now();
const iso = (offsetMs = 0) => new Date(now + offsetMs).toISOString();

export const RPC_FIXTURES: Record<string, unknown> = {
  eva_cockpit_snapshot: {
    generated_at: iso(),
    filters: {},
    sales: {
      today_cents: 3990,
      week_cents: 15960,
      month_cents: 47880,
      today_count: 1,
      week_count: 4,
      month_count: 12,
      period_cents: 47880,
      period_count: 12,
    },
    funnel: { days: 30, sent: 420, replied: 96, signups: 31, pix_generated: 22, pix_paid: 12 },
    recurring: { month_cents: 119700, active_contracts: 30 },
    delinquency: {
      overdue_count: 3,
      overdue_cents: 11970,
      billed_month_cents: 119700,
      billed_to_date_cents: 358000,
    },
    chips: { healthy: 5, down: 2, total: 7 },
    campaigns: [
      {
        id: "c1",
        name: "Campanha com um nome bem comprido para testar o corte em telas pequenas",
        status: "running",
        total_contacts: 500,
        sent_count: 320,
        replied_count: 41,
      },
      {
        id: "c2",
        name: "Reativação",
        status: "pending",
        total_contacts: 80,
        sent_count: 0,
        replied_count: 0,
      },
    ],
    pending_approvals: {
      campaigns: 1,
      items: [
        {
          campaign_id: "c3",
          campaign_kind: "whatsapp",
          requested_at: iso(-3600_000),
          name: "Nova campanha de outubro",
        },
      ],
    },
    ai_cost: null,
  },
  eva_finance_reconciliation_alerts: {
    enabled: true,
    lastRunAt: iso(-20 * 60_000),
    open: 2,
    blocking: 0,
    alerts: [
      {
        id: "alerta-1",
        code: "payment_confirmed_installment_open",
        severity: "ERROR",
        label: "Pago no Asaas, mas a parcela continua em aberto",
        action: "Conferir a baixa da parcela; o cliente pode estar sendo cobrado de novo.",
        count: 1,
        reportDate: iso().slice(0, 10),
        detectedAt: iso(-3_600_000),
        changedAt: null,
        sample: [],
      },
      {
        id: "alerta-2",
        code: "lsx_sync_stuck",
        severity: "WARNING",
        label: "Sincronização com a LSX sem resposta há mais de 2 horas",
        action: "Conferir o worker da LSX e reenviar.",
        count: 3,
        reportDate: iso().slice(0, 10),
        detectedAt: iso(-7_200_000),
        changedAt: iso(-1_800_000),
        sample: [],
      },
    ],
  },
  eva_diretoria_atencao: {
    generated_at: iso(),
    courtesy: { active: 32, ending_7d: 32, paid_externally: 2, alerts_open: 32 },
    trial: { active: 3, waiting_portal: 1, identity_review: 1 },
    overdue: { grace_days: 10, in_grace: 2, suspended: 1 },
    nfse: { error: 1, pending: 2, issued_month: 9 },
    chips: { warming: 2, active: 3, quarantine: 0 },
    data_quality_open: 6,
    finance_reconciliation: { open: 2, blocking: 0, errors: 1 },
  },
  eva_c_level_system_health: {
    generatedAt: iso(),
    queues: [
      {
        key: "agent_message_jobs",
        label: "Respostas do WhatsApp na fila",
        worker: "process-message-worker",
        pending: 2,
        stale: 0,
        escalated: 0,
        oldestAgeSeconds: 40,
        thresholdSeconds: 300,
        status: "ok",
      },
      {
        key: "asaas_event_inbox",
        label: "Eventos do Asaas a processar",
        worker: "asaas-payment-inbox-worker",
        pending: 0,
        stale: 0,
        escalated: 0,
        oldestAgeSeconds: null,
        thresholdSeconds: 300,
        status: "ok",
      },
    ],
    scheduler: { leases: [] },
    chips: {
      total: 9,
      connected: 1,
      failing: 8,
      unassigned: 2,
      sentToday: 120,
      capacityToday: 200,
      nearCap: 0,
      devices: [
        {
          id: "d1",
          name: "Chip 01 com nome comprido para testar",
          status: "connected",
          sentToday: 120,
          dailyLimit: 200,
          failureStreak: 0,
          circuitOpen: false,
          lastHealthCheckAt: iso(),
          unassigned: false,
        },
        {
          id: "d2",
          name: "Chip 02",
          status: "disconnected",
          sentToday: 0,
          dailyLimit: 200,
          failureStreak: 3,
          circuitOpen: false,
          lastHealthCheckAt: null,
          unassigned: true,
        },
      ],
    },
    alerts: { flag: "eva.system_health_alerts", enabled: false },
  },
  eva_c_level_system_failures: {
    generatedAt: iso(),
    failures: {
      totals: { total: 4, serverErrors: 1, distinctReasons: 2 },
      top: [],
      hotFunctions: [],
    },
    asaasWebhook: { clientErrors24h: 0, serverErrors24h: 0, serverErrorsLastHour: 0, byReason: [] },
    queues: [],
    chips: { inScope: 9, connected: 1, disconnected: 8, devices: [] },
    clinicalSync: { unknown: 0, unknownChanged24h: 0, escalated: 0, oldestUnknownSeconds: null },
    critical: [
      { key: "courtesy:ending_soon", label: "Cortesia vence em até 7 dias: decidir na ficha" },
    ],
    alerts: { flag: "eva.system_health_alerts", enabled: false, open: [] },
  },
  eva_executive_bi_summary: {
    calculatedAt: iso(),
    dre: {
      grossRevenueCents: 119700,
      deductionsCents: 18500,
      netRevenueCents: 101200,
      directCostsCents: 12000,
      contributionMarginCents: 89200,
      operatingExpensesCents: 40000,
      managementEbitdaCents: 49200,
      financialResultCents: -1990,
      managementResultCents: 47210,
      dataQualityStatus: "attention",
    },
    units: [
      {
        id: "u1",
        code: "sede",
        name: "EVA (sede)",
        unitType: "corporate_owned",
        consolidationMode: "full",
        managementResultCents: 47210,
        contributionMarginCents: 89200,
      },
      {
        id: "u2",
        code: "rev",
        name: "Revenda com nome comprido de teste",
        unitType: "franchise_external",
        consolidationMode: "management_only",
        managementResultCents: 0,
        contributionMarginCents: 0,
      },
    ],
  },
  eva_clevel_bi_by_product: {
    periodStart: "2026-10-01",
    periodEnd: "2026-10-01",
    calculatedAt: iso(),
    products: [
      {
        productId: "p1",
        productCode: "MOBIMEDICAL",
        productName: "MobiMedical",
        yattaRevenue: {
          billedCents: 119700,
          receivedCents: 47880,
          openCents: 71820,
          overdueCents: 11970,
        },
        customerVolume: { billedCents: 0, receivedCents: 0, openCents: 0, overdueCents: 0 },
        activeContracts: 30,
        newContracts: 12,
        cancelledContracts: 1,
        customers: 30,
        usageQuantity: 0,
        customerGmvCents: 0,
      },
    ],
  },
  eva_clevel_bi_by_customer: {
    periodStart: "2026-10-01",
    periodEnd: "2026-10-01",
    calculatedAt: iso(),
    customers: [],
  },
  eva_bi_product_monthly_refresh: {
    month: "2026-10-01",
    rows: 1,
    calculatedAt: iso(),
    externalEffects: false,
  },
  eva_goals_summary: {
    periodMonth: "2026-10-01",
    assignments: [
      {
        ownerType: "seller",
        ownerId: "s1",
        metricKey: "new_paid_mrr",
        targetCents: 500000,
        rampPercent: 50,
        effectiveTargetCents: 250000,
      },
      {
        ownerType: "seller",
        ownerId: "s2",
        metricKey: "new_paid_mrr",
        targetCents: 500000,
        rampPercent: 100,
        effectiveTargetCents: 500000,
      },
      {
        ownerType: "business_unit",
        ownerId: "u2",
        metricKey: "new_paid_mrr",
        targetCents: 2000000,
        rampPercent: 100,
        effectiveTargetCents: 2000000,
      },
    ],
  },
  eva_team_management_summary: {
    units: [
      {
        id: "t1",
        code: "company",
        name: "Empresa",
        unitType: "company",
        parentUnitId: null,
        active: true,
      },
      {
        id: "t2",
        code: "tech",
        name: "Tecnologia",
        unitType: "department",
        parentUnitId: "t1",
        active: true,
      },
    ],
    people: [
      {
        positionId: "p1",
        userId: "u1",
        name: "Pessoa Um",
        email: null,
        positionKey: "ceo",
        title: "CEO",
        unitId: "t1",
        reportsToPositionId: null,
        primary: true,
        active: true,
      },
      {
        positionId: "p2",
        userId: "u1",
        name: "Pessoa Um",
        email: null,
        positionKey: "cto",
        title: "CTO",
        unitId: "t2",
        reportsToPositionId: null,
        primary: false,
        active: true,
      },
      {
        positionId: "p3",
        userId: "u2",
        name: "Pessoa Dois com nome bem comprido",
        email: null,
        positionKey: "dev",
        title: "Desenvolvedora sênior de plataforma",
        unitId: "t2",
        reportsToPositionId: "p2",
        primary: true,
        active: true,
      },
    ],
  },
  // Integrações → Anúncios: os quatro canais, um com credencial salva e um com erro.
  eva_ads_integrations_status: {
    empresaId: EMPRESA.id,
    diretoria: true,
    generatedAt: iso(),
    spendFlag: { key: "eva.ads_spend_import", enabled: false, updatedAt: null },
    channels: [
      {
        channel: "meta_ads",
        flags: [{ key: "eva.meta_ads", enabled: true, updatedAt: iso(-3_600_000) }],
        credentials: [
          {
            secretName: "META_ADS_ACCESS_TOKEN",
            required: true,
            kind: "secret",
            configured: true,
            configuredAt: iso(-86_400_000),
            last4: "a1b2",
          },
          {
            secretName: "META_ADS_AD_ACCOUNT_ID",
            required: false,
            kind: "id",
            configured: true,
            configuredAt: iso(-86_400_000),
            last4: "8877",
          },
          {
            secretName: "META_ADS_APP_SECRET",
            required: false,
            kind: "secret",
            configured: false,
            configuredAt: null,
            last4: null,
          },
        ],
        lastSyncAt: iso(-1_800_000),
        lastError: null,
        lastCheck: {
          ok: true,
          state: "verified",
          reason: "authenticated",
          sources: { META_ADS_ACCESS_TOKEN: "vault" },
          checkedAt: iso(-600_000),
        },
      },
      {
        channel: "google_ads",
        flags: [
          { key: "eva.google_ads_sync", enabled: false, updatedAt: null },
          { key: "eva.google_ads_controls", enabled: false, updatedAt: null },
        ],
        credentials: [
          {
            secretName: "GOOGLE_ADS_DEVELOPER_TOKEN",
            required: true,
            kind: "secret",
            configured: false,
            configuredAt: null,
            last4: null,
          },
          {
            secretName: "GOOGLE_ADS_CUSTOMER_ID",
            required: true,
            kind: "id",
            configured: false,
            configuredAt: null,
            last4: null,
          },
        ],
        lastSyncAt: null,
        lastError: null,
        lastCheck: null,
      },
      {
        channel: "conversions",
        flags: [{ key: "eva.ads_conversions", enabled: false, updatedAt: null }],
        credentials: [
          {
            secretName: "META_CAPI_PIXEL_ID",
            required: true,
            kind: "id",
            configured: false,
            configuredAt: null,
            last4: null,
          },
        ],
        lastSyncAt: null,
        lastError: null,
        lastCheck: null,
      },
      {
        channel: "whatsapp_cloud",
        flags: [{ key: "eva.whatsapp_cloud", enabled: false, updatedAt: null }],
        credentials: [
          {
            secretName: "WHATSAPP_CLOUD_ACCESS_TOKEN",
            required: true,
            kind: "secret",
            configured: false,
            configuredAt: null,
            last4: null,
          },
        ],
        lastSyncAt: null,
        lastError: { code: "whatsapp_cloud_credential_rejected", at: iso(-7_200_000) },
        lastCheck: {
          ok: false,
          state: "error",
          reason: "whatsapp_cloud_credential_rejected",
          sources: { WHATSAPP_CLOUD_ACCESS_TOKEN: "env" },
          checkedAt: iso(-7_200_000),
        },
      },
    ],
  },
  eva_roas_report: {
    period: { start: "2026-10-20", end: "2026-10-26" },
    rows: [
      {
        channel: "ANUNCIO_META",
        campaign_key: "9001",
        campaign_name: "Telemedicina",
        spend_cents: 15990,
      },
      {
        channel: "ANUNCIO_GOOGLE",
        campaign_key: "77",
        campaign_name: "Pesquisa",
        spend_cents: 4210,
      },
    ],
  },
};

const TABLE_FIXTURES: Array<{ match: string; rows: unknown; range?: string }> = [
  {
    match: "/rest/v1/conversations",
    range: "0-2/37",
    rows: [
      {
        id: "cv1",
        contact_number: "5541999990001",
        contact_name: "Contato de teste com um nome comprido",
        status: "active",
        last_message_at: iso(-60_000),
        created_at: iso(-3600_000),
        agent_paused: false,
        agents: { name: "Agente de vendas" },
        devices: { name: "Chip principal" },
        crm_leads: [{ id: "ld1" }],
        messages: [{ count: 12 }],
      },
      {
        id: "cv2",
        contact_number: "5541999990002",
        contact_name: null,
        status: "transferred",
        last_message_at: iso(-7200_000),
        created_at: iso(-9000_000),
        agent_paused: false,
        agents: { name: "Agente de suporte" },
        messages: [{ count: 3 }],
      },
      {
        id: "cv3",
        contact_number: "5541999990003",
        contact_name: "Outro contato",
        status: "paused",
        last_message_at: null,
        created_at: iso(-86400_000),
        agent_paused: true,
        agents: null,
        messages: [{ count: 0 }],
      },
    ],
  },
  {
    match: "/rest/v1/agents",
    rows: [
      { id: "a1", name: "Agente de vendas", status: "active" },
      { id: "a2", name: "Agente de suporte", status: "active" },
    ],
  },
  {
    match: "/rest/v1/eva_products",
    rows: [
      { id: "p1", name: "MobiMedical" },
      { id: "p2", name: "MobiPedidos" },
    ],
  },
  {
    match: "/rest/v1/device_empresa_assignments",
    rows: [{ device_id: "d1" }, { device_id: "d2" }],
  },
  {
    match: "/rest/v1/devices",
    rows: [
      {
        id: "d1",
        name: "Chip principal",
        status: "connected",
        failure_streak: 0,
        circuit_open_until: null,
      },
      {
        id: "d2",
        name: "Chip reserva",
        status: "disconnected",
        failure_streak: 3,
        circuit_open_until: null,
      },
    ],
  },
];

export async function asDiretoria(page: Page) {
  const json = (body: unknown, headers: Record<string, string> = {}) => ({
    status: 200,
    contentType: "application/json",
    headers,
    body: JSON.stringify(body),
  });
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
    if (url.includes("/rest/v1/user_roles")) return route.fulfill(json([{ role: "c_level" }]));
    if (url.includes("/rest/v1/profiles")) return route.fulfill(json({ active: true }));
    if (url.includes("/rest/v1/crm_empresa_members"))
      return route.fulfill(json([{ role: "c_level", crm_empresas: EMPRESA }]));
    if (url.includes("/rest/v1/rpc/eva_list_available_empresas"))
      return route.fulfill(json([{ ...EMPRESA, role: "c_level" }]));
    if (url.includes("/rest/v1/rpc/eva_my_runtime_context"))
      return route.fulfill(
        json({
          userId: USER_ID,
          empresaId: EMPRESA.id,
          roles: ["c_level"],
          positionKeys: [],
          capabilities: ["*"],
          businessUnitIds: [],
          primaryBusinessUnitId: null,
          featureFlags,
          ownerCLevel: true,
          degraded: false,
        }),
      );
    if (url.includes("/rest/v1/rpc/eva_my_operations"))
      return route.fulfill(json([{ empresa_id: EMPRESA.id, role: "c_level" }]));
    const rpc = /\/rest\/v1\/rpc\/([a-z0-9_]+)/.exec(url);
    if (rpc && rpc[1] in RPC_FIXTURES) return route.fulfill(json(RPC_FIXTURES[rpc[1]]));
    const table = TABLE_FIXTURES.find((fixture) => url.includes(fixture.match));
    if (table) {
      const headers: Record<string, string> = table.range ? { "content-range": table.range } : {};
      return route.fulfill(json(table.rows, headers));
    }
    if (url.includes("/rest/v1/") || url.includes("/functions/v1/")) return route.fulfill(json([]));
    return route.abort();
  });
}
