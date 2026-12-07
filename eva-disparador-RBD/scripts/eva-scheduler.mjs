import { readFile, rename, writeFile } from "node:fs/promises";

// ── Sentry (desligado por padrão) ─────────────────────────────────────────────────────────────
// Este arquivo roda sozinho na imagem (sem node_modules nem imports locais), por isso o envio é
// um envelope mínimo por fetch. Só liga com SENTRY_DSN E a flag global `eva.observability_sentry`
// (RPC pública `eva_observability_sentry_enabled`, cache de 5 min, erro = desligado). Sem DSN
// nenhuma chamada é feita. Nunca envia mensagem de erro, URL, cabeçalho ou corpo: só job e tipo.
const SENTRY_FLAG_TTL_MS = 5 * 60_000;
let sentryFlag = { value: false, at: 0 };

function parseSentryDsn(raw) {
  try {
    const url = new URL(String(raw ?? "").trim());
    const projectId = url.pathname.split("/").filter(Boolean).pop();
    if (!url.username || !projectId) return null;
    return { key: url.username, origin: `${url.protocol}//${url.host}`, projectId };
  } catch {
    return null;
  }
}

async function sentryEnabled() {
  if (Date.now() - sentryFlag.at < SENTRY_FLAG_TTL_MS) return sentryFlag.value;
  let value = false;
  try {
    const base = process.env.SUPABASE_URL?.replace(/\/+$/, "");
    const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
    if (base && key) {
      const response = await fetch(`${base}/rest/v1/rpc/eva_observability_sentry_enabled`, {
        method: "POST",
        headers: {
          apikey: key,
          Authorization: `Bearer ${key}`,
          "Content-Type": "application/json",
        },
        body: "{}",
        signal: AbortSignal.timeout(2_000),
      });
      value = response.ok && (await response.json()) === true;
    }
  } catch {
    value = false;
  }
  sentryFlag = { value, at: Date.now() };
  return value;
}

async function captureSchedulerError(message, tags = {}) {
  try {
    const dsn = parseSentryDsn(process.env.SENTRY_DSN);
    if (!dsn || !(await sentryEnabled())) return;
    const eventId = crypto.randomUUID().replaceAll("-", "");
    const safeTags = Object.fromEntries(
      Object.entries({ runtime: "scheduler", ...tags }).map(([k, v]) => [
        k,
        String(v).slice(0, 80),
      ]),
    );
    const event = {
      event_id: eventId,
      timestamp: Date.now() / 1000,
      platform: "javascript",
      level: "error",
      release: process.env.EVA_RELEASE_SHA || process.env.GIT_SHA || "unknown",
      environment: process.env.SENTRY_ENVIRONMENT || "production",
      tags: safeTags,
      fingerprint: ["scheduler", String(tags.job ?? ""), String(tags.error_type ?? "")],
      exception: { values: [{ type: String(tags.error_type ?? "Error"), value: message }] },
      sdk: { name: "eva.sentry-lite", version: "1.0.0" },
    };
    const body = [
      JSON.stringify({ event_id: eventId, sent_at: new Date().toISOString() }),
      JSON.stringify({ type: "event" }),
      JSON.stringify(event),
    ].join("\n");
    const response = await fetch(
      `${dsn.origin}/api/${dsn.projectId}/envelope/?sentry_key=${dsn.key}&sentry_version=7`,
      {
        method: "POST",
        headers: { "Content-Type": "application/x-sentry-envelope" },
        body,
        signal: AbortSignal.timeout(3_000),
      },
    );
    await response.body?.cancel();
  } catch {
    /* observabilidade nunca muda o agendador */
  }
}

const DEFAULT_INTERVAL_MS = 5_000;
const DEFAULT_RETENTION_INTERVAL_MS = 24 * 60 * 60 * 1_000;
const DEFAULT_BLAST_INTERVAL_MS = 60_000;
const DEFAULT_FOLLOWUP_INTERVAL_MS = 5 * 60_000;
const DEFAULT_REMINDER_INTERVAL_MS = 5 * 60_000;
const DEFAULT_EMAIL_INTERVAL_MS = 15_000;
// Fila durável de voz: o webhook já entrega o áudio na hora; o agendador só retoma o
// que falhou. 30 s basta e poupa ~14 mil invocações de Edge por dia.
const DEFAULT_VOICE_INTERVAL_MS = 30_000;
const DEFAULT_EVENT_INBOX_INTERVAL_MS = 15_000;
const DEFAULT_NFSE_INTERVAL_MS = 30_000;
const DEFAULT_SALVY_RECONNECT_INTERVAL_MS = 60_000;
const DEFAULT_SALVY_INVENTORY_INTERVAL_MS = 15 * 60_000;
const DEFAULT_ASAAS_INBOX_INTERVAL_MS = 60_000;
const DEFAULT_PEDIDOS_LOGISTICS_SWEEP_INTERVAL_MS = 60_000;
// MobiPedidos: o sweep chama a Freemobi (envia, cancela, avisa "pronto") e por isso fica na Edge
// pedidos-logistics, não em SQL. Usa o próprio segredo no cabeçalho x-sweep-secret.
const PEDIDOS_LOGISTICS_SWEEP_JOB = "pedidos-logistics/sweep";
const DEFAULT_PEDIDOS_WHATSAPP_NOTIFY_INTERVAL_MS = 60_000;
// MobiPedidos: fila de avisos de pedido por WhatsApp + purge (Edge com requireInternalOrServiceRoleRequest).
const PEDIDOS_WHATSAPP_NOTIFY_JOB = "pedidos-whatsapp-notify-worker";
const DEFAULT_CLINIC_LSX_IMPORT_INTERVAL_MS = 5 * 60_000;
const DEFAULT_CLINIC_LSX_PROFILE_MIRROR_INTERVAL_MS = 60_000;
// LSX -> EVA: cadastro confirmado do paciente depois da consulta de degustação (F51-L).
const DEFAULT_CLINIC_LSX_CADASTRO_PULL_INTERVAL_MS = 60_000;
const DEFAULT_SYSTEM_HEALTH_ALERT_INTERVAL_MS = 5 * 60_000;
const DEFAULT_FINANCE_OVERDUE_INTERVAL_MS = 60 * 60_000;
const DEFAULT_META_ADS_SYNC_INTERVAL_MS = 24 * 60 * 60_000;
const DEFAULT_INFRA_BILLING_SYNC_INTERVAL_MS = 24 * 60 * 60_000;
const DEFAULT_GOOGLE_ADS_SYNC_INTERVAL_MS = 24 * 60 * 60_000;
const DEFAULT_PEDIDOS_GOOGLE_BUSINESS_INTERVAL_MS = 6 * 60 * 60_000;
const DEFAULT_CLINIC_DEGUSTACAO_INTERVAL_MS = 5 * 60_000;
const DEFAULT_ADS_CONVERSIONS_INTERVAL_MS = 5 * 60_000;
const DEFAULT_OPS_TELEMETRY_RETENTION_INTERVAL_MS = 6 * 60 * 60_000;
const DEFAULT_CONVERSATION_OUTCOMES_INTERVAL_MS = 15 * 60_000;
const DEFAULT_CONVERSATION_INSIGHTS_INTERVAL_MS = 7 * 24 * 60 * 60_000;
const DEFAULT_POSTCONSULT_INTERVAL_MS = 10 * 60_000;
// Motor do Flow (Fluxos e Agentes, W1): a cada 5 min; a flag eva.fluxos_execucao do banco decide por empresa.
const DEFAULT_FLOW_ENGINE_INTERVAL_MS = 5 * 60_000;
const DEFAULT_SUPERVISOR_INTERVAL_MS = 60 * 60_000;
const DEFAULT_PORTAL_HANDOFF_ABANDONO_INTERVAL_MS = 5 * 60_000;
// LGPD (auditoria M9): reavalia de hora em hora os pedidos de exclusão do titular.
const DEFAULT_PATIENT_ERASURE_INTERVAL_MS = 60 * 60_000;
const DEFAULT_SUPERVISOR_RESUMO_INTERVAL_MS = 24 * 60 * 60_000;
const DEFAULT_FINANCE_DAILY_RECONCILIATION_INTERVAL_MS = 60 * 60_000;
const DEFAULT_BILLING_NONPAYMENT_INTERVAL_MS = 60 * 60_000;
// Trem 47: avisos transacionais do WhatsApp (F7) a cada 2 min e redistribuição de leads da franquia (F8)
// a cada 1 min. Os dois nascem desligados (gate do ambiente + flag do banco).
const DEFAULT_WHATSAPP_AVISOS_INTERVAL_MS = 2 * 60_000;
const DEFAULT_FRANQUIA_REDISTRIBUIR_INTERVAL_MS = 60_000;
// Faturas pós-pagas (PR #618): o banco emite uma vez por dia de São Paulo; de hora em hora só
// tenta de novo um dia que falhou.
const DEFAULT_POSTPAID_INVOICE_ISSUE_INTERVAL_MS = 60 * 60_000;
// Prazo por etapa do funil (F4): confere a cada 15 min os leads com prazo estourado.
const DEFAULT_FUNNEL_DEADLINES_INTERVAL_MS = 15 * 60_000;
// Trem 47 (F10): recusa de cartão do paciente (5 min) e fechamento automático do mês (de hora em hora;
// o banco só fecha o mês anterior uma vez por empresa, então rodar várias vezes por dia não repete nada).
const DEFAULT_CARD_REFUSAL_INTERVAL_MS = 5 * 60_000;
// Perfil vivo do lead (F4b): a IA lê a fila de mensagens novas, uma chamada por lead; a cada 1 min.
const DEFAULT_LEAD_PROFILE_WORKER_INTERVAL_MS = 60_000;
const DEFAULT_MONTH_CLOSE_AUTO_INTERVAL_MS = 60 * 60_000;
const DEFAULT_PAYABLES_ALERTS_INTERVAL_MS = 60 * 60_000;
const DEFAULT_CHANNEL_HEALTH_INTERVAL_MS = 5 * 60_000;
const DEFAULT_AGENT_JOB_EXHAUSTED_INTERVAL_MS = 60_000;
const DEFAULT_CONVERSATION_AUTO_RETURN_INTERVAL_MS = 300_000;
const DEFAULT_CHANNEL_HEALTH_NOTIFY_INTERVAL_MS = 300_000;
const DEFAULT_AI_COST_CAP_INTERVAL_MS = 900_000;
const DEFAULT_REPLY_SCOPE_EXPIRY_INTERVAL_MS = 900_000;
const MIN_INTERVAL_MS = 5_000;
const MIN_RETENTION_INTERVAL_MS = 6 * 60 * 60 * 1_000;
const MIN_OPERATIONAL_INTERVAL_MS = 60_000;
// Campaign dispatch may poll faster than the other operational jobs: each poll
// sends at most one message per running campaign, paced by the chips.
const MIN_BLAST_INTERVAL_MS = 15_000;
const DEFAULT_REQUEST_TIMEOUT_MS = 60_000;
const MIN_REQUEST_TIMEOUT_MS = 30_000;
const DEFAULT_STATE_FILE = "/tmp/eva-scheduler-state.json";
// These Functions call requireInternalRequest, which accepts only
// x-eva-internal-secret (checked by verify_internal_request_secret_for_service).
// The scheduler secret and the service-role bearer are not enough for them.
const INTERNAL_SECRET_JOBS = Object.freeze([
  "appointment-reminders-cron",
  "data-retention-worker",
  "email-delivery-worker",
  "eva-conversation-insights",
  "eva-event-inbox-worker",
  "eva-postconsult-engine",
  "eva-flow-engine",
  "eva-whatsapp-avisos",
  "eva-lead-profile-worker",
  "eva-supervisor-resumo",
  "eva-nfse-worker",
  "eva-meta-ads",
  "eva-google-ads-sync",
  "eva-system-health-alert",
  "followup-cron",
  "followup-engine",
  "pedidos-whatsapp-notify-worker",
  "report-delivery-worker",
]);
// Jobs that are a database RPC (PostgREST, service_role) instead of an Edge
// Function. The RPC checks auth.role() itself.
const RPC_JOBS = Object.freeze({
  // Campanhas por cidade (migration 20261115900000): retoma o play adiado quando a janela abre,
  // pausa/retoma o lote pelas regras do dono e gera o lote seguinte. Antes só o planner do
  // eva-queue chamava, e ele não roda na VPS: o play fora da janela ficava adiado para sempre.
  // Anda junto do blast-processor (WHATSAPP_CAMPAIGNS_ENABLED); a flag
  // eva.campanhas_lotes_sequencia decide por empresa e o play do dono C-Level continua exigido.
  "eva-campanhas-lotes-advance": {
    rpc: "eva_campanhas_lotes_advance",
    body: { p_limit: 50 },
  },
  // FIN-12: marks due pending installments as overdue; the database flag
  // eva.finance_overdue_marking (default off) decides per company.
  "eva-finance-overdue-installments": {
    rpc: "eva_finance_mark_overdue_installments",
    body: { p_limit: 500 },
  },
  // Degustação (20261026210000): activates pending trials, records the used
  // consultation and ends expired ones (trial.ended for the CRM).
  "eva-clinic-degustacao-tick": {
    rpc: "eva_clinic_degustacao_tick",
    body: { p_limit: 100 },
  },
  // Resultado da conversa (noite N3): rede de segurança do sync em lote; a flag
  // eva.conversation_outcomes_events (padrão OFF) decide.
  "eva-conversation-outcomes-tick": {
    rpc: "eva_conversation_outcomes_tick",
    body: { p_limit: 500 },
  },
  // Retenção da telemetria técnica (migration 20261026740000): apaga em lote o que passou de
  // 30 dias; o flag eva.ops_telemetry_retention (padrão OFF) decide.
  "eva-ops-telemetry-retention": {
    rpc: "eva_ops_telemetry_retention_tick",
    body: { p_limit: 500 },
  },
  // Conciliação Asaas × contratos × LSX (migrations 20261027190000 e 20261028280000): refaz o
  // relatório do dia DE HORA EM HORA por empresa e só abre, atualiza ou fecha alertas quando algo
  // muda (sem alerta repetido). Só leitura: não chama Asaas, LSX nem WhatsApp. O flag
  // eva.finance_daily_reconciliation (padrão OFF) decide por empresa.
  "eva-finance-daily-reconciliation": {
    rpc: "eva_finance_daily_reconciliation_tick",
    body: { p_limit: 20 },
  },
  // Supervisor do Flow (migration 20261029450000): de hora em hora confere o Flow inteiro com regras em
  // SQL (sem IA), inclui a conciliação, abre alerta só quando algo é novo ou mudou e, atrás de
  // eva.supervisor_autocorrecao, corrige os casos seguros. O flag eva.supervisor_checagens (padrão OFF) decide por empresa.
  // Abandono da passagem site -> portal (migration 20261031160000): gera registration.handoff_expired
  // para passagem vencida sem cadastro. Não envia nada; flag eva.portal_handoff_abandono (padrão OFF).
  "eva-portal-handoff-abandono": {
    rpc: "eva_portal_handoff_abandono_tick",
    body: { p_limit: 100 },
  },
  // LGPD, pedido do titular (auditoria M9, migration 20261106140000): reavalia os pedidos de
  // exclusão da conta do paciente que ainda estão abertos (trava legal, cobrança em aberto).
  // Cobrança e cancelamento só andam com a flag eva.patient_erasure_auto do banco (padrão OFF).
  "eva-patient-erasure-tick": {
    rpc: "eva_patient_erasure_tick",
    body: { p_limit: 50 },
  },
  "eva-supervisor-tick": {
    rpc: "eva_supervisor_tick",
    body: { p_limit: 20 },
  },
  // Cobrança por falta de pagamento (migration 20261031210000): de hora em hora suspende e cancela
  // o plano do paciente vencido além do prazo da empresa (padrão 3/15/30 dias). Idempotente. Não
  // chama o Asaas (o cancelamento da assinatura vai para a fila do asaas-payment-inbox-worker) nem
  // envia mensagem. O flag eva.cobranca_cancelamento_automatico (padrão OFF) decide por empresa.
  "eva-billing-nonpayment-tick": {
    rpc: "eva_billing_nonpayment_tick",
    body: { p_limit: 20 },
  },
  // Franquia (F8, migration 20261031235930): a cada minuto repassa o lead que o vendedor não pegou no
  // prazo para o próximo da fila e avisa o supervisor. Só mexe em atribuição e aviso interno; o envio
  // do aviso por WhatsApp é do eva-whatsapp-avisos. Flags eva.franquia_* do banco (padrão OFF).
  "eva-franquia-redistribuir": {
    rpc: "eva_franquia_redistribuir_tick",
    body: { p_limite: 50 },
  },
  // Faturas pós-pagas (PR #618, Trem 47): só grava a fatura no banco (sem cobrança, sem provedor);
  // o PIX de cada fatura segue atrás da licença do checkout. O asaas-payment-inbox-worker também
  // chama esta RPC; os dois convivem (o banco emite uma vez por dia).
  "postpaid-invoice-issue": {
    rpc: "eva_finance_postpaid_invoices_issue_daily",
    body: {},
  },
  // Prazo por etapa do funil (F4, migration 20261031233100): registra o evento dos leads que passaram do
  // prazo da etapa. A RPC é por empresa; o MVP roda só na MobiMedical (mesmo escopo do worker do Asaas).
  // Só grava evento interno (sem mensagem). Flag eva.funnel_stage_deadline (padrão OFF) decide por empresa.
  "eva-funnel-deadlines": {
    rpc: "eva_funnel_deadlines_check",
    body: { p_empresa_id: "8669ed16-61bf-41e1-a95a-35d27ea2972e", p_limit: 500 },
  },
  // F10 (20261031236000): trata a recusa do cartão do paciente (avisa e abre o caminho de novo pagamento).
  // Flag da F10 no banco (padrão OFF) decide por empresa.
  "eva-patient-card-refusal": {
    rpc: "eva_patient_card_refusal_tick",
    body: { p_limit: 100 },
  },
  // F10 (20261031236200): fecha o mês anterior das empresas com eva.finance_month_close_auto ligada.
  // p_at fica no padrão (now()). Idempotente: empresa com o mês já fechado é ignorada.
  "eva-finance-month-close-auto": {
    rpc: "eva_finance_month_close_auto_tick",
    body: { p_limit: 50 },
  },
  // F3 (20261110390000): avisa conta a pagar vencida ou vencendo em 3 dias (payables e parcelas de
  // divida) pelo alerta da Diretoria. So leitura mais alerta interno; nao envia WhatsApp nem e-mail.
  // A flag eva.finance_payables_alerts (padrao OFF) decide por empresa.
  "eva-finance-payables-alerts": {
    rpc: "eva_finance_payables_alerts_tick",
    body: { p_limit: 50 },
  },
  // Saúde dos canais (20261110790000): compara o estado de cada canal com a janela esperada e grava
  // ok/atenção/caído por empresa. Só leitura dos canais, sem chamada externa. Nasce desligado
  // (EVA_CHANNEL_HEALTH_ENABLED) e a flag eva.observability_channel_health também decide por empresa.
  "eva-channel-health": {
    rpc: "eva_channel_health_tick",
    body: { p_limit: 50 },
  },
  // Trem Vendas MVP F2 (20261120500000). Job do agente com 5 tentativas esgotadas (claim_agent_message_jobs só pega attempt_count < 5): passa a conversa para humano e avisa o C-level. Nasce desligado (EVA_AGENT_JOB_EXHAUSTED_ENABLED).
  "eva-agent-job-exhausted": {
    rpc: "eva_agent_job_exhausted_tick",
    body: { p_limit: 50 },
  },
  // Trem Vendas MVP F2 (20261120500000). Conversa pausada por humano volta para a IA após N horas sem resposta humana (config da flag eva.conversa_volta_ia). Nasce desligado (EVA_CONVERSATION_AUTO_RETURN_ENABLED).
  "eva-conversation-auto-return": {
    rpc: "eva_conversation_auto_return_tick",
    body: { p_limit: 50 },
  },
  // Trem Vendas MVP F2 (20261120500000). Consome notify_requested do channel health e enfileira o aviso do C-level (flag eva.observability_channel_health_notify). Nasce desligado (EVA_CHANNEL_HEALTH_NOTIFY_ENABLED).
  "eva-channel-health-notify": {
    rpc: "eva_channel_health_notify_tick",
    body: { p_limit: 50 },
  },
  // Trem Vendas MVP F2 (20261120500000). Teto diário de custo da IA: só avisa o C-level, uma vez por dia por empresa; não corta a IA. Nasce desligado (EVA_AI_COST_CAP_ENABLED).
  "eva-ai-cost-cap": {
    rpc: "eva_ai_cost_cap_tick",
    body: { p_limit: 50 },
  },
  // Trem Vendas MVP G2 (20261120800000). Escopo de resposta da IA em campanha vencendo, perto de esgotar ou ausente: avisa o C-level, uma vez por escopo e motivo (flag eva.alerta_escopo_resposta). Nasce desligado (EVA_REPLY_SCOPE_EXPIRY_ENABLED).
  "eva-reply-scope-expiry": {
    rpc: "eva_reply_scope_expiry_tick",
    body: { p_limit: 50 },
  },
});
const MOBIMEDICAL_ASAAS_INBOX_SCOPE = {
  empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
  productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
};

function validateAsaasInboxWorkerScopedAuthorization(rawAuthorization) {
  if (rawAuthorization === undefined) return false;
  const variableName = "EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION";
  const deny = () => new Error(`${variableName} deve ser válida e restrita à MobiMedical`);
  if (Buffer.byteLength(rawAuthorization, "utf8") > 4_096) throw deny();

  let value;
  try {
    value = JSON.parse(rawAuthorization);
  } catch {
    throw deny();
  }
  if (!value || typeof value !== "object" || Array.isArray(value)) throw deny();

  const expectedKeys = ["accountRef", "empresaId", "enabled", "productId"];
  if (
    Object.keys(value).length !== expectedKeys.length ||
    !expectedKeys.every((key) => Object.hasOwn(value, key)) ||
    value.enabled !== true ||
    value.empresaId !== MOBIMEDICAL_ASAAS_INBOX_SCOPE.empresaId ||
    value.productId !== MOBIMEDICAL_ASAAS_INBOX_SCOPE.productId ||
    typeof value.accountRef !== "string" ||
    value.accountRef.length === 0 ||
    value.accountRef.length > 255 ||
    /\s|\p{Cc}/u.test(value.accountRef)
  ) {
    throw deny();
  }
  return true;
}

// Valores de intervalo inválidos (texto, zero, negativo) caíam em NaN e o job nunca
// mais rodava, ou o laço do agendador virava um loop sem pausa. Agora volta ao padrão
// e avisa no log de partida.
const avisosDeConfiguracao = [];

function readIntervalMs(env, name, fallbackMs, minMs) {
  const raw = env[name];
  if (raw === undefined || raw === "") return Math.max(minMs, fallbackMs);
  const parsed = Number(raw);
  if (!Number.isFinite(parsed) || parsed <= 0) {
    avisosDeConfiguracao.push(name);
    return Math.max(minMs, fallbackMs);
  }
  return Math.max(minMs, parsed);
}

/** URL do heartbeat externo; só aceita http(s). Vazio/inválido desliga o recurso. */
function readHeartbeatUrl(raw) {
  const value = typeof raw === "string" ? raw.trim() : "";
  if (!value) return null;
  try {
    const url = new URL(value);
    if (url.protocol === "http:" || url.protocol === "https:") return url.toString();
  } catch {
    // cai no aviso abaixo
  }
  avisosDeConfiguracao.push("EVA_SCHEDULER_HEARTBEAT_URL");
  return null;
}

function getStateFilePath() {
  return process.env.EVA_SCHEDULER_STATE_FILE || DEFAULT_STATE_FILE;
}

function atomicWriteFile(path, contents) {
  const tempPath = `${path}.${process.pid}.tmp`;
  return writeFile(tempPath, contents, "utf8").then(() => rename(tempPath, path));
}

function getSchedulerConfig(env = process.env) {
  const supabaseUrl = env.SUPABASE_URL?.replace(/\/+$/, "");
  const serviceRoleKey = env.SUPABASE_SERVICE_ROLE_KEY;
  const schedulerSharedSecret = env.EVA_SCHEDULER_SHARED_SECRET;
  const internalRequestSecret = env.EVA_INTERNAL_REQUEST_SECRET?.trim() || undefined;
  const intervalMs = readIntervalMs(
    env,
    "EVA_SCHEDULER_INTERVAL_MS",
    DEFAULT_INTERVAL_MS,
    MIN_INTERVAL_MS,
  );
  // EVA_DATA_RETENTION_INTERVAL_MS é só a FREQUÊNCIA da rotina (24 h), não o prazo. O prazo de
  // guarda de clientes e leads (5 anos) está no banco: refresh_retention_candidates_for_service
  // e private.eva_signup_lead_retained (migration 20261028260000).
  const retentionEnabled = env.EVA_DATA_RETENTION_ENABLED === "true";
  const retentionIntervalMs = readIntervalMs(
    env,
    "EVA_DATA_RETENTION_INTERVAL_MS",
    DEFAULT_RETENTION_INTERVAL_MS,
    MIN_RETENTION_INTERVAL_MS,
  );
  const outboundEnabled = env.OUTBOUND_MESSAGES_ENABLED === "true";
  // Campaign dispatch is a separately governed effect. It requires its own
  // explicit scheduler flag; the processor still enforces the persisted
  // company/campaign/destination allowlists and single-attempt reservation.
  // Keep follow-ups and reminders behind OUTBOUND_MESSAGES_ENABLED so a
  // narrow campaign canary never revives unrelated automatic sends.
  const whatsappCampaignsEnabled = env.WHATSAPP_CAMPAIGNS_ENABLED === "true";
  // Recibos de campanhas antigas continuam sendo conferidos sem habilitar novos envios.
  const officialReconciliationEnabled = env.WHATSAPP_OFFICIAL_RECONCILIATION_ENABLED === "true";
  const agentRepliesEnabled = env.AGENT_REPLIES_ENABLED === "true";
  const emailOutboundEnabled = env.EMAIL_OUTBOUND_ENABLED === "true";
  // Inventory discovery is read-only at the provider boundary. It remains a
  // separate flag so enabling Salvy acquisition/reconnect can never implicitly
  // enable provider writes.
  const salvyInventorySyncEnabled = env.SALVY_INVENTORY_SYNC_ENABLED === "true";
  const salvyAutomaticReconnectEnabled = env.SALVY_AUTOMATIC_RECONNECT_ENABLED === "true";
  // Yatta Aquecimento via Automind: the sweep only TAKES chips out of Automind
  // (budget switched off, chip retired, days done). Enrolling is always an owner
  // click. The internal chip-to-chip engine (warmup-engine) is retired and has
  // no job here any more.
  // AUTOMIND_WARMUP_OBSERVED_SWEEP_ENABLED: roda o mesmo job só para o aquecimento observado
  // (prazo de 2 h da revisão, retenção de 15 dias, fila do LLM), sem chamar o Automind.
  const automindWarmupEnabled =
    env.AUTOMIND_WARMUP_ENABLED === "true" || env.AUTOMIND_WARMUP_OBSERVED_SWEEP_ENABLED === "true";
  const automindWarmupIntervalMs = readIntervalMs(
    env,
    "AUTOMIND_WARMUP_SWEEP_INTERVAL_MS",
    900_000,
    60_000,
  );
  // Financial posting stays opt-in even on a running scheduler. The same
  // secret is sent as x-eva-internal-secret and verified by the Function.
  const asaasInboxWorkerEnabled = env.EVA_ASAAS_INBOX_WORKER_ENABLED === "true";
  const asaasInboxWorkerSecret = env.EVA_ASAAS_INBOX_WORKER_SECRET;
  const asaasInboxWorkerScopedAuthorizationConfigured = validateAsaasInboxWorkerScopedAuthorization(
    env.EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION,
  );
  // Caixa de eventos única (MobiPedidos, contas Asaas de cliente). Este gate só chama
  // a Function; cada efeito tem a própria flag dentro dela, todas desligadas por padrão.
  const eventInboxWorkerEnabled = env.EVA_EVENT_INBOX_WORKER_ENABLED === "true";
  // NFS-e pela BrasilNFe: desligado por padrão. Mesmo ligado aqui, a Function só age com o
  // segredo BRASILNFE_TOKEN e a flag eva.nfse_emission do banco.
  const nfseWorkerEnabled = env.EVA_NFSE_WORKER_ENABLED === "true";
  // Desligado por padrão; precisa de PEDIDOS_LOGISTICS_SWEEP_SECRET (o mesmo valor da Edge) e das flags
  // de entrega da loja no banco.
  const pedidosLogisticsSweepEnabled = env.EVA_PEDIDOS_LOGISTICS_SWEEP_ENABLED === "true";
  // Desligado por padrão; a Edge ainda depende de EVA_PEDIDOS_WHATSAPP_ENABLED e das barreiras de envio.
  const pedidosWhatsappNotifyEnabled = env.EVA_SCHEDULER_PEDIDOS_WHATSAPP_ENABLED === "true";
  const pedidosLogisticsSweepSecret = env.PEDIDOS_LOGISTICS_SWEEP_SECRET?.trim() || undefined;
  // Owner health alert: off by default. Even when this job runs, the Function
  // sends nothing until the database flag eva.system_health_alerts and the
  // whatsapp/email external effect are both on.
  const systemHealthAlertEnabled = env.EVA_SYSTEM_HEALTH_ALERT_ENABLED === "true";
  const systemHealthAlertIntervalMs = readIntervalMs(
    env,
    "EVA_SYSTEM_HEALTH_ALERT_INTERVAL_MS",
    DEFAULT_SYSTEM_HEALTH_ALERT_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // First-access OTP processing has two independent gates.  This scheduler
  // gate only authorizes the bounded, internal worker invocation; the Edge
  // Function keeps the actual WhatsApp delivery gate default-off as well.
  // Therefore enabling the scheduler alone remains a safe, observable no-op.
  const patientFirstAccessOtpWorkerEnabled =
    env.EVA_PATIENT_FIRST_ACCESS_OTP_WORKER_ENABLED === "true";
  // LSX -> EVA patient import. This gate only invokes the worker; the Function keeps
  // its own EVA_CLINIC_LSX_IMPORT_ENABLED (default off) and dry_run default, and it
  // only ever reads LSX (GET filter-patients).
  const clinicLsxImportWorkerEnabled = env.EVA_CLINIC_LSX_IMPORT_WORKER_ENABLED === "true";
  const clinicLsxImportWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_CLINIC_LSX_IMPORT_WORKER_INTERVAL_MS",
    DEFAULT_CLINIC_LSX_IMPORT_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // EVA -> LSX patient profile mirror. This gate only invokes the worker; the database flag
  // eva.clinic_lsx_phone_mirror (default off) decides whether any job is claimed.
  const clinicLsxProfileMirrorWorkerEnabled =
    env.EVA_CLINIC_LSX_PROFILE_MIRROR_WORKER_ENABLED === "true";
  const clinicLsxProfileMirrorWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_CLINIC_LSX_PROFILE_MIRROR_WORKER_INTERVAL_MS",
    DEFAULT_CLINIC_LSX_PROFILE_MIRROR_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // LSX -> EVA registration pull after the free consultation (read-only in LSX). This gate only
  // invokes the worker; the database flag eva.lsx_cadastro_pos_consulta (default off) decides
  // whether any job is queued or claimed.
  const clinicLsxCadastroPullWorkerEnabled =
    env.EVA_CLINIC_LSX_CADASTRO_PULL_WORKER_ENABLED === "true";
  const clinicLsxCadastroPullWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_CLINIC_LSX_CADASTRO_PULL_WORKER_INTERVAL_MS",
    DEFAULT_CLINIC_LSX_CADASTRO_PULL_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const voiceIntervalMs = readIntervalMs(
    env,
    "EVA_VOICE_WORKER_INTERVAL_MS",
    DEFAULT_VOICE_INTERVAL_MS,
    MIN_INTERVAL_MS,
  );
  const eventInboxIntervalMs = readIntervalMs(
    env,
    "EVA_EVENT_INBOX_WORKER_INTERVAL_MS",
    DEFAULT_EVENT_INBOX_INTERVAL_MS,
    MIN_INTERVAL_MS,
  );
  const nfseIntervalMs = readIntervalMs(
    env,
    "EVA_NFSE_WORKER_INTERVAL_MS",
    DEFAULT_NFSE_INTERVAL_MS,
    MIN_INTERVAL_MS,
  );
  const salvyReconnectIntervalMs = readIntervalMs(
    env,
    "SALVY_RECONNECT_INTERVAL_MS",
    DEFAULT_SALVY_RECONNECT_INTERVAL_MS,
    MIN_INTERVAL_MS,
  );
  // Overdue installments (FIN-12). This gate only calls the RPC; the database
  // flag eva.finance_overdue_marking (default off) decides per company.
  const financeOverdueWorkerEnabled = env.EVA_FINANCE_OVERDUE_WORKER_ENABLED === "true";
  const financeOverdueWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_FINANCE_OVERDUE_WORKER_INTERVAL_MS",
    DEFAULT_FINANCE_OVERDUE_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Leitura diária da Meta (campanhas do Facebook/Instagram). Este gate só chama a
  // Function; a flag eva.meta_ads (padrão OFF) decide por empresa.
  const metaAdsSyncEnabled = env.EVA_META_ADS_SYNC_ENABLED === "true";
  const metaAdsSyncIntervalMs = readIntervalMs(
    env,
    "EVA_META_ADS_SYNC_INTERVAL_MS",
    DEFAULT_META_ADS_SYNC_INTERVAL_MS,
    60 * 60_000,
  );
  // Leitura diária do custo de GitHub, Supabase e Contabo (contas a pagar). Este gate só chama a
  // Function infra-billing-sync; a flag eva.infra_billing_sync (padrão OFF) decide por empresa.
  const infraBillingSyncEnabled = env.EVA_INFRA_BILLING_SYNC_ENABLED === "true";
  const infraBillingSyncIntervalMs = readIntervalMs(
    env,
    "EVA_INFRA_BILLING_SYNC_INTERVAL_MS",
    DEFAULT_INFRA_BILLING_SYNC_INTERVAL_MS,
    60 * 60_000,
  );
  // Leitura diária do Google Ads. Este gate só chama a Function; as flags
  // eva.google_ads_sync e eva.google_ads_controls (padrão OFF) decidem por empresa.
  const googleAdsSyncEnabled = env.EVA_GOOGLE_ADS_SYNC_ENABLED === "true";
  const googleAdsSyncIntervalMs = Math.max(
    60 * 60_000,
    Number(env.EVA_GOOGLE_ADS_SYNC_INTERVAL_MS || DEFAULT_GOOGLE_ADS_SYNC_INTERVAL_MS),
  );
  // MobiPedidos x Google Business (horário, feriado, links, avaliações e respostas). Este gate só chama a
  // Function pedidos-google-business; a flag mobipedidos.google_business (padrão OFF) e a loja decidem.
  const pedidosGoogleBusinessEnabled = env.EVA_PEDIDOS_GOOGLE_BUSINESS_SYNC_ENABLED === "true";
  const pedidosGoogleBusinessIntervalMs = readIntervalMs(
    env,
    "EVA_PEDIDOS_GOOGLE_BUSINESS_SYNC_INTERVAL_MS",
    DEFAULT_PEDIDOS_GOOGLE_BUSINESS_INTERVAL_MS,
    60 * 60_000,
  );
  // Degustação: only calls the RPC; nothing exists to end while eva.clinic_trial is off.
  const clinicDegustacaoWorkerEnabled = env.EVA_CLINIC_DEGUSTACAO_WORKER_ENABLED === "true";
  const clinicDegustacaoWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_CLINIC_DEGUSTACAO_WORKER_INTERVAL_MS",
    DEFAULT_CLINIC_DEGUSTACAO_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Conversions back to Meta CAPI / Google Ads. This gate only invokes the worker; the
  // database flag eva.ads_conversions (default off) decides per company, and each destination
  // also needs its own env credentials on the Edge Function.
  const adsConversionsWorkerEnabled = env.EVA_ADS_CONVERSIONS_WORKER_ENABLED === "true";
  const adsConversionsWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_ADS_CONVERSIONS_WORKER_INTERVAL_MS",
    DEFAULT_ADS_CONVERSIONS_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Telemetry retention: this gate only calls the RPC; the database flag
  // eva.ops_telemetry_retention (default off) decides whether anything is deleted.
  const opsTelemetryRetentionWorkerEnabled =
    env.EVA_OPS_TELEMETRY_RETENTION_WORKER_ENABLED === "true";
  const opsTelemetryRetentionWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_OPS_TELEMETRY_RETENTION_WORKER_INTERVAL_MS",
    DEFAULT_OPS_TELEMETRY_RETENTION_INTERVAL_MS,
    60 * 60_000,
  );
  // Noite N3: cada job só chama o banco/Edge; as flags do banco (eva.conversation_outcomes_events,
  // eva.conversation_insights, eva.satisfaction_survey, eva.referral_request) decidem o que acontece.
  const conversationOutcomesWorkerEnabled = env.EVA_CONVERSATION_OUTCOMES_WORKER_ENABLED === "true";
  const conversationOutcomesWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_CONVERSATION_OUTCOMES_WORKER_INTERVAL_MS",
    DEFAULT_CONVERSATION_OUTCOMES_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const conversationInsightsWorkerEnabled = env.EVA_CONVERSATION_INSIGHTS_WORKER_ENABLED === "true";
  const conversationInsightsWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_CONVERSATION_INSIGHTS_WORKER_INTERVAL_MS",
    DEFAULT_CONVERSATION_INSIGHTS_INTERVAL_MS,
    60 * 60_000,
  );
  // Motor do Flow: nasce desligado (e precisa de OUTBOUND_MESSAGES_ENABLED).
  const flowEngineEnabled = env.EVA_FLOW_ENGINE_ENABLED === "true";
  const flowEngineIntervalMs = readIntervalMs(
    env,
    "EVA_FLOW_ENGINE_INTERVAL_MS",
    DEFAULT_FLOW_ENGINE_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const postconsultEngineEnabled = env.EVA_POSTCONSULT_ENGINE_ENABLED === "true";
  const postconsultEngineIntervalMs = readIntervalMs(
    env,
    "EVA_POSTCONSULT_ENGINE_INTERVAL_MS",
    DEFAULT_POSTCONSULT_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );

  // Conciliação de hora em hora: este gate só chama a RPC; o flag eva.finance_daily_reconciliation
  // do banco decide por empresa e a RPC roda no máximo uma vez por hora por empresa.
  const financeDailyReconciliationWorkerEnabled =
    env.EVA_FINANCE_DAILY_RECONCILIATION_WORKER_ENABLED === "true";
  const financeDailyReconciliationWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_FINANCE_DAILY_RECONCILIATION_WORKER_INTERVAL_MS",
    DEFAULT_FINANCE_DAILY_RECONCILIATION_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Supervisor do Flow: este gate só chama a RPC; o flag eva.supervisor_checagens do banco decide por empresa.
  const portalHandoffAbandonoWorkerEnabled =
    env.EVA_PORTAL_HANDOFF_ABANDONO_WORKER_ENABLED === "true";
  const portalHandoffAbandonoWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_PORTAL_HANDOFF_ABANDONO_WORKER_INTERVAL_MS",
    DEFAULT_PORTAL_HANDOFF_ABANDONO_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Pedido do titular (LGPD M9): desligado até o dono liberar depois de um teste em homologação.
  const patientErasureWorkerEnabled = env.EVA_PATIENT_ERASURE_WORKER_ENABLED === "true";
  const patientErasureWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_PATIENT_ERASURE_WORKER_INTERVAL_MS",
    DEFAULT_PATIENT_ERASURE_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const supervisorWorkerEnabled = env.EVA_SUPERVISOR_WORKER_ENABLED === "true";
  const supervisorWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_SUPERVISOR_WORKER_INTERVAL_MS",
    DEFAULT_SUPERVISOR_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Resumo diário do Supervisor com gpt-4o-mini (Edge eva-supervisor-resumo): flag eva.supervisor_resumo_ia.
  const supervisorResumoWorkerEnabled = env.EVA_SUPERVISOR_RESUMO_WORKER_ENABLED === "true";
  const supervisorResumoWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_SUPERVISOR_RESUMO_WORKER_INTERVAL_MS",
    DEFAULT_SUPERVISOR_RESUMO_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Cobrança por falta de pagamento: este gate só chama a RPC; o flag
  // eva.cobranca_cancelamento_automatico do banco decide por empresa.
  const billingNonpaymentWorkerEnabled = env.EVA_BILLING_NONPAYMENT_WORKER_ENABLED === "true";
  const billingNonpaymentWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_BILLING_NONPAYMENT_WORKER_INTERVAL_MS",
    DEFAULT_BILLING_NONPAYMENT_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Avisos transacionais do WhatsApp (F7): lembrete, cobrança, aviso ao vendedor. Este gate só chama a
  // Function; a flag eva.whatsapp_transacional (padrão OFF), o modo de teste e o WhatsApp validado decidem.
  const whatsappAvisosWorkerEnabled = env.EVA_WHATSAPP_AVISOS_WORKER_ENABLED === "true";
  const whatsappAvisosWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_WHATSAPP_AVISOS_WORKER_INTERVAL_MS",
    DEFAULT_WHATSAPP_AVISOS_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const franquiaRedistribuirWorkerEnabled = env.EVA_FRANQUIA_REDISTRIBUIR_WORKER_ENABLED === "true";
  const franquiaRedistribuirWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_FRANQUIA_REDISTRIBUIR_WORKER_INTERVAL_MS",
    DEFAULT_FRANQUIA_REDISTRIBUIR_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Faturas pós-pagas: desligado até EVA_POSTPAID_INVOICE_ISSUE_ENABLED=true (dono).
  const postpaidInvoiceIssueEnabled = env.EVA_POSTPAID_INVOICE_ISSUE_ENABLED === "true";
  const postpaidInvoiceIssueIntervalMs = readIntervalMs(
    env,
    "EVA_POSTPAID_INVOICE_ISSUE_INTERVAL_MS",
    DEFAULT_POSTPAID_INVOICE_ISSUE_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Perfil vivo do lead (F4b): só lê a fila e grava o perfil (sem mensagem). Gate + flag eva.lead_live_profile (OFF).
  const leadProfileWorkerEnabled = env.EVA_LEAD_PROFILE_WORKER_ENABLED === "true";
  const leadProfileWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_LEAD_PROFILE_WORKER_INTERVAL_MS",
    DEFAULT_LEAD_PROFILE_WORKER_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const cardRefusalEnabled = env.EVA_PATIENT_CARD_REFUSAL_WORKER_ENABLED === "true";
  const cardRefusalIntervalMs = readIntervalMs(
    env,
    "EVA_PATIENT_CARD_REFUSAL_WORKER_INTERVAL_MS",
    DEFAULT_CARD_REFUSAL_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const monthCloseAutoEnabled = env.EVA_FINANCE_MONTH_CLOSE_AUTO_WORKER_ENABLED === "true";
  const monthCloseAutoIntervalMs = readIntervalMs(
    env,
    "EVA_FINANCE_MONTH_CLOSE_AUTO_WORKER_INTERVAL_MS",
    DEFAULT_MONTH_CLOSE_AUTO_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const payablesAlertsEnabled = env.EVA_FINANCE_PAYABLES_ALERTS_WORKER_ENABLED === "true";
  const payablesAlertsIntervalMs = readIntervalMs(
    env,
    "EVA_FINANCE_PAYABLES_ALERTS_WORKER_INTERVAL_MS",
    DEFAULT_PAYABLES_ALERTS_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const channelHealthEnabled = env.EVA_CHANNEL_HEALTH_ENABLED === "true";
  const channelHealthIntervalMs = readIntervalMs(
    env,
    "EVA_CHANNEL_HEALTH_INTERVAL_MS",
    DEFAULT_CHANNEL_HEALTH_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const agentJobExhaustedEnabled = env.EVA_AGENT_JOB_EXHAUSTED_ENABLED === "true";
  const agentJobExhaustedIntervalMs = readIntervalMs(
    env,
    "EVA_AGENT_JOB_EXHAUSTED_INTERVAL_MS",
    DEFAULT_AGENT_JOB_EXHAUSTED_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const conversationAutoReturnEnabled = env.EVA_CONVERSATION_AUTO_RETURN_ENABLED === "true";
  const conversationAutoReturnIntervalMs = readIntervalMs(
    env,
    "EVA_CONVERSATION_AUTO_RETURN_INTERVAL_MS",
    DEFAULT_CONVERSATION_AUTO_RETURN_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const channelHealthNotifyEnabled = env.EVA_CHANNEL_HEALTH_NOTIFY_ENABLED === "true";
  const channelHealthNotifyIntervalMs = readIntervalMs(
    env,
    "EVA_CHANNEL_HEALTH_NOTIFY_INTERVAL_MS",
    DEFAULT_CHANNEL_HEALTH_NOTIFY_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const aiCostCapEnabled = env.EVA_AI_COST_CAP_ENABLED === "true";
  const aiCostCapIntervalMs = readIntervalMs(
    env,
    "EVA_AI_COST_CAP_INTERVAL_MS",
    DEFAULT_AI_COST_CAP_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const replyScopeExpiryEnabled = env.EVA_REPLY_SCOPE_EXPIRY_ENABLED === "true";
  const replyScopeExpiryIntervalMs = readIntervalMs(
    env,
    "EVA_REPLY_SCOPE_EXPIRY_INTERVAL_MS",
    DEFAULT_REPLY_SCOPE_EXPIRY_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const funnelDeadlinesEnabled = env.EVA_FUNNEL_DEADLINES_WORKER_ENABLED === "true";
  const funnelDeadlinesIntervalMs = readIntervalMs(
    env,
    "EVA_FUNNEL_DEADLINES_WORKER_INTERVAL_MS",
    DEFAULT_FUNNEL_DEADLINES_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const emailIntervalMs = readIntervalMs(
    env,
    "EVA_EMAIL_INTERVAL_MS",
    DEFAULT_EMAIL_INTERVAL_MS,
    MIN_INTERVAL_MS,
  );
  const blastIntervalMs = readIntervalMs(
    env,
    "EVA_BLAST_INTERVAL_MS",
    DEFAULT_BLAST_INTERVAL_MS,
    MIN_BLAST_INTERVAL_MS,
  );
  const followupIntervalMs = readIntervalMs(
    env,
    "EVA_FOLLOWUP_INTERVAL_MS",
    DEFAULT_FOLLOWUP_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  // Motor de follow-up por template (Frente 5): flag própria, nasce desligado.
  const followupEngineEnabled = env.EVA_FOLLOWUP_ENGINE_ENABLED === "true";
  const reminderIntervalMs = readIntervalMs(
    env,
    "EVA_REMINDER_INTERVAL_MS",
    DEFAULT_REMINDER_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const salvyInventoryIntervalMs = readIntervalMs(
    env,
    "SALVY_INVENTORY_INTERVAL_MS",
    DEFAULT_SALVY_INVENTORY_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const pedidosLogisticsSweepIntervalMs = readIntervalMs(
    env,
    "EVA_PEDIDOS_LOGISTICS_SWEEP_INTERVAL_MS",
    DEFAULT_PEDIDOS_LOGISTICS_SWEEP_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const pedidosWhatsappNotifyIntervalMs = readIntervalMs(
    env,
    "EVA_SCHEDULER_PEDIDOS_WHATSAPP_INTERVAL_MS",
    DEFAULT_PEDIDOS_WHATSAPP_NOTIFY_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const asaasInboxIntervalMs = readIntervalMs(
    env,
    "EVA_ASAAS_INBOX_WORKER_INTERVAL_MS",
    DEFAULT_ASAAS_INBOX_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const patientFirstAccessOtpWorkerIntervalMs = readIntervalMs(
    env,
    "EVA_PATIENT_FIRST_ACCESS_OTP_WORKER_INTERVAL_MS",
    DEFAULT_ASAAS_INBOX_INTERVAL_MS,
    MIN_OPERATIONAL_INTERVAL_MS,
  );
  const requestTimeoutMs = readIntervalMs(
    env,
    "EVA_SCHEDULER_REQUEST_TIMEOUT_MS",
    DEFAULT_REQUEST_TIMEOUT_MS,
    MIN_REQUEST_TIMEOUT_MS,
  );

  return {
    // F14 (38): publica o estado dos robôs para o painel /sistema/saude. Desligado por padrão.
    statusReportEnabled: env.EVA_SCHEDULER_STATUS_REPORT_ENABLED === "true",
    // Lê o corpo JSON da resposta do job e registra failed/error/skipped. Só loga e
    // conta; não muda sucesso/falha nem o retry. Desligado por padrão.
    responseBodyCheckEnabled: env.EVA_SCHEDULER_RESPONSE_BODY_CHECK_ENABLED === "true",
    // GET opcional ao fim de cada ciclo saudável (monitor externo). Sem a env, nada muda.
    heartbeatUrl: readHeartbeatUrl(env.EVA_SCHEDULER_HEARTBEAT_URL),
    supabaseUrl,
    serviceRoleKey,
    schedulerSharedSecret,
    internalRequestSecret,
    intervalMs,
    retentionEnabled,
    retentionIntervalMs,
    outboundEnabled,
    whatsappCampaignsEnabled,
    officialReconciliationEnabled,
    agentRepliesEnabled,
    emailOutboundEnabled,
    emailIntervalMs,
    blastIntervalMs,
    followupIntervalMs,
    followupEngineEnabled,
    reminderIntervalMs,
    salvyInventorySyncEnabled,
    salvyAutomaticReconnectEnabled,
    automindWarmupEnabled,
    automindWarmupIntervalMs,
    salvyInventoryIntervalMs,
    asaasInboxWorkerEnabled,
    asaasInboxWorkerSecret,
    asaasInboxWorkerScopedAuthorizationConfigured,
    asaasInboxIntervalMs,
    patientFirstAccessOtpWorkerEnabled,
    patientFirstAccessOtpWorkerIntervalMs,
    eventInboxWorkerEnabled,
    nfseWorkerEnabled,
    pedidosLogisticsSweepEnabled,
    pedidosLogisticsSweepSecret,
    pedidosLogisticsSweepIntervalMs,
    pedidosWhatsappNotifyEnabled,
    pedidosWhatsappNotifyIntervalMs,
    clinicLsxImportWorkerEnabled,
    clinicLsxImportWorkerIntervalMs,
    clinicLsxProfileMirrorWorkerEnabled,
    clinicLsxProfileMirrorWorkerIntervalMs,
    clinicLsxCadastroPullWorkerEnabled,
    clinicLsxCadastroPullWorkerIntervalMs,
    systemHealthAlertEnabled,
    systemHealthAlertIntervalMs,
    financeOverdueWorkerEnabled,
    financeOverdueWorkerIntervalMs,
    metaAdsSyncEnabled,
    metaAdsSyncIntervalMs,
    infraBillingSyncEnabled,
    infraBillingSyncIntervalMs,
    googleAdsSyncEnabled,
    googleAdsSyncIntervalMs,
    pedidosGoogleBusinessEnabled,
    pedidosGoogleBusinessIntervalMs,
    clinicDegustacaoWorkerEnabled,
    clinicDegustacaoWorkerIntervalMs,
    adsConversionsWorkerEnabled,
    adsConversionsWorkerIntervalMs,
    opsTelemetryRetentionWorkerEnabled,
    opsTelemetryRetentionWorkerIntervalMs,
    conversationOutcomesWorkerEnabled,
    conversationOutcomesWorkerIntervalMs,
    conversationInsightsWorkerEnabled,
    conversationInsightsWorkerIntervalMs,
    postconsultEngineEnabled,
    postconsultEngineIntervalMs,
    flowEngineEnabled,
    flowEngineIntervalMs,
    financeDailyReconciliationWorkerEnabled,
    financeDailyReconciliationWorkerIntervalMs,
    portalHandoffAbandonoWorkerEnabled,
    portalHandoffAbandonoWorkerIntervalMs,
    patientErasureWorkerEnabled,
    patientErasureWorkerIntervalMs,
    supervisorWorkerEnabled,
    supervisorWorkerIntervalMs,
    supervisorResumoWorkerEnabled,
    supervisorResumoWorkerIntervalMs,
    billingNonpaymentWorkerEnabled,
    billingNonpaymentWorkerIntervalMs,
    whatsappAvisosWorkerEnabled,
    whatsappAvisosWorkerIntervalMs,
    franquiaRedistribuirWorkerEnabled,
    franquiaRedistribuirWorkerIntervalMs,
    postpaidInvoiceIssueEnabled,
    postpaidInvoiceIssueIntervalMs,
    funnelDeadlinesEnabled,
    funnelDeadlinesIntervalMs,
    leadProfileWorkerEnabled,
    leadProfileWorkerIntervalMs,
    cardRefusalEnabled,
    cardRefusalIntervalMs,
    monthCloseAutoEnabled,
    monthCloseAutoIntervalMs,
    payablesAlertsEnabled,
    payablesAlertsIntervalMs,
    channelHealthEnabled,
    channelHealthIntervalMs,
    agentJobExhaustedEnabled,
    agentJobExhaustedIntervalMs,
    conversationAutoReturnEnabled,
    conversationAutoReturnIntervalMs,
    channelHealthNotifyEnabled,
    channelHealthNotifyIntervalMs,
    aiCostCapEnabled,
    aiCostCapIntervalMs,
    replyScopeExpiryEnabled,
    replyScopeExpiryIntervalMs,
    requestTimeoutMs,
    voiceIntervalMs,
    eventInboxIntervalMs,
    nfseIntervalMs,
    salvyReconnectIntervalMs,
    stateFile: getStateFilePath(),
  };
}

function validateSchedulerConfig(config) {
  const missing = [
    ...(!config.supabaseUrl ? ["SUPABASE_URL"] : []),
    ...(!config.serviceRoleKey ? ["SUPABASE_SERVICE_ROLE_KEY"] : []),
    ...(!config.schedulerSharedSecret ? ["EVA_SCHEDULER_SHARED_SECRET"] : []),
    ...(config.asaasInboxWorkerEnabled && !config.asaasInboxWorkerSecret
      ? ["EVA_ASAAS_INBOX_WORKER_SECRET (obrigatório com EVA_ASAAS_INBOX_WORKER_ENABLED=true)"]
      : []),
    ...(config.pedidosLogisticsSweepEnabled && !config.pedidosLogisticsSweepSecret
      ? [
          "PEDIDOS_LOGISTICS_SWEEP_SECRET (obrigatório com EVA_PEDIDOS_LOGISTICS_SWEEP_ENABLED=true)",
        ]
      : []),
  ];

  if (missing.length > 0) {
    throw new Error(`Configuração obrigatória ausente: ${missing.join(", ")}`);
  }
}

function createInitialState(config) {
  const jobEntry = (enabled, intervalMs) => ({
    enabled,
    lastStatus: enabled ? "pending" : "disabled",
    intervalMs,
  });
  return {
    updatedAt: 0,
    intervalMs: config.intervalMs,
    retentionEnabled: config.retentionEnabled,
    retentionIntervalMs: config.retentionIntervalMs,
    jobs: {
      "process-message-worker": jobEntry(config.agentRepliesEnabled, config.intervalMs),
      // Voice jobs are captured and authorized before this scheduler can see
      // them.  Running this service-only worker is therefore not a global
      // provider switch: with no linked, eligible job it returns IDLE.
      "voice-transcription-worker": jobEntry(true, config.voiceIntervalMs),
      "eva-campanhas-lotes-advance": jobEntry(
        config.whatsappCampaignsEnabled,
        config.blastIntervalMs,
      ),
      "blast-processor": jobEntry(
        config.whatsappCampaignsEnabled || config.officialReconciliationEnabled,
        config.blastIntervalMs,
      ),
      "followup-cron": jobEntry(config.outboundEnabled, config.followupIntervalMs),
      "followup-engine": jobEntry(
        config.outboundEnabled && config.followupEngineEnabled,
        config.followupIntervalMs,
      ),
      "appointment-reminders-cron": jobEntry(config.outboundEnabled, config.reminderIntervalMs),
      "data-retention-worker": jobEntry(config.retentionEnabled, config.retentionIntervalMs),
      "email-delivery-worker": jobEntry(config.emailOutboundEnabled, config.emailIntervalMs),
      "report-delivery-worker": jobEntry(config.emailOutboundEnabled, config.emailIntervalMs),
      "salvy-inventory-sync": jobEntry(
        config.salvyInventorySyncEnabled,
        config.salvyInventoryIntervalMs,
      ),
      "salvy-reconnect": jobEntry(
        config.salvyAutomaticReconnectEnabled,
        config.salvyReconnectIntervalMs,
      ),
      "automind-warmup": jobEntry(config.automindWarmupEnabled, config.automindWarmupIntervalMs),
      "asaas-payment-inbox-worker": jobEntry(
        config.asaasInboxWorkerEnabled,
        config.asaasInboxIntervalMs,
      ),
      "eva-event-inbox-worker": jobEntry(
        config.eventInboxWorkerEnabled,
        config.eventInboxIntervalMs,
      ),
      "eva-nfse-worker": jobEntry(config.nfseWorkerEnabled, config.nfseIntervalMs),
      [PEDIDOS_LOGISTICS_SWEEP_JOB]: jobEntry(
        config.pedidosLogisticsSweepEnabled,
        config.pedidosLogisticsSweepIntervalMs,
      ),
      [PEDIDOS_WHATSAPP_NOTIFY_JOB]: jobEntry(
        config.pedidosWhatsappNotifyEnabled,
        config.pedidosWhatsappNotifyIntervalMs,
      ),
      "eva-patient-first-access-otp-worker": jobEntry(
        config.patientFirstAccessOtpWorkerEnabled,
        config.patientFirstAccessOtpWorkerIntervalMs,
      ),
      "eva-clinic-lsx-patient-import-worker": jobEntry(
        config.clinicLsxImportWorkerEnabled,
        config.clinicLsxImportWorkerIntervalMs,
      ),
      "eva-clinic-lsx-profile-mirror-worker": jobEntry(
        config.clinicLsxProfileMirrorWorkerEnabled,
        config.clinicLsxProfileMirrorWorkerIntervalMs,
      ),
      "eva-clinic-lsx-cadastro-pull-worker": jobEntry(
        config.clinicLsxCadastroPullWorkerEnabled,
        config.clinicLsxCadastroPullWorkerIntervalMs,
      ),
      "eva-system-health-alert": jobEntry(
        config.systemHealthAlertEnabled,
        config.systemHealthAlertIntervalMs,
      ),
      "eva-ads-conversions-worker": jobEntry(
        config.adsConversionsWorkerEnabled,
        config.adsConversionsWorkerIntervalMs,
      ),
      "eva-meta-ads": jobEntry(config.metaAdsSyncEnabled, config.metaAdsSyncIntervalMs),
      "infra-billing-sync": jobEntry(
        config.infraBillingSyncEnabled,
        config.infraBillingSyncIntervalMs,
      ),
      "eva-google-ads-sync": jobEntry(config.googleAdsSyncEnabled, config.googleAdsSyncIntervalMs),
      "pedidos-google-business": jobEntry(
        config.pedidosGoogleBusinessEnabled,
        config.pedidosGoogleBusinessIntervalMs,
      ),
      "eva-finance-overdue-installments": jobEntry(
        config.financeOverdueWorkerEnabled,
        config.financeOverdueWorkerIntervalMs,
      ),
      "eva-clinic-degustacao-tick": jobEntry(
        config.clinicDegustacaoWorkerEnabled,
        config.clinicDegustacaoWorkerIntervalMs,
      ),
      "eva-ops-telemetry-retention": jobEntry(
        config.opsTelemetryRetentionWorkerEnabled,
        config.opsTelemetryRetentionWorkerIntervalMs,
      ),
      "eva-conversation-outcomes-tick": jobEntry(
        config.conversationOutcomesWorkerEnabled,
        config.conversationOutcomesWorkerIntervalMs,
      ),
      "eva-conversation-insights": jobEntry(
        config.conversationInsightsWorkerEnabled,
        config.conversationInsightsWorkerIntervalMs,
      ),
      "eva-postconsult-engine": jobEntry(
        config.outboundEnabled && config.postconsultEngineEnabled,
        config.postconsultEngineIntervalMs,
      ),
      "eva-flow-engine": jobEntry(
        config.outboundEnabled && config.flowEngineEnabled,
        config.flowEngineIntervalMs,
      ),
      "eva-finance-daily-reconciliation": jobEntry(
        config.financeDailyReconciliationWorkerEnabled,
        config.financeDailyReconciliationWorkerIntervalMs,
      ),
      "eva-portal-handoff-abandono": jobEntry(
        config.portalHandoffAbandonoWorkerEnabled,
        config.portalHandoffAbandonoWorkerIntervalMs,
      ),
      "eva-patient-erasure-tick": jobEntry(
        config.patientErasureWorkerEnabled,
        config.patientErasureWorkerIntervalMs,
      ),
      "eva-supervisor-tick": jobEntry(
        config.supervisorWorkerEnabled,
        config.supervisorWorkerIntervalMs,
      ),
      "eva-supervisor-resumo": jobEntry(
        config.supervisorResumoWorkerEnabled,
        config.supervisorResumoWorkerIntervalMs,
      ),
      "eva-billing-nonpayment-tick": jobEntry(
        config.billingNonpaymentWorkerEnabled,
        config.billingNonpaymentWorkerIntervalMs,
      ),
      "eva-whatsapp-avisos": jobEntry(
        config.outboundEnabled && config.whatsappAvisosWorkerEnabled,
        config.whatsappAvisosWorkerIntervalMs,
      ),
      "eva-franquia-redistribuir": jobEntry(
        config.franquiaRedistribuirWorkerEnabled,
        config.franquiaRedistribuirWorkerIntervalMs,
      ),
      "postpaid-invoice-issue": jobEntry(
        config.postpaidInvoiceIssueEnabled,
        config.postpaidInvoiceIssueIntervalMs,
      ),
      "eva-funnel-deadlines": jobEntry(
        config.funnelDeadlinesEnabled,
        config.funnelDeadlinesIntervalMs,
      ),
      "eva-lead-profile-worker": jobEntry(
        config.leadProfileWorkerEnabled,
        config.leadProfileWorkerIntervalMs,
      ),
      "eva-patient-card-refusal": jobEntry(config.cardRefusalEnabled, config.cardRefusalIntervalMs),
      "eva-finance-month-close-auto": jobEntry(
        config.monthCloseAutoEnabled,
        config.monthCloseAutoIntervalMs,
      ),
      "eva-finance-payables-alerts": jobEntry(
        config.payablesAlertsEnabled,
        config.payablesAlertsIntervalMs,
      ),
      "eva-channel-health": jobEntry(config.channelHealthEnabled, config.channelHealthIntervalMs),
      "eva-agent-job-exhausted": jobEntry(
        config.agentJobExhaustedEnabled,
        config.agentJobExhaustedIntervalMs,
      ),
      "eva-conversation-auto-return": jobEntry(
        config.conversationAutoReturnEnabled,
        config.conversationAutoReturnIntervalMs,
      ),
      "eva-channel-health-notify": jobEntry(
        config.channelHealthNotifyEnabled,
        config.channelHealthNotifyIntervalMs,
      ),
      "eva-ai-cost-cap": jobEntry(config.aiCostCapEnabled, config.aiCostCapIntervalMs),
      "eva-reply-scope-expiry": jobEntry(
        config.replyScopeExpiryEnabled,
        config.replyScopeExpiryIntervalMs,
      ),
    },
  };
}

async function persistState(config, state) {
  state.updatedAt = Date.now();
  await atomicWriteFile(config.stateFile, JSON.stringify(state, null, 2));
}

// Valores de `skipped` que indicam o worker desligado por flag (lease_held é normal).
const DISABLED_SKIP_PATTERN = /disabled|flag_off|retired/i;
const MAX_INSPECTED_BODY_CHARS = 65_536;

/**
 * Lê o corpo JSON de uma resposta 2xx e devolve um aviso quando ele indica problema:
 * failed > 0, error preenchido ou skipped de worker desligado. Corpo ausente, grande
 * demais ou que não é JSON objeto não gera aviso. Nunca lança.
 */
async function inspectResponseBody(response) {
  let payload;
  try {
    const text = await response.text();
    if (!text || text.length > MAX_INSPECTED_BODY_CHARS) return null;
    payload = JSON.parse(text);
  } catch {
    return null;
  }
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return null;

  const warning = {};
  const failed = Number(payload.failed);
  if (Number.isFinite(failed) && failed > 0) warning.failed = failed;
  if (typeof payload.error === "string" && payload.error) {
    warning.body_error = payload.error.slice(0, 200);
  } else if (payload.error === true) {
    warning.body_error = "true";
  }
  if (typeof payload.skipped === "string" && DISABLED_SKIP_PATTERN.test(payload.skipped)) {
    warning.skipped = payload.skipped.slice(0, 100);
  }
  return Object.keys(warning).length > 0 ? warning : null;
}

async function invokeJob(config, job) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), config.requestTimeoutMs);

  try {
    const rpcJob = RPC_JOBS[job];
    const response = rpcJob
      ? await fetch(`${config.supabaseUrl}/rest/v1/rpc/${rpcJob.rpc}`, {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${config.serviceRoleKey}`,
            apikey: config.serviceRoleKey,
          },
          body: JSON.stringify(rpcJob.body),
          signal: controller.signal,
        })
      : await fetch(`${config.supabaseUrl}/functions/v1/${job}`, {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${config.serviceRoleKey}`,
            apikey: config.serviceRoleKey,
            "x-eva-scheduler-secret": config.schedulerSharedSecret,
            "x-eva-outbound-enabled":
              job === "blast-processor" && config.whatsappCampaignsEnabled
                ? "true"
                : config.outboundEnabled
                  ? "true"
                  : "false",
            "x-eva-agent-replies-enabled": config.agentRepliesEnabled ? "true" : "false",
            "x-eva-email-outbound-enabled": config.emailOutboundEnabled ? "true" : "false",
            ...(job === "asaas-payment-inbox-worker"
              ? { "x-eva-internal-secret": config.asaasInboxWorkerSecret }
              : job === PEDIDOS_LOGISTICS_SWEEP_JOB
                ? { "x-sweep-secret": config.pedidosLogisticsSweepSecret }
                : INTERNAL_SECRET_JOBS.includes(job)
                  ? { "x-eva-internal-secret": config.internalRequestSecret }
                  : {}),
          },
          // Agent replies can include an LLM turn. Bound each scheduler poll to a
          // single persisted job so one batch cannot outlive the health budget.
          body: JSON.stringify(
            job === "process-message-worker"
              ? { limit: 1 }
              : job === "blast-processor" && !config.whatsappCampaignsEnabled
                ? { reconcile_only: true }
                : {},
          ),
          signal: controller.signal,
        });

    if (!response.ok) {
      console.error(
        JSON.stringify({
          event: "agendador_job_falhou",
          mensagem: "O job respondeu com erro HTTP.",
          job,
          status: response.status,
        }),
      );
      return {
        ok: false,
        failure: {
          kind: "http_error",
          statusCode: response.status,
        },
      };
    }

    if (config.responseBodyCheckEnabled) {
      const warning = await inspectResponseBody(response);
      if (warning) {
        console.warn(
          JSON.stringify({
            event: "agendador_job_aviso",
            mensagem: "O job respondeu 200, mas o corpo indica problema.",
            job,
            status: response.status,
            ...warning,
          }),
        );
        return { ok: true, status: response.status, warning };
      }
    }

    return { ok: true, status: response.status };
  } catch (error) {
    const errorType = error instanceof Error ? error.name : typeof error;
    // No Node, "fetch failed" chega como TypeError e a causa real (ECONNRESET,
    // UND_ERR_SOCKET, ENOTFOUND...) fica em error.cause. Sem ela o log não distingue
    // queda de rede de bug do código.
    const cause = error instanceof Error ? error.cause : undefined;
    const errorCode =
      cause && typeof cause === "object" && typeof cause.code === "string" ? cause.code : undefined;
    const errorMessage = error instanceof Error ? error.message.slice(0, 200) : undefined;
    console.error(
      JSON.stringify({
        event: "agendador_job_inalcancavel",
        mensagem:
          errorType === "AbortError"
            ? "O job estourou o tempo limite da requisição."
            : "Não foi possível chamar o job.",
        job,
        error_type: errorType,
        ...(errorCode ? { error_code: errorCode } : {}),
        ...(errorMessage ? { error_message: errorMessage } : {}),
      }),
    );
    void captureSchedulerError("Falha ao chamar o job do agendador.", {
      job,
      error_type: errorType,
      ...(errorCode ? { error_code: errorCode } : {}),
    });
    return {
      ok: false,
      failure: {
        kind: errorType === "AbortError" ? "timeout" : "unreachable",
      },
    };
  } finally {
    clearTimeout(timeout);
  }
}

// Teto das tentativas: um job que falha sai do ritmo normal e espera 2x, 4x, 8x o seu
// intervalo, até no máximo 60 s. Sem isso, uma Edge fora do ar recebia uma chamada a
// cada 5 s, por job, o dia inteiro.
const MAX_BACKOFF_MS = 60_000;

function computeBackoffMs(baseIntervalMs, consecutiveFailures) {
  if (consecutiveFailures <= 1) return 0;
  const base = Math.max(MIN_INTERVAL_MS, Number(baseIntervalMs) || MIN_INTERVAL_MS);
  return Math.min(MAX_BACKOFF_MS, base * 2 ** (consecutiveFailures - 1));
}

function updateJobState(state, job, result) {
  const now = new Date().toISOString();
  const entry = state.jobs[job] ?? { enabled: true, lastStatus: "pending" };

  entry.enabled = true;
  entry.lastAttemptAt = now;

  if (result.ok) {
    entry.lastStatus = "success";
    entry.lastSuccessAt = now;
    delete entry.lastFailureAt;
    delete entry.lastFailure;
    delete entry.consecutiveFailures;
    if (result.warning) {
      entry.warningCount = (entry.warningCount ?? 0) + 1;
      entry.lastWarningAt = now;
      entry.lastWarning = result.warning;
    }
  } else {
    entry.lastStatus = "failure";
    entry.lastFailureAt = now;
    entry.lastFailure = result.failure;
    entry.consecutiveFailures = (entry.consecutiveFailures ?? 0) + 1;
  }

  state.jobs[job] = entry;
}

const STATUS_REPORT_EVERY_MS = 60_000;

/** Estado dos robôs para o painel de saúde (RPC service_role). Falha aqui é só logada. */
async function reportSchedulerStatus(config, state) {
  const jobs = Object.entries(state.jobs ?? {}).map(([job, entry]) => ({
    job,
    enabled: entry.enabled === true,
    intervalMs: entry.intervalMs ?? null,
    lastRunAt: entry.lastAttemptAt ?? null,
    lastStatus:
      entry.lastStatus === "success" || entry.lastStatus === "failure" ? entry.lastStatus : null,
    failureKind: entry.lastFailure?.kind ?? null,
    failureStatus: entry.lastFailure?.statusCode ?? null,
    consecutiveFailures: entry.consecutiveFailures ?? 0,
  }));
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), config.requestTimeoutMs);
  try {
    const response = await fetch(`${config.supabaseUrl}/rest/v1/rpc/eva_scheduler_status_report`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${config.serviceRoleKey}`,
        apikey: config.serviceRoleKey,
      },
      body: JSON.stringify({ p_jobs: jobs }),
      signal: controller.signal,
    });
    if (!response.ok) {
      console.error(
        JSON.stringify({
          event: "agendador_status_nao_reportado",
          mensagem: "O banco recusou o estado dos robôs.",
          status: response.status,
        }),
      );
    }
  } catch (error) {
    console.error(
      JSON.stringify({
        event: "agendador_status_nao_reportado",
        mensagem: "Não foi possível publicar o estado dos robôs.",
        error_type: error instanceof Error ? error.name : typeof error,
      }),
    );
  } finally {
    clearTimeout(timeout);
  }
}

const HEARTBEAT_TIMEOUT_MS = 5_000;

/** Ciclo saudável: nenhum job habilitado com a última chamada em falha. */
function isCycleHealthy(state) {
  return Object.values(state.jobs ?? {}).every(
    (entry) => !entry || entry.enabled !== true || entry.lastStatus !== "failure",
  );
}

/** GET no monitor externo (EVA_SCHEDULER_HEARTBEAT_URL). Falha só loga. */
async function sendHeartbeat(url) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), HEARTBEAT_TIMEOUT_MS);
  try {
    const response = await fetch(url, { method: "GET", signal: controller.signal });
    if (!response.ok) {
      console.error(
        JSON.stringify({
          event: "agendador_heartbeat_falhou",
          mensagem: "O monitor externo recusou o batimento.",
          status: response.status,
        }),
      );
    }
  } catch (error) {
    console.error(
      JSON.stringify({
        event: "agendador_heartbeat_falhou",
        mensagem: "Não foi possível enviar o batimento ao monitor externo.",
        error_type: error instanceof Error ? error.name : typeof error,
      }),
    );
  } finally {
    clearTimeout(timeout);
  }
}

let lastSkippedWarningAt = -Infinity;

function getJobsToRun(config, nextRuns, now) {
  // This durable poll is intentionally independent of the inbound webhook.
  // The worker reclaims only persisted captured/retryable jobs and rechecks
  // empresa/device/conversation plus one-shot authorization itself.
  const jobs = [];
  const updatedNextRuns = { ...nextRuns };
  // A job is due when its flag is on and its next run has arrived; being due
  // books the next run. "!(now >= next)" keeps the previous comparison exactly.
  const due = (job, enabled, intervalMs) => {
    if (!enabled || !(now >= (nextRuns[job] ?? 0))) return false;
    updatedNextRuns[job] = now + intervalMs;
    return true;
  };

  if (due("voice-transcription-worker", true, config.voiceIntervalMs)) {
    jobs.push("voice-transcription-worker");
  }
  // Resposta de agente: sem intervalo próprio, roda a cada ciclo (a latência da
  // resposta ao cliente depende disso).
  if (config.agentRepliesEnabled) jobs.push("process-message-worker");

  // Lotes por cidade antes do blast-processor: o lote que a regra libera já entra neste ciclo.
  if (due("eva-campanhas-lotes-advance", config.whatsappCampaignsEnabled, config.blastIntervalMs)) {
    jobs.push("eva-campanhas-lotes-advance");
  }
  if (
    due(
      "blast-processor",
      config.whatsappCampaignsEnabled || config.officialReconciliationEnabled,
      config.blastIntervalMs,
    )
  ) {
    jobs.push("blast-processor");
  }
  if (due("followup-cron", config.outboundEnabled, config.followupIntervalMs)) {
    jobs.push("followup-cron");
  }
  if (
    due(
      "followup-engine",
      config.outboundEnabled && config.followupEngineEnabled,
      config.followupIntervalMs,
    )
  ) {
    jobs.push("followup-engine");
  }
  if (due("appointment-reminders-cron", config.outboundEnabled, config.reminderIntervalMs)) {
    jobs.push("appointment-reminders-cron");
  }

  if (due("email-delivery-worker", config.emailOutboundEnabled, config.emailIntervalMs)) {
    jobs.push("report-delivery-worker");
    jobs.push("email-delivery-worker");
  }

  if (due("data-retention-worker", config.retentionEnabled, config.retentionIntervalMs)) {
    jobs.push("data-retention-worker");
  }

  if (
    due("salvy-inventory-sync", config.salvyInventorySyncEnabled, config.salvyInventoryIntervalMs)
  ) {
    jobs.push("salvy-inventory-sync");
  }
  if (
    due("salvy-reconnect", config.salvyAutomaticReconnectEnabled, config.salvyReconnectIntervalMs)
  ) {
    jobs.push("salvy-reconnect");
  }
  if (due("automind-warmup", config.automindWarmupEnabled, config.automindWarmupIntervalMs)) {
    jobs.push("automind-warmup");
  }
  if (
    due("asaas-payment-inbox-worker", config.asaasInboxWorkerEnabled, config.asaasInboxIntervalMs)
  ) {
    jobs.push("asaas-payment-inbox-worker");
  }
  if (due("eva-event-inbox-worker", config.eventInboxWorkerEnabled, config.eventInboxIntervalMs)) {
    jobs.push("eva-event-inbox-worker");
  }
  if (
    due(
      "eva-patient-first-access-otp-worker",
      config.patientFirstAccessOtpWorkerEnabled,
      config.patientFirstAccessOtpWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-patient-first-access-otp-worker");
  }
  if (
    due(
      "eva-system-health-alert",
      config.systemHealthAlertEnabled,
      config.systemHealthAlertIntervalMs,
    )
  ) {
    jobs.push("eva-system-health-alert");
  }

  if (
    due(
      "eva-clinic-lsx-patient-import-worker",
      config.clinicLsxImportWorkerEnabled,
      config.clinicLsxImportWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-clinic-lsx-patient-import-worker");
  }

  if (
    due(
      "eva-clinic-lsx-profile-mirror-worker",
      config.clinicLsxProfileMirrorWorkerEnabled,
      config.clinicLsxProfileMirrorWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-clinic-lsx-profile-mirror-worker");
  }

  if (
    due(
      "eva-clinic-lsx-cadastro-pull-worker",
      config.clinicLsxCadastroPullWorkerEnabled,
      config.clinicLsxCadastroPullWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-clinic-lsx-cadastro-pull-worker");
  }

  if (
    due(
      "eva-ads-conversions-worker",
      config.adsConversionsWorkerEnabled,
      config.adsConversionsWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-ads-conversions-worker");
  }

  if (
    due(
      "eva-finance-overdue-installments",
      config.financeOverdueWorkerEnabled,
      config.financeOverdueWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-finance-overdue-installments");
  }

  if (due("eva-nfse-worker", config.nfseWorkerEnabled, config.nfseIntervalMs)) {
    jobs.push("eva-nfse-worker");
  }
  if (
    due(
      PEDIDOS_LOGISTICS_SWEEP_JOB,
      config.pedidosLogisticsSweepEnabled,
      config.pedidosLogisticsSweepIntervalMs,
    )
  ) {
    jobs.push(PEDIDOS_LOGISTICS_SWEEP_JOB);
  }
  if (
    due(
      PEDIDOS_WHATSAPP_NOTIFY_JOB,
      config.pedidosWhatsappNotifyEnabled,
      config.pedidosWhatsappNotifyIntervalMs,
    )
  ) {
    jobs.push(PEDIDOS_WHATSAPP_NOTIFY_JOB);
  }
  if (due("eva-meta-ads", config.metaAdsSyncEnabled, config.metaAdsSyncIntervalMs)) {
    jobs.push("eva-meta-ads");
  }
  if (
    due("infra-billing-sync", config.infraBillingSyncEnabled, config.infraBillingSyncIntervalMs)
  ) {
    jobs.push("infra-billing-sync");
  }
  if (due("eva-google-ads-sync", config.googleAdsSyncEnabled, config.googleAdsSyncIntervalMs)) {
    jobs.push("eva-google-ads-sync");
  }
  if (
    due(
      "pedidos-google-business",
      config.pedidosGoogleBusinessEnabled,
      config.pedidosGoogleBusinessIntervalMs,
    )
  ) {
    jobs.push("pedidos-google-business");
  }

  if (
    due(
      "eva-clinic-degustacao-tick",
      config.clinicDegustacaoWorkerEnabled,
      config.clinicDegustacaoWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-clinic-degustacao-tick");
  }
  if (
    due(
      "eva-ops-telemetry-retention",
      config.opsTelemetryRetentionWorkerEnabled,
      config.opsTelemetryRetentionWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-ops-telemetry-retention");
  }
  if (
    due(
      "eva-conversation-outcomes-tick",
      config.conversationOutcomesWorkerEnabled,
      config.conversationOutcomesWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-conversation-outcomes-tick");
  }
  if (
    due(
      "eva-conversation-insights",
      config.conversationInsightsWorkerEnabled,
      config.conversationInsightsWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-conversation-insights");
  }
  if (
    due(
      "eva-postconsult-engine",
      config.outboundEnabled && config.postconsultEngineEnabled,
      config.postconsultEngineIntervalMs,
    )
  ) {
    jobs.push("eva-postconsult-engine");
  }
  if (
    due(
      "eva-flow-engine",
      config.outboundEnabled && config.flowEngineEnabled,
      config.flowEngineIntervalMs,
    )
  ) {
    jobs.push("eva-flow-engine");
  }
  if (
    due(
      "eva-finance-daily-reconciliation",
      config.financeDailyReconciliationWorkerEnabled,
      config.financeDailyReconciliationWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-finance-daily-reconciliation");
  }
  if (
    due("eva-supervisor-tick", config.supervisorWorkerEnabled, config.supervisorWorkerIntervalMs)
  ) {
    jobs.push("eva-supervisor-tick");
  }
  if (
    due(
      "eva-portal-handoff-abandono",
      config.portalHandoffAbandonoWorkerEnabled,
      config.portalHandoffAbandonoWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-portal-handoff-abandono");
  }
  if (
    due(
      "eva-patient-erasure-tick",
      config.patientErasureWorkerEnabled,
      config.patientErasureWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-patient-erasure-tick");
  }
  if (
    due(
      "eva-supervisor-resumo",
      config.supervisorResumoWorkerEnabled,
      config.supervisorResumoWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-supervisor-resumo");
  }
  if (
    due(
      "eva-billing-nonpayment-tick",
      config.billingNonpaymentWorkerEnabled,
      config.billingNonpaymentWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-billing-nonpayment-tick");
  }
  if (
    due(
      "eva-whatsapp-avisos",
      config.outboundEnabled && config.whatsappAvisosWorkerEnabled,
      config.whatsappAvisosWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-whatsapp-avisos");
  }
  if (
    due(
      "eva-franquia-redistribuir",
      config.franquiaRedistribuirWorkerEnabled,
      config.franquiaRedistribuirWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-franquia-redistribuir");
  }
  if (
    due(
      "postpaid-invoice-issue",
      config.postpaidInvoiceIssueEnabled,
      config.postpaidInvoiceIssueIntervalMs,
    )
  ) {
    jobs.push("postpaid-invoice-issue");
  }
  if (
    due("eva-funnel-deadlines", config.funnelDeadlinesEnabled, config.funnelDeadlinesIntervalMs)
  ) {
    jobs.push("eva-funnel-deadlines");
  }
  if (
    due(
      "eva-lead-profile-worker",
      config.leadProfileWorkerEnabled,
      config.leadProfileWorkerIntervalMs,
    )
  ) {
    jobs.push("eva-lead-profile-worker");
  }
  if (due("eva-patient-card-refusal", config.cardRefusalEnabled, config.cardRefusalIntervalMs)) {
    jobs.push("eva-patient-card-refusal");
  }
  if (
    due(
      "eva-finance-month-close-auto",
      config.monthCloseAutoEnabled,
      config.monthCloseAutoIntervalMs,
    )
  ) {
    jobs.push("eva-finance-month-close-auto");
  }
  if (
    due(
      "eva-finance-payables-alerts",
      config.payablesAlertsEnabled,
      config.payablesAlertsIntervalMs,
    )
  ) {
    jobs.push("eva-finance-payables-alerts");
  }
  if (due("eva-channel-health", config.channelHealthEnabled, config.channelHealthIntervalMs)) {
    jobs.push("eva-channel-health");
  }
  if (
    due(
      "eva-agent-job-exhausted",
      config.agentJobExhaustedEnabled,
      config.agentJobExhaustedIntervalMs,
    )
  ) {
    jobs.push("eva-agent-job-exhausted");
  }
  if (
    due(
      "eva-conversation-auto-return",
      config.conversationAutoReturnEnabled,
      config.conversationAutoReturnIntervalMs,
    )
  ) {
    jobs.push("eva-conversation-auto-return");
  }
  if (
    due(
      "eva-channel-health-notify",
      config.channelHealthNotifyEnabled,
      config.channelHealthNotifyIntervalMs,
    )
  ) {
    jobs.push("eva-channel-health-notify");
  }
  if (due("eva-ai-cost-cap", config.aiCostCapEnabled, config.aiCostCapIntervalMs)) {
    jobs.push("eva-ai-cost-cap");
  }
  if (
    due("eva-reply-scope-expiry", config.replyScopeExpiryEnabled, config.replyScopeExpiryIntervalMs)
  ) {
    jobs.push("eva-reply-scope-expiry");
  }

  // Without EVA_INTERNAL_REQUEST_SECRET these jobs would only collect 401s:
  // skip them (fail closed) instead of stopping the jobs that do not need it.
  if (!config.internalRequestSecret) {
    const skipped = jobs.filter((job) => INTERNAL_SECRET_JOBS.includes(job));
    if (skipped.length > 0) {
      // Avisa no máximo uma vez a cada 10 minutos, não a cada ciclo de 5 s.
      if (now - lastSkippedWarningAt >= 10 * 60_000) {
        lastSkippedWarningAt = now;
        console.warn(
          JSON.stringify({
            event: "agendador_jobs_ignorados_sem_segredo_interno",
            mensagem: "EVA_INTERNAL_REQUEST_SECRET ausente: estes jobs foram ignorados.",
            jobs: skipped,
          }),
        );
      }
      return {
        jobs: jobs.filter((job) => !INTERNAL_SECRET_JOBS.includes(job)),
        nextRuns: updatedNextRuns,
      };
    }
  }
  return { jobs, nextRuns: updatedNextRuns };
}

async function runScheduler() {
  const config = getSchedulerConfig();
  validateSchedulerConfig(config);

  let stopping = false;
  let nextRuns = {};
  const state = createInitialState(config);

  process.on("SIGTERM", () => {
    stopping = true;
  });
  process.on("SIGINT", () => {
    stopping = true;
  });

  await persistState(config, state);

  // Os jobs rodam em paralelo, cada um no máximo uma vez por vez: um job lento (o inbox
  // do Asaas com lotes da LSX, até o limite da requisição) não atrasa as respostas dos
  // agentes, o worker de voz nem o de OTP. As gravações de estado usam um mesmo arquivo
  // temporário, então são feitas em fila.
  const inFlight = new Map();
  const backoffUntil = new Map();
  let persistChain = Promise.resolve();
  const persist = () => {
    persistChain = persistChain
      .then(() => persistState(config, state))
      .catch((error) => {
        console.error(
          JSON.stringify({
            event: "agendador_estado_nao_gravado",
            mensagem: "Não foi possível gravar o arquivo de estado do agendador.",
            error_type: error instanceof Error ? error.name : typeof error,
          }),
        );
      });
    return persistChain;
  };

  for (const name of avisosDeConfiguracao) {
    console.warn(
      JSON.stringify({
        event: "agendador_configuracao_invalida",
        mensagem: "Valor de intervalo inválido; usando o padrão.",
        variavel: name,
      }),
    );
  }

  let lastStatusReportAt = 0;
  let heartbeatInFlight = false;
  let wake;
  const wakeNow = () => wake?.();
  process.on("SIGTERM", wakeNow);
  process.on("SIGINT", wakeNow);

  while (!stopping) {
    const startedAt = Date.now();
    const schedule = getJobsToRun(config, nextRuns, startedAt);
    nextRuns = schedule.nextRuns;

    for (const job of schedule.jobs) {
      if (inFlight.has(job)) continue;
      if ((backoffUntil.get(job) ?? 0) > startedAt) continue;
      const run = invokeJob(config, job)
        .then((result) => {
          const previousStatus = state.jobs[job]?.lastStatus;
          updateJobState(state, job, result);
          const failures = state.jobs[job].consecutiveFailures ?? 0;
          if (result.ok) {
            backoffUntil.delete(job);
            // Só registra o sucesso na primeira vez ou na volta de uma falha: o log
            // anterior escrevia uma linha por chamada, centenas por minuto.
            if (previousStatus !== "success") {
              console.log(
                JSON.stringify({
                  event: "agendador_job_ok",
                  mensagem:
                    previousStatus === "failure"
                      ? "O job voltou a funcionar."
                      : "O job rodou com sucesso pela primeira vez.",
                  job,
                  status: result.status,
                }),
              );
            }
          } else {
            const waitMs = computeBackoffMs(state.jobs[job].intervalMs, failures);
            if (waitMs > 0) backoffUntil.set(job, Date.now() + waitMs);
          }
          return persist();
        })
        .catch((error) => {
          console.error(
            JSON.stringify({
              event: "agendador_erro_interno",
              mensagem: "Falha ao registrar o resultado do job.",
              job,
              error_type: error instanceof Error ? error.name : typeof error,
            }),
          );
        })
        .finally(() => inFlight.delete(job));
      inFlight.set(job, run);
    }

    // Batimento: o laço está vivo mesmo com um job ainda em andamento.
    await persist();
    if (config.statusReportEnabled && Date.now() - lastStatusReportAt >= STATUS_REPORT_EVERY_MS) {
      lastStatusReportAt = Date.now();
      void reportSchedulerStatus(config, state);
    }
    if (config.heartbeatUrl && !heartbeatInFlight && isCycleHealthy(state)) {
      heartbeatInFlight = true;
      void sendHeartbeat(config.heartbeatUrl).finally(() => {
        heartbeatInFlight = false;
      });
    }
    const remaining = Math.max(0, config.intervalMs - (Date.now() - startedAt));
    await new Promise((resolve) => {
      const timer = setTimeout(resolve, remaining);
      wake = () => {
        clearTimeout(timer);
        resolve();
      };
    });
  }

  await Promise.allSettled(inFlight.values());
  await persist();
}

function getHealthcheckMaxAgeMs(state) {
  return Math.max(30_000, Number(state.intervalMs || DEFAULT_INTERVAL_MS) * 3);
}

async function runHealthcheck() {
  const stateFile = getStateFilePath();
  let state;

  try {
    state = JSON.parse(await readFile(stateFile, "utf8"));
  } catch {
    console.error("Arquivo de estado do agendador ausente ou ilegível");
    return 1;
  }

  if (!state || typeof state !== "object" || !state.jobs || typeof state.jobs !== "object") {
    console.error("Arquivo de estado do agendador inválido");
    return 1;
  }

  if (
    typeof state.updatedAt !== "number" ||
    Date.now() - state.updatedAt > getHealthcheckMaxAgeMs(state)
  ) {
    console.error("Estado do agendador desatualizado");
    return 1;
  }

  for (const [job, entry] of Object.entries(state.jobs)) {
    if (!entry || typeof entry !== "object" || entry.enabled !== true) {
      continue;
    }

    if (entry.lastStatus !== "success" || typeof entry.lastSuccessAt !== "string") {
      console.error(`Job do agendador com problema: ${job}`);
      return 1;
    }
    const lastSuccessAt = Date.parse(entry.lastSuccessAt);
    const maxJobAgeMs = Math.max(
      30_000,
      Number(entry.intervalMs || state.intervalMs || DEFAULT_INTERVAL_MS) * 3,
    );
    if (!Number.isFinite(lastSuccessAt) || Date.now() - lastSuccessAt > maxJobAgeMs) {
      console.error(`Último sucesso do job do agendador está velho: ${job}`);
      return 1;
    }
  }

  return 0;
}

function runConfigcheck() {
  try {
    validateSchedulerConfig(getSchedulerConfig());
    return 0;
  } catch (error) {
    console.error(error instanceof Error ? error.message : "Configuração do agendador inválida");
    return 1;
  }
}

// Só observa quando há DSN; sem ele o comportamento padrão do processo não muda.
if (process.env.SENTRY_DSN) {
  process.on("unhandledRejection", (reason) => {
    void captureSchedulerError("Promise sem tratamento no agendador.", {
      error_type: reason instanceof Error ? reason.name : typeof reason,
    });
  });
}

const mode = process.argv[2] ?? "run";

if (mode === "healthcheck") {
  process.exitCode = await runHealthcheck();
} else if (mode === "configcheck") {
  process.exitCode = runConfigcheck();
} else if (mode === "run") {
  await runScheduler();
} else {
  throw new Error(`Modo do agendador desconhecido: ${mode}`);
}
