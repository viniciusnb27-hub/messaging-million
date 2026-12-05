import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createCrmLeadForTransfer } from "../_shared/crmTransfer.ts";
import { deliverTextMessage } from "../_shared/messageDelivery.ts";
import { ProviderError } from "../_shared/whatsappProvider.ts";
import {
  consumeUserRateLimit,
  corsHeaders as secureCorsHeaders,
  createServiceClient,
  createUserClient,
  getDeviceCredentials,
  handlePreflight,
  logEvent,
  readValidatedJson,
  requireGatewayVerifiedServiceRoleToken,
  requireInternalRequest,
  requirePost,
  requireUser,
  z,
  fetchWithTimeout,
} from "../_shared/request-security.ts";
import {
  getPlatformLlmKey,
  PLATFORM_LLM_ENDPOINT,
  PLATFORM_LLM_MODEL,
} from "../_shared/platformLlm.ts";

const requestSchema = z.object({ conversation_id: z.string().uuid() }).strict();

const normalizePhone = (value: string | null | undefined) => (value ?? "").replace(/\D/g, "");

const buildTransferCandidates = (rawNumber: string) => {
  const digits = normalizePhone(rawNumber);
  const candidates = new Set<string>();

  const add = (value: string | null | undefined) => {
    const normalized = normalizePhone(value);
    if (normalized.length >= 10 && normalized.length <= 13) candidates.add(normalized);
  };

  const addBrazilianVariants = (nationalNumber: string, withCountryCode: boolean) => {
    if (nationalNumber.length !== 10 && nationalNumber.length !== 11) return;
    const ddd = nationalNumber.slice(0, 2);
    const local = nationalNumber.slice(2);
    const compose = (localNumber: string) =>
      withCountryCode ? `55${ddd}${localNumber}` : `${ddd}${localNumber}`;

    add(compose(local));
    if (local.length === 9 && local.startsWith("9")) add(compose(local.slice(1)));
    if (local.length === 8) add(compose(`9${local}`));
  };

  add(digits);
  if (digits.startsWith("55")) {
    const national = digits.slice(2);
    addBrazilianVariants(national, true);
    addBrazilianVariants(national, false);
  } else {
    addBrazilianVariants(digits, false);
    addBrazilianVariants(digits, true);
  }

  return Array.from(candidates);
};

const readExistsFlag = (payloadText: string) => {
  try {
    const parsed = JSON.parse(payloadText);
    if (typeof parsed?.exists === "boolean") return parsed.exists;
    if (typeof parsed?.response?.message?.[0]?.exists === "boolean") {
      return parsed.response.message[0].exists;
    }
  } catch {
    return null;
  }
  return null;
};

async function generateConversationSummary(messages: any[]): Promise<string> {
  const apiKey = getPlatformLlmKey();
  const transcript = messages
    .map(
      (message: any) => `${message.role === "user" ? "Lead" : "Agente"}: ${message.content || ""}`,
    )
    .join("\n");

  if (!apiKey) {
    return transcript.split("\n").slice(-10).join("\n");
  }

  try {
    const response = await fetchWithTimeout(
      PLATFORM_LLM_ENDPOINT,
      {
        method: "POST",
        headers: { "Content-Type": "application/json", Authorization: `Bearer ${apiKey}` },
        body: JSON.stringify({
          model: PLATFORM_LLM_MODEL,
          messages: [
            {
              role: "system",
              content: "Você resume conversas de WhatsApp em pt-BR. Seja objetivo.",
            },
            {
              role: "user",
              content:
                "Resuma esta conversa em até 6 linhas destacando: interesse do lead, principais dores/objeções, dados coletados e próximo passo sugerido.\n\n" +
                transcript,
            },
          ],
        }),
      },
      30_000,
    );

    if (!response.ok) {
      logEvent("transfer_summary_ai_failed", { status: response.status });
      return transcript.split("\n").slice(-10).join("\n");
    }

    const json = await response.json();
    return (
      json.choices?.[0]?.message?.content?.trim() || transcript.split("\n").slice(-10).join("\n")
    );
  } catch (error) {
    logEvent("transfer_summary_failed", {
      error_type: error instanceof Error ? error.name : "unknown",
    });
    return transcript.split("\n").slice(-10).join("\n");
  }
}

serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  const corsHeaders = secureCorsHeaders(req);

  try {
    requirePost(req);
    const { conversation_id } = await readValidatedJson(req, requestSchema);
    let internalRequest = false;
    if (req.headers.get("x-eva-internal-secret")) {
      await requireInternalRequest(req);
      internalRequest = true;
    } else {
      try {
        await requireGatewayVerifiedServiceRoleToken(req);
        internalRequest = true;
      } catch {
        internalRequest = false;
      }
    }
    const user = internalRequest ? null : await requireUser(req);

    const userClient = internalRequest ? createServiceClient() : createUserClient(req);
    const { data: allowedConversation } = await userClient
      .from("conversations")
      .select("id")
      .eq("id", conversation_id)
      .maybeSingle();
    if (!allowedConversation) {
      return new Response(JSON.stringify({ error: "Conversation not found" }), {
        status: 404,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const supabase = createServiceClient();
    if (user) {
      await consumeUserRateLimit(supabase, user.id, "transfer-on-pause", 12, 60);
    }

    const { data: conversation, error: conversationError } = await supabase
      .from("conversations")
      .select("*, agents(*, agent_config(*)), devices(id, provider, instance_name, status)")
      .eq("id", conversation_id)
      .maybeSingle();

    if (conversationError) throw conversationError;
    if (!conversation) {
      return new Response(JSON.stringify({ error: "conversation not found" }), {
        status: 404,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    if (conversation.status === "transferred") {
      return new Response(JSON.stringify({ ok: true, skipped: "already_transferred" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const agent: any = conversation.agents;
    const config: any = agent?.agent_config?.[0];
    const publicDevice: any = conversation.devices;

    if ((agent?.transfer_trigger || "after_all_questions") !== "on_pause") {
      return new Response(JSON.stringify({ ok: true, skipped: "trigger_not_on_pause" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    if (!agent?.transfer_number || !publicDevice) {
      return new Response(JSON.stringify({ ok: true, skipped: "no_transfer_number_or_device" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const device = {
      ...publicDevice,
      ...(await getDeviceCredentials(supabase, publicDevice.id)),
    };

    const { data: messages } = await supabase
      .from("messages")
      .select("role, content")
      .eq("conversation_id", conversation_id)
      .order("created_at", { ascending: true });

    const userMessages = (messages || []).filter((message: any) => message.role === "user");
    const questions = (config?.qualification_questions as any[]) || [];

    let questionsAndAnswers = "";
    questions.forEach((question: any, index: number) => {
      const offset = agent.type === "prospecting" ? 1 : 0;
      const answer = userMessages[index + offset];
      questionsAndAnswers += `*${index + 1}. ${question.question}*\n→ ${answer?.content || "Não respondida"}\n`;
    });

    const template = config?.transfer_summary_template;
    const needsSummary = !template || template.includes("{{resumo_conversa}}");
    const summaryExcerpt = needsSummary ? await generateConversationSummary(messages || []) : "";

    let summary: string;
    if (template) {
      summary = template
        .replace(/\{\{nome_contato\}\}/g, conversation.contact_name || "Não informado")
        .replace(/\{\{telefone\}\}/g, conversation.contact_number || "")
        .replace(
          /\{\{data\}\}/g,
          new Date().toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" }),
        )
        .replace(/\{\{agente\}\}/g, agent.name || "")
        .replace(/\{\{resumo_conversa\}\}/g, summaryExcerpt);

      questions.forEach((question: any, index: number) => {
        const number = index + 1;
        const offset = agent.type === "prospecting" ? 1 : 0;
        const answer = userMessages[index + offset];
        summary = summary
          .replace(new RegExp(`\\{\\{pergunta_${number}\\}\\}`, "g"), question.question || "")
          .replace(
            new RegExp(`\\{\\{resposta_${number}\\}\\}`, "g"),
            answer?.content || "Não respondida",
          );
      });

      summary = summary.replace(/\{\{perguntas_respostas\}\}/g, questionsAndAnswers.trim());
    } else {
      summary = "*Atendimento pausado - transferência* ⏸️\n\n";
      summary += `*Nome:* ${conversation.contact_name || "Não informado"}\n`;
      summary += `*Telefone:* ${conversation.contact_number}\n`;
      summary += `*Data:* ${new Date().toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" })}\n`;
      summary += `*Agente:* ${agent.name}\n\n`;
      summary += `*Resumo da conversa:*\n${summaryExcerpt}\n\n`;
      if (questionsAndAnswers) summary += `*Respostas do lead:*\n${questionsAndAnswers}`;
    }

    const candidates = buildTransferCandidates(agent.transfer_number);
    let transferred = false;

    for (const candidate of candidates) {
      try {
        const result = await deliverTextMessage(
          {
            service: supabase,
            device,
            conversationId: conversation_id,
            agentId: agent?.id ?? null,
            source: "transfer",
            idempotencyKey: `transfer:${conversation_id}:${candidate}`,
            persistMessage: false,
            auditContent: "[Resumo de transferência enviado ao atendimento humano]",
          },
          candidate,
          summary,
        );
        const exists = readExistsFlag(JSON.stringify(result.raw));
        if (result.ok && exists !== false) {
          transferred = true;
          logEvent("transfer_on_pause_provider_confirmed", { conversation_id });
          break;
        }
        if (exists === false) {
          logEvent("transfer_on_pause_destination_not_found", { conversation_id });
        }
      } catch (error) {
        logEvent("transfer_send_attempt_failed", {
          conversation_id,
          error_type: error instanceof Error ? error.name : "unknown",
        });
        if (error instanceof ProviderError && error.outcome === "unknown") break;
      }
    }

    if (transferred) {
      const { error: updateError } = await supabase
        .from("conversations")
        .update({ status: "transferred" })
        .eq("id", conversation_id);
      if (updateError) throw updateError;
      await createCrmLeadForTransfer(supabase, conversation_id);
    }

    return new Response(JSON.stringify({ ok: true, transferred }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (error) {
    logEvent("transfer_on_pause_failed", {
      error_type: error instanceof Error ? error.name : "unknown",
    });
    return new Response(JSON.stringify({ error: "Não foi possível concluir a transferência" }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
