import { getEconomyOpenAiModel, withEconomyModelFallback } from "../_shared/openai-economy.ts";
import { loadReportScope, type ScopeClient } from "./scope.ts";
// Generate an "Advanced AI Report" using OpenAI (GPT) directly.
// Aggregates prospection + conversation data for the user and asks GPT for a
// diagnostic report in Portuguese, saving the result in public.ai_reports.

import {
  consumeUserRateLimit,
  corsHeaders,
  createServiceClient,
  handlePreflight,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const requestSchema = z
  .object({
    scope: z
      .array(z.enum(["prospection", "conversations"]))
      .min(1)
      .max(2)
      .optional(),
    periodStart: z.string().trim().max(64).optional(),
    periodEnd: z.string().trim().max(64).optional(),
    title: z.string().trim().max(160).optional(),
    model: z.string().max(64).optional(), // ignorado: o modelo vem da politica economica
  })
  .strict();

function json(request: Request, body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders(request), "Content-Type": "application/json" },
  });
}

function normalizePhone(raw: string | null | undefined): string {
  const digits = (raw ?? "").replace(/\D/g, "");
  // Only an old mobile (6-9) gains the 9; a landline would become somebody else.
  if (/^55\d{2}[6-9]\d{7}$/.test(digits)) {
    return digits.slice(0, 4) + "9" + digits.slice(4);
  }
  return digits;
}

function maskContact(name: string | null, number: string | null): string {
  if (name && name.trim()) {
    const parts = name.trim().split(/\s+/);
    return parts[0] + (parts[1] ? " " + parts[1][0].toUpperCase() + "." : "");
  }
  const d = (number ?? "").replace(/\D/g, "");
  return d.length >= 4 ? `Lead ****${d.slice(-4)}` : "Lead";
}

Deno.serve(async (req) => {
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    requirePost(req);
    const OPENAI_API_KEY = Deno.env.get("OPENAI_API_KEY");
    if (!OPENAI_API_KEY) return json(req, { error: "Relatórios de IA não configurados" }, 500);

    const user = await requireUser(req);
    const body = await readValidatedJson(req, requestSchema);
    const scope: string[] =
      Array.isArray(body.scope) && body.scope.length
        ? body.scope
        : ["prospection", "conversations"];
    const periodStart = new Date(body.periodStart ?? Date.now() - 30 * 24 * 3600 * 1000);
    const periodEnd = new Date(body.periodEnd ?? Date.now());
    const title: string =
      (body.title && String(body.title).trim()) ||
      `Relatório IA — ${periodStart.toLocaleDateString("pt-BR")} a ${periodEnd.toLocaleDateString("pt-BR")}`;
    const model: string = getEconomyOpenAiModel();

    const admin = createServiceClient();
    await consumeUserRateLimit(admin, user.id, "ai-report-openai", 4, 60);

    // 1. Insert the record as "processing" so the UI can already show it in history
    const { data: reportRow, error: insertErr } = await admin
      .from("ai_reports")
      .insert({
        user_id: user.id,
        title,
        period_start: periodStart.toISOString(),
        period_end: periodEnd.toISOString(),
        scope,
        model,
        status: "processing",
      })
      .select()
      .single();
    if (insertErr || !reportRow) {
      logEvent("ai_report_insert_failed", {
        error_type: insertErr instanceof Error ? insertErr.name : "database_error",
      });
      return json(req, { error: "Falha ao criar registro do relatório" }, 500);
    }

    const reportId = reportRow.id as string;

    // Wrap the rest so we can persist failures
    const finalize = async (patch: Record<string, unknown>) => {
      await admin.from("ai_reports").update(patch).eq("id", reportId);
    };

    try {
      const fromIso = periodStart.toISOString();
      const toIso = periodEnd.toISOString();

      // ---------- Escopo do usuário: agentes, campanhas e contatos (paginado; erro = falha) ----------
      const reportScope = await loadReportScope(admin as unknown as ScopeClient, {
        userId: user.id,
        campaignsSince: new Date(periodStart.getTime() - 30 * 24 * 3600 * 1000).toISOString(),
        fromIso,
        toIso,
      });
      const agentsList = reportScope.agents;
      const agentIds = agentsList.map((a) => a.id);
      const campaigns = reportScope.campaigns;
      const blastContacts = reportScope.blastContacts;

      const campaignById = new Map<string, any>();
      (campaigns ?? []).forEach((c: any) => campaignById.set(c.id, c));

      const prospectedPhones = new Set<string>();
      const perCampaign: Record<string, number> = {};
      const perHour = new Array(24).fill(0);
      for (const bc of blastContacts ?? []) {
        prospectedPhones.add(normalizePhone(bc.phone));
        perCampaign[bc.campaign_id] = (perCampaign[bc.campaign_id] ?? 0) + 1;
        if (bc.sent_at) {
          const d = new Date(bc.sent_at);
          // Approx America/Sao_Paulo (UTC-3)
          const h = (d.getUTCHours() - 3 + 24) % 24;
          perHour[h]++;
        }
      }

      // ---------- Conversations tied to this user's agents ----------
      let convsRaw: any[] = [];
      if (agentIds.length) {
        const { data, error: convsError } = await admin
          .from("conversations")
          .select(
            "id, agent_id, contact_name, contact_number, status, agent_paused, clinic_account_created, created_at, last_message_at",
          )
          .in("agent_id", agentIds)
          .gte("created_at", fromIso)
          .lte("created_at", toIso)
          .order("created_at", { ascending: false })
          .limit(800);
        if (convsError) throw convsError;
        convsRaw = data ?? [];
      }

      const responsesFromProspects = convsRaw.filter((c) =>
        prospectedPhones.has(normalizePhone(c.contact_number)),
      );
      const clinicAccounts = convsRaw.filter((c) => c.clinic_account_created).length;

      // Sample conversations (mix of created accounts, transferred, longer ones, abandoned)
      const sortedByLast = [...convsRaw].sort(
        (a, b) =>
          new Date(b.last_message_at ?? b.created_at).getTime() -
          new Date(a.last_message_at ?? a.created_at).getTime(),
      );
      const sampleConvs = [
        ...convsRaw.filter((c) => c.clinic_account_created).slice(0, 8),
        ...convsRaw
          .filter((c) => c.status === "transferred" && !c.clinic_account_created)
          .slice(0, 8),
        ...sortedByLast.slice(0, 20),
      ];
      const sampleIds = Array.from(new Set(sampleConvs.map((c) => c.id))).slice(0, 35);

      let msgsRaw: any[] = [];
      if (sampleIds.length) {
        const { data, error: msgsError } = await admin
          .from("messages")
          .select("conversation_id, role, content, created_at")
          .in("conversation_id", sampleIds)
          .order("created_at", { ascending: true })
          .limit(6000);
        if (msgsError) throw msgsError;
        msgsRaw = data ?? [];
      }
      const msgsByConv = new Map<string, any[]>();
      for (const m of msgsRaw) {
        if (!msgsByConv.has(m.conversation_id)) msgsByConv.set(m.conversation_id, []);
        msgsByConv.get(m.conversation_id)!.push(m);
      }

      const transcripts = sampleIds
        .map((id) => {
          const c = convsRaw.find((x) => x.id === id)!;
          const msgs = (msgsByConv.get(id) ?? []).slice(0, 30);
          const tag = c.clinic_account_created
            ? "[CONTA_CRIADA]"
            : c.status === "transferred"
              ? "[TRANSFERIDA]"
              : "[EM_ANDAMENTO/PERDIDA]";
          const header = `${tag} contato=${maskContact(c.contact_name, c.contact_number)} msgs=${msgs.length}`;
          const lines = msgs.map((m: any) => {
            const who =
              m.role === "user" ? "LEAD" : m.role === "assistant" ? "IA" : m.role.toUpperCase();
            const txt = (m.content ?? "").replace(/\s+/g, " ").trim().slice(0, 400);
            return `${who}: ${txt}`;
          });
          return `### ${header}\n${lines.join("\n")}`;
        })
        .join("\n\n")
        .slice(0, 90000);

      const totalProspected = prospectedPhones.size;
      const totalResponses = new Set(
        responsesFromProspects.map((c) => normalizePhone(c.contact_number)),
      ).size;
      const replyRate =
        totalProspected > 0 ? Math.round((totalResponses / totalProspected) * 1000) / 10 : 0;
      const conversionRate =
        totalResponses > 0 ? Math.round((clinicAccounts / totalResponses) * 1000) / 10 : 0;
      const peakHour = perHour.indexOf(Math.max(...perHour));

      const inputSummary = {
        period: { from: fromIso, to: toIso },
        prospection: {
          total_prospected: totalProspected,
          campaigns: Object.entries(perCampaign).map(([id, n]) => ({
            campaign: campaignById.get(id)?.name ?? id,
            sent: n,
          })),
          peak_hour_brt: peakHour,
          hour_distribution: perHour,
        },
        responses: {
          total_responses_unique: totalResponses,
          reply_rate_pct: replyRate,
          clinic_accounts_created: clinicAccounts,
          conversion_rate_pct: conversionRate,
          conversations_sampled: sampleIds.length,
        },
      };

      // ---------- Prompt ----------
      const systemPrompt = `Você é um analista sênior de operações de vendas via WhatsApp com prospecção fria por IA.
Sua tarefa: produzir um RELATÓRIO EXECUTIVO honesto, específico e acionável, em português do Brasil,
sobre a operação de um cliente. Foque em: (1) diagnóstico de prospecção fria (volume, horários, taxas, listas),
(2) análise qualitativa das conversas (o que a IA faz bem, onde falha, objeções recorrentes, oportunidades).

Formato de saída: Markdown com seções fixas nesta ordem exata:
# Resumo executivo
## Diagnóstico da prospecção fria
## Análise das conversas
### Pontos fortes da IA
### Pontos fracos e riscos
### Objeções recorrentes
## Recomendações acionáveis (priorizadas)
## Próximos passos

Regras:
- Seja específico, cite padrões observados; não invente números absolutos que não estejam no input.
- Não cite nomes ou telefones de leads.
- Tom direto, sem floreios, sem elogios vazios.
- Recomendações devem ter prioridade (Alta/Média/Baixa) e impacto esperado.`;

      const userPrompt = `PERÍODO: ${fromIso.slice(0, 10)} a ${toIso.slice(0, 10)}
ESCOPO SOLICITADO: ${scope.join(", ")}

MÉTRICAS AGREGADAS (já calculadas):
${JSON.stringify(inputSummary, null, 2)}

AMOSTRA DE ${sampleIds.length} CONVERSAS (rotuladas):

${transcripts || "(sem conversas no período)"}`;

      // ---------- OpenAI call ----------
      const aiRes = await withEconomyModelFallback(fetch)(
        "https://api.openai.com/v1/chat/completions",
        {
          method: "POST",
          headers: {
            Authorization: `Bearer ${OPENAI_API_KEY}`,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({
            model,
            messages: [
              { role: "system", content: systemPrompt },
              { role: "user", content: userPrompt },
            ],
            temperature: 0.4,
          }),
        },
      );

      if (!aiRes.ok) {
        logEvent("ai_report_openai_failed", { status: aiRes.status });
        let msg = `OpenAI ${aiRes.status}`;
        if (aiRes.status === 401)
          msg = "Chave OpenAI inválida (401). Verifique o secret OPENAI_API_KEY.";
        else if (aiRes.status === 429)
          msg = "Rate limit ou cota excedida na OpenAI (429). Verifique créditos na plataforma.";
        else if (aiRes.status === 402) msg = "Sem créditos na OpenAI (402).";
        else msg = `OpenAI indisponível (${aiRes.status}). Tente novamente em instantes.`;
        await finalize({ status: "failed", error: msg, input_summary: inputSummary });
        return json(req, { id: reportId, error: msg }, 502);
      }

      const aiJson = await aiRes.json();
      const content: string = aiJson?.choices?.[0]?.message?.content ?? "";
      const usage = aiJson?.usage ?? null;

      await finalize({
        status: "ready",
        output_markdown: content,
        input_summary: inputSummary,
        token_usage: usage,
      });

      return json(req, { id: reportId, status: "ready" });
    } catch (inner: any) {
      logEvent("ai_report_openai_processing_failed", {
        error_type: inner instanceof Error ? inner.name : "unknown",
      });
      const message = "Não foi possível gerar o relatório agora";
      await finalize({ status: "failed", error: message });
      return json(req, { id: reportId, error: message }, 500);
    }
  } catch (e: any) {
    logEvent("ai_report_openai_failed", {
      error_type: e instanceof Error ? e.name : "unknown",
    });
    return json(req, { error: "Não foi possível gerar o relatório agora" }, 500);
  }
});
