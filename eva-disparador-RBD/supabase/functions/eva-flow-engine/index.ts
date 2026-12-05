import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { deliverEphemeralAudioMessage, deliverTextMessage } from "../_shared/messageDelivery.ts";
import { blacklistPhoneMatches, readBlacklistRows } from "../_shared/blacklist.ts";
import { canonicalPhone } from "../_shared/phone.ts";
import { configuredPatientOrigin } from "../_shared/patient-origin.ts";
import {
  appendLeadHandoffNote,
  handoffConversationInsideEva,
  IN_EVA_HANDOFF_MESSAGE,
} from "../_shared/crmTransfer.ts";
import { TEMPLATE_CODIGO, TEMPLATE_HORARIO, TEMPLATE_LINK } from "../_shared/sales-n2.ts";
import { generateSpeechWithElevenLabs } from "../_shared/elevenlabs-tts.ts";
import { integrationSpendAllowed } from "../_shared/integration-spend-gate.ts";
import { loadAgentRuntime, resolveEconomyOpenAiModel } from "../_shared/openai-economy.ts";
import { redactCpfCandidatesForModel } from "../_shared/clinic-whatsapp-video-session.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  getDeviceCredentials,
  handlePreflight,
  logEvent,
  requireInternalRequest,
} from "../_shared/request-security.ts";

// Motor do Flow (Fluxos e Agentes, frente W1). Nasce desligado em três níveis:
// EVA_FLOW_ENGINE_ENABLED no agendador, OUTBOUND_MESSAGES_ENABLED e a flag
// eva.fluxos_execucao da empresa (o banco não devolve ação sem ela). Só executa fluxo
// CUSTOM publicado. Tudo que sai daqui passa pelos caminhos que já existem: outbox
// (deliverTextMessage), passagem para humano dentro da Eva, voz ElevenLabs pela política
// eva_voice_reply_resolve e o modelo econômico (gpt-6-luna) só para ler a intenção de uma resposta. Antes de
// cada envio: conversa ativa, chip conectado, blacklist, descadastro/SAIR e cancelado.

type Action = {
  stepId: string;
  idempotencyKey: string;
  runId: string;
  flowId: string;
  flowName?: string | null;
  empresaId: string;
  leadId: string;
  conversationId?: string | null;
  nodeId: string;
  nodeLabel?: string | null;
  type: "mensagem" | "agente" | "humano" | "vendedor" | "financeiro" | "intencao";
  config: Record<string, unknown>;
  nome?: string | null;
  texto?: string | null;
  paymentUrl?: string | null;
  criterio?: string | null;
  messageId?: string | null;
  statusCliente?: string | null;
  etapa?: string | null;
  reativo?: boolean;
};

type FinishStatus = "OK" | "PULADO" | "BLOQUEADO" | "FALHOU" | "ADIADO";

const MAX_TICKS = 3;
const TIME_BUDGET_MS = 45_000;
const INTENTS = ["interesse", "objecao", "preco", "humano", "sair"] as const;

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  try {
    await requireInternalRequest(req);
    const supabase = createServiceClient();
    if (
      Deno.env.get("OUTBOUND_MESSAGES_ENABLED") !== "true" &&
      req.headers.get("x-eva-outbound-enabled") !== "true"
    ) {
      return json({ ok: true, skipped: "outbound_disabled" });
    }
    const { data: lease } = await supabase.rpc("acquire_job_lease", {
      p_job_name: "eva-flow-engine",
      p_lease_seconds: 290,
    });
    if (!lease) return json({ ok: true, skipped: "lease_held" });

    const started = Date.now();
    let done = 0;
    for (let tick = 0; tick < MAX_TICKS && Date.now() - started < TIME_BUDGET_MS; tick++) {
      const { data, error } = await supabase.rpc("eva_flow_engine_tick", { p_limit: 30 });
      if (error) throw error;
      const result = data as { skipped?: string; actions?: Action[] } | null;
      if (result?.skipped) return json({ ok: true, skipped: result.skipped, processed: done });
      const actions = result?.actions ?? [];
      if (!actions.length) break;
      for (const action of actions) {
        if (Date.now() - started > TIME_BUDGET_MS) break;
        await runAction(supabase, action);
        done++;
      }
    }
    return json({ ok: true, processed: done });
  } catch (error) {
    logEvent("flow_engine_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
      message: "O motor do Flow parou neste ciclo; os passos voltam no próximo.",
    });
    return json({ error: "Não foi possível executar o motor do Flow." }, 500);
  }
});

async function finish(
  supabase: SupabaseClient,
  action: Action,
  status: FinishStatus,
  reason?: string | null,
  detail: Record<string, unknown> = {},
  retryMinutes = 30,
) {
  const { error } = await supabase.rpc("eva_flow_engine_finish", {
    p_step: action.stepId,
    p_status: status,
    p_reason: reason ?? null,
    p_detail: detail,
    p_retry_minutes: retryMinutes,
  });
  if (error) {
    logEvent("flow_engine_finish_failed", {
      run_id: action.runId,
      node_id: action.nodeId,
      message: "Não foi possível registrar o passo; ele é reemitido com a mesma chave.",
    });
  }
}

async function runAction(supabase: SupabaseClient, action: Action) {
  try {
    if (action.type === "intencao") return await classifyIntent(supabase, action);
    const ctx = await loadConversation(supabase, action);
    if ("skip" in ctx) {
      return await finish(supabase, action, ctx.status, ctx.skip, {}, ctx.retry ?? 60);
    }
    if (action.type === "agente") return await assignAgent(supabase, action, ctx);
    if (action.type === "humano" || action.type === "vendedor") {
      return await handoff(supabase, action, ctx);
    }
    const text = messageText(action);
    if (!text) return await finish(supabase, action, "PULADO", "sem_texto");
    const voice = action.type === "mensagem" && action.config?.voz === true;
    await send(supabase, action, ctx, text, voice);
    await finish(supabase, action, "OK", null, { sent: true, voz: voice });
  } catch (err) {
    logEvent("flow_engine_action_failed", {
      run_id: action.runId,
      node_id: action.nodeId,
      type: action.type,
      error_type: err instanceof Error ? err.name : typeof err,
      status: (err as { status?: number } | null)?.status ?? null,
      message: "O envio foi recusado; o fluxo segue para o próximo passo.",
    });
    // Recusa da entrega (número sem WhatsApp validado, fora da janela, limite): o passo é pulado
    // com o motivo, sem tratar como falha do envio.
    const code = (err as { code?: unknown } | null)?.code;
    if (typeof code === "string" && /^whatsapp_(transactional_|destination_)/.test(code)) {
      return await finish(
        supabase,
        action,
        "PULADO",
        code.replace(/^whatsapp_transactional_/, "").slice(0, 100),
      );
    }
    await finish(supabase, action, "FALHOU", "envio_recusado");
  }
}

type ConvContext = {
  conv: {
    id: string;
    agent_id: string;
    device_id: string;
    contact_number: string;
    status: string;
    agent_paused: boolean;
  };
  agent: { id: string; status: string; user_id: string; empresa_id: string | null };
  device: { id: string; provider: string; instance_name: string; status: string };
};

type Skip = { skip: string; status: FinishStatus; retry?: number };

async function loadConversation(
  supabase: SupabaseClient,
  action: Action,
): Promise<ConvContext | Skip> {
  if (!action.conversationId) return { skip: "sem_conversa", status: "PULADO" };
  const { data: conv } = await supabase
    .from("conversations")
    .select(
      "id, agent_id, device_id, contact_number, status, agent_paused, empresa_id, agents(id, status, user_id, empresa_id)",
    )
    .eq("id", action.conversationId)
    .maybeSingle();
  if (!conv || conv.empresa_id !== action.empresaId || !conv.device_id) {
    return { skip: "sem_conversa", status: "PULADO" };
  }
  const agent = conv.agents as unknown as ConvContext["agent"] | null;
  // Um humano assumiu: o fluxo não fala por cima dele.
  if (conv.agent_paused === true || conv.status !== "active") {
    return { skip: "conversa_com_humano", status: "PULADO" };
  }
  if (!agent || agent.status !== "active") return { skip: "agente_inativo", status: "PULADO" };
  const { data: device } = await supabase
    .from("devices")
    .select("id, provider, instance_name, status")
    .eq("id", conv.device_id)
    .maybeSingle();
  if (!device || device.status !== "connected") {
    return { skip: "chip_desconectado", status: "ADIADO", retry: 60 };
  }
  const canonical = canonicalPhone(conv.contact_number);
  const { data: blRows, error: blError } = await readBlacklistRows(
    supabase,
    { user_id: agent.user_id },
    "id, phone",
  );
  // Sem ler a blacklist não dá para saber quem pediu para sair: não envia.
  if (blError || !blRows) return { skip: "blacklist_indisponivel", status: "ADIADO", retry: 30 };
  if (
    (blRows || []).some((row: { phone?: string | null }) =>
      blacklistPhoneMatches(row.phone, canonical),
    )
  ) {
    return { skip: "pediu_para_sair", status: "BLOQUEADO" };
  }
  // Última barreira, lida na hora: descadastro/SAIR em todos os chips e cliente cancelado.
  const { data: blocked, error: blockedError } = await supabase.rpc(
    "eva_whatsapp_contact_blocked",
    { p_empresa_id: action.empresaId, p_phone: conv.contact_number },
  );
  if (blockedError) return { skip: "supressao_indisponivel", status: "ADIADO", retry: 30 };
  if (blocked !== false) return { skip: "pediu_para_sair", status: "BLOQUEADO" };
  return { conv: conv as ConvContext["conv"], agent, device: device as ConvContext["device"] };
}

function messageText(action: Action): string | null {
  if (action.type === "financeiro") {
    if (action.config?.acao === "gerar_link_pagamento") {
      // O cliente gera e paga a cobrança no portal; aqui nenhuma cobrança é criada.
      return `${TEMPLATE_LINK}\n${configuredPatientOrigin()}`;
    }
    if (action.config?.acao === "segunda_via" && action.paymentUrl) {
      return `Segue o link da sua cobrança em aberto:\n${action.paymentUrl}\nSe já pagou, pode desconsiderar. Para não receber mais mensagens, responda SAIR.`;
    }
    return null;
  }
  const key = typeof action.config?.template_key === "string" ? action.config.template_key : "";
  if (key === "n2_horario") return TEMPLATE_HORARIO;
  if (key === "n2_codigo") return TEMPLATE_CODIGO;
  if (key === "n2_link_portal") return `${TEMPLATE_LINK}\n${configuredPatientOrigin()}`;
  const text = (action.texto ?? "").trim();
  return text ? text.replace(/\{nome\}/g, action.nome ?? "").replace(/\s+([,.!?])/g, "$1") : null;
}

async function deliveryDevice(supabase: SupabaseClient, ctx: ConvContext) {
  return { ...ctx.device, ...(await getDeviceCredentials(supabase, ctx.device.id)) };
}

const FLOW_REASONS = [
  "carrinho",
  "pos_degustacao",
  "aviso_pagamento",
  "boas_vindas",
  "pix_novo",
  "flow_crm",
] as const;

function flowReason(action: Action): (typeof FLOW_REASONS)[number] {
  const motivo = action.config?.motivo;
  return FLOW_REASONS.find((r) => r === motivo) ?? "flow_crm";
}

async function send(
  supabase: SupabaseClient,
  action: Action,
  ctx: ConvContext,
  text: string,
  voice: boolean,
) {
  const device = await deliveryDevice(supabase, ctx);
  const base = {
    service: supabase,
    device,
    conversationId: ctx.conv.id,
    agentId: ctx.agent.id,
    source: "followup" as const,
    idempotencyKey: action.idempotencyKey,
    // Receita do Flow do CRM: faixa transacional 1:1 (flag eva.whatsapp_transacional). O motivo vem do
    // modelo (lista fechada); a regra "só WhatsApp validado" vale em todo envio do Flow.
    transactional: { reason: flowReason(action), origin: "flow" as const },
  };
  if (voice && !/https?:\/\//i.test(text)) {
    const audio = await synthesize(supabase, action, ctx, text);
    if (audio) {
      await deliverEphemeralAudioMessage(
        { ...base, auditContent: text },
        ctx.conv.contact_number,
        audio,
        text,
      );
      return;
    }
  }
  await deliverTextMessage(base, ctx.conv.contact_number, text);
}

// Voz só com a flag eva.agentes_voz_resposta (via eva_agent_runtime_config) e a política de
// voz da empresa e do chip (eva_voice_reply_resolve). Qualquer falha: vai em texto.
async function synthesize(
  supabase: SupabaseClient,
  action: Action,
  ctx: ConvContext,
  text: string,
): Promise<string | null> {
  const { data: runtime } = await supabase.rpc("eva_agent_runtime_config", {
    p_empresa: action.empresaId,
    p_agent: ctx.agent.id,
  });
  if ((runtime as { voice_flag?: boolean } | null)?.voice_flag !== true) return null;
  const { data: policy, error } = await supabase.rpc("eva_voice_reply_resolve", {
    p_empresa_id: action.empresaId,
    p_device_id: ctx.device.id,
  });
  if (error || policy?.enabled !== true) return null;
  // Limite de gasto (F14): ElevenLabs pausada = segue em texto.
  if (!(await integrationSpendAllowed(supabase, action.empresaId, "elevenlabs"))) return null;
  const speech = await generateSpeechWithElevenLabs({
    idempotencyKey: `${action.idempotencyKey}:tts`,
    text,
    voiceId: String(policy.voiceId ?? ""),
    modelId: String(policy.modelId ?? ""),
    outputFormat: String(policy.outputFormat ?? ""),
    maxTextChars: Number(policy.maxTextChars ?? 600),
    networkAllowed: true,
    evaPlatformApiKey: Deno.env.get("ELEVENLABS_API_KEY"),
    zeroRetention: Deno.env.get("ELEVENLABS_ZERO_RETENTION_MODE") === "true",
  });
  return speech.status === "succeeded" ? speech.audioDataUrl : null;
}

// Agente: a conversa passa a ser do agente escolhido (mesma empresa e ativo); ele responde
// pelo process-message quando o cliente escrever, com o modelo econômico da configuração.
// Modo "eva": a Eva escolhe o agente pelo público do lead (eva_agent_resolve, via eva_flow_agent_pick).
// "desligado" (flag eva.agentes_publicos OFF) ou "nenhum" => passo PULADO, a conversa não muda.
async function assignAgent(supabase: SupabaseClient, action: Action, ctx: ConvContext) {
  const modoEva = action.config?.modo === "eva";
  let agentId = typeof action.config?.agent_id === "string" ? action.config.agent_id : "";
  let escolha: { source: string; publicoId: string | null } | null = null;
  if (modoEva) {
    const papel = typeof action.config?.papel === "string" ? action.config.papel : "";
    const { data, error: pickError } = await supabase.rpc("eva_flow_agent_pick", {
      p_empresa: action.empresaId,
      p_lead: action.leadId,
      p_papel: papel,
    });
    const pick = (data ?? {}) as {
      agent_id?: string | null;
      source?: string;
      publico_id?: string | null;
    };
    const source = pickError ? "nenhum" : String(pick.source ?? "nenhum");
    escolha = { source, publicoId: pick.publico_id ?? null };
    const detail = {
      from_agent_id: ctx.conv.agent_id,
      to_agent_id: pick.agent_id ?? null,
      source,
      publico_id: escolha.publicoId,
    };
    if (!pick.agent_id || source === "desligado" || source === "nenhum") {
      return await finish(
        supabase,
        action,
        "PULADO",
        source === "desligado" ? "agente_eva_desligado" : "agente_eva_nenhum",
        detail,
      );
    }
    agentId = pick.agent_id;
  }
  const choiceDetail = (extra: Record<string, unknown>) =>
    escolha
      ? {
          ...extra,
          from_agent_id: ctx.conv.agent_id,
          to_agent_id: agentId,
          source: escolha.source,
          publico_id: escolha.publicoId,
        }
      : extra;
  if (!agentId) return await finish(supabase, action, "PULADO", "agente_inativo");
  if (ctx.conv.agent_id === agentId) {
    return await finish(supabase, action, "OK", null, choiceDetail({ agente: agentId }));
  }
  const { data: target } = await supabase
    .from("agents")
    .select("id, status, empresa_id")
    .eq("id", agentId)
    .maybeSingle();
  if (!target || target.status !== "active" || target.empresa_id !== action.empresaId) {
    return await finish(supabase, action, "PULADO", "agente_inativo", choiceDetail({}));
  }
  const { error } = await supabase
    .from("conversations")
    .update({ agent_id: agentId })
    .eq("id", ctx.conv.id)
    .eq("agent_paused", false);
  if (error) return await finish(supabase, action, "PULADO", "agente_ja_tem_conversa");
  const runtime = await loadAgentRuntime(supabase, action.empresaId, agentId);
  await finish(
    supabase,
    action,
    "OK",
    null,
    choiceDetail({ agente: agentId, modelo: runtime.model }),
  );
}

// Humano e vendedor: a passagem que já existe (lead no CRM, aviso ao cliente, IA pausada) e o
// resumo na nota do lead. O vendedor só pré-monta a proposta; o cliente paga no portal.
async function handoff(supabase: SupabaseClient, action: Action, ctx: ConvContext) {
  // Nó "vendedor" sem vendedor fixo: quem escolhe é a EVA (rodízio entre ativos e disponíveis).
  let distribuido: string | null = null;
  if (action.type === "vendedor" && !configuredSellerId(action)) {
    const dist = await distributeLead(supabase, action);
    if (dist?.status === "sem_vendedor_disponivel") {
      // Ninguém disponível: a Eva oferece aguardar o próximo horário ou seguir com ela, e o fluxo
      // volta para a Eva (o passo é PULADO, sem passar a conversa para humano).
      // Vai como resposta da conversa (a Eva atendendo) e pela faixa transacional flow_crm; se a
      // entrega recusar, o passo fecha do mesmo jeito (PULADO), sem mensagem.
      let sent = false;
      try {
        await deliverTextMessage(
          {
            service: supabase,
            device: await deliveryDevice(supabase, ctx),
            conversationId: ctx.conv.id,
            agentId: ctx.agent.id,
            source: "agent",
            replyScope: "spontaneous",
            idempotencyKey: action.idempotencyKey,
            // Mesma faixa dos outros envios do Flow: só WhatsApp validado, das 8h às 20h.
            transactional: { reason: "flow_crm" as const, origin: "flow" as const },
          },
          ctx.conv.contact_number,
          WAIT_OR_EVA_MESSAGE,
        );
        sent = true;
      } catch {
        sent = false;
      }
      return await finish(supabase, action, "PULADO", "sem_vendedor_disponivel", {
        sent,
        proximoHorario: dist.proximoHorario ?? null,
      });
    }
    if (dist?.vendedorId) distribuido = dist.vendedorId;
  }
  const device = await deliveryDevice(supabase, ctx);
  const result = await handoffConversationInsideEva(supabase, ctx.conv.id, async () => {
    await deliverTextMessage(
      {
        service: supabase,
        device,
        conversationId: ctx.conv.id,
        agentId: ctx.agent.id,
        source: "transfer",
        idempotencyKey: action.idempotencyKey,
      },
      ctx.conv.contact_number,
      IN_EVA_HANDOFF_MESSAGE,
    );
  });
  if (!result.ok) {
    return await finish(supabase, action, "FALHOU", "passagem_recusada");
  }
  const lines = [
    `Flow: ${action.flowName ?? "fluxo"} — ${action.nodeLabel ?? action.nodeId}`,
    action.criterio ? `Motivo: ${criterioLabel(action.criterio)}` : null,
    action.statusCliente ? `Status do cliente: ${action.statusCliente}` : null,
    action.etapa ? `Etapa: ${action.etapa}` : null,
    typeof action.config?.fila === "string" ? `Fila: ${action.config.fila}` : null,
    action.type === "vendedor"
      ? "Pré-monte a proposta; o cliente paga no portal ou no chat."
      : null,
  ].filter(Boolean);
  await appendLeadHandoffNote(supabase, result.lead, lines.join("\n"));
  await finish(supabase, action, "OK", null, {
    sent: true,
    vendedorId: configuredSellerId(action) ?? distribuido,
  });
}

const WAIT_OR_EVA_MESSAGE =
  "Nossos vendedores atendem em horário comercial e agora não há ninguém disponível. Você prefere aguardar o próximo horário e ser atendido por uma pessoa, ou seguir agora comigo, a Eva, que resolvo tudo por aqui? Para não receber mais mensagens, responda SAIR.";

function configuredSellerId(action: Action): string | null {
  const id = action.config?.vendedor_id ?? action.config?.vendedor;
  return typeof id === "string" && id ? id : null;
}

// public.eva_franquia_distribuir_lead (service_role): status atribuido, ja_atribuido,
// sem_vendedor_disponivel ou desligado. Qualquer falha (função ainda ausente, flag desligada)
// mantém o comportamento de antes: segue sem vendedor escolhido.
async function distributeLead(
  supabase: SupabaseClient,
  action: Action,
): Promise<{ status: string; vendedorId?: string; proximoHorario?: string } | null> {
  const { data, error } = await supabase.rpc("eva_franquia_distribuir_lead", {
    p_empresa_id: action.empresaId,
    p_lead_id: action.leadId,
    p_origem: "flow",
  });
  if (error || !data || typeof data !== "object") return null;
  return data as { status: string; vendedorId?: string; proximoHorario?: string };
}

function criterioLabel(value: string) {
  const labels: Record<string, string> = {
    b2b_vidas: "empresa com 5 ou mais vidas",
    pediu_humano: "pediu para falar com uma pessoa",
    reclamacao: "reclamação ou insatisfação",
    revenda: "lead de revenda ou franquia",
    objecao_voltas: "objeção não resolvida em 3 voltas",
    link_nao_pago: "link de pagamento não pago em 48 h",
    voltou_sem_fechar: "voltou 3 vezes sem fechar",
    plano_anual_familia: "plano anual ou família com 4 ou mais vidas",
    sempre: "passo do fluxo",
  };
  return labels[value] ?? value;
}

// Leitura da resposta (nó "intenção"): modelo econômico (ECONOMY_OPENAI_MODEL), saída de uma palavra, sem dados
// pessoais (CPF e números longos são mascarados). Sem chave ou com erro: "outro".
async function classifyIntent(supabase: SupabaseClient, action: Action) {
  let intent = "outro";
  const intentModel = resolveEconomyOpenAiModel();
  const { data: msg } = action.messageId
    ? await supabase.from("messages").select("content").eq("id", action.messageId).maybeSingle()
    : { data: null };
  const key = Deno.env.get("OPENAI_API_KEY");
  const content = String(msg?.content ?? "").slice(0, 600);
  if (key && content.trim()) {
    try {
      const res = await fetch("https://api.openai.com/v1/chat/completions", {
        method: "POST",
        headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          model: intentModel,
          temperature: 0,
          max_tokens: 4,
          messages: [
            {
              role: "system",
              content:
                "Classifique a mensagem de um cliente de plano de saúde por vídeo em UMA palavra: interesse, objecao, preco, humano, sair ou outro. Responda só a palavra.",
            },
            {
              role: "user",
              content: redactCpfCandidatesForModel(content).replace(/\d{6,}/g, "[número]"),
            },
          ],
        }),
        signal: AbortSignal.timeout(10_000),
      });
      if (res.ok) {
        const data = await res.json();
        const word = String(data?.choices?.[0]?.message?.content ?? "")
          .trim()
          .toLowerCase()
          .normalize("NFD")
          .replace(/[^a-z]/g, "");
        if ((INTENTS as readonly string[]).includes(word)) intent = word;
      } else {
        await res.body?.cancel();
      }
    } catch {
      intent = "outro";
    }
  }
  await finish(supabase, action, "OK", null, { intencao: intent, modelo: intentModel });
}
