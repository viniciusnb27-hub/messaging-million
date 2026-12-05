import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  HttpError,
  consumeUserRateLimit,
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import {
  deriveBrazilianGeography,
  normalizeEmail,
  plainTextFromHtml,
  renderEmailTemplate,
} from "../_shared/email-delivery.ts";

const DEFAULT_FROM_EMAIL = "comunicacao@mail.yattatecnologia.com";

const recipientSchema = z.object({
  email: z.string().trim().min(3).max(320),
  name: z.string().trim().max(160).optional(),
  phone: z.string().trim().max(32).optional(),
  custom_vars: z.record(z.string(), z.string()).default({}),
});

const inputSchema = z.object({
  action: z.enum([
    "overview",
    "save_template",
    "delete_template",
    "create_campaign",
    "import_recipients",
    "start_campaign",
    "control_campaign",
    "send_test",
    "resolve_delivery",
  ]),
  template_id: z.string().uuid().optional(),
  campaign_id: z.string().uuid().optional(),
  outbox_id: z.string().uuid().optional(),
  name: z.string().trim().max(160).optional(),
  description: z.string().trim().max(500).optional(),
  category: z.enum(["marketing", "transactional"]).optional(),
  topic: z.string().trim().min(1).max(80).optional(),
  subject_template: z.string().trim().max(250).optional(),
  html_template: z.string().trim().max(200000).optional(),
  text_template: z.string().trim().max(200000).optional(),
  from_name: z.string().trim().max(120).optional(),
  from_email: z.string().trim().max(320).optional(),
  reply_to: z.string().trim().max(320).optional(),
  scheduled_at: z.string().datetime().optional(),
  rate_per_minute: z.number().int().min(1).max(600).optional(),
  contacts: z.array(recipientSchema).min(1).max(250).optional(),
  consent_source: z.string().trim().min(3).max(240).optional(),
  consented_at: z.string().datetime().optional(),
  control_action: z.enum(["pause", "cancel"]).optional(),
  test_email: z.string().trim().max(320).optional(),
  resolution: z.enum(["mark_accepted", "retry", "cancel"]).optional(),
});

type EmailTemplate = {
  id: string;
  user_id: string;
  name: string;
  category: "marketing" | "transactional";
  subject_template: string;
  html_template: string;
  text_template: string | null;
};

type EmailCampaign = {
  id: string;
  empresa_id: string;
  user_id: string;
  name: string;
  category: "marketing" | "transactional";
  topic: string;
  from_name: string;
  from_email: string;
  reply_to: string | null;
  subject_template: string;
  html_template: string;
  text_template: string | null;
};

function requireValue(value: string | undefined, field: string): string {
  const normalized = value?.trim();
  if (!normalized) throw new HttpError(400, "invalid_payload", `${field} é obrigatório.`);
  return normalized;
}

function normalizeSender(value: string | undefined, field: string): string {
  const email = normalizeEmail(requireValue(value, field));
  if (!email) throw new HttpError(400, "invalid_payload", `${field} é inválido.`);
  return email;
}

async function ownedTemplate(
  service: ReturnType<typeof createServiceClient>,
  templateId: string,
  userId: string,
) {
  const { data, error } = await service
    .from("email_templates")
    .select("id, user_id, name, category, subject_template, html_template, text_template")
    .eq("id", templateId)
    .eq("user_id", userId)
    .maybeSingle();
  if (error) throw error;
  if (!data) throw new HttpError(404, "not_found", "Modelo de e-mail não encontrado.");
  return data as EmailTemplate;
}

async function ownedCampaign(
  service: ReturnType<typeof createServiceClient>,
  campaignId: string,
  userId: string,
) {
  const { data, error } = await service
    .from("email_campaigns")
    .select(
      "id, empresa_id, user_id, name, category, topic, from_name, from_email, reply_to, subject_template, html_template, text_template",
    )
    .eq("id", campaignId)
    .eq("user_id", userId)
    .maybeSingle();
  if (error) throw error;
  if (!data) throw new HttpError(404, "not_found", "Campanha de e-mail não encontrada.");
  const { data: membership, error: membershipError } = await service
    .from("crm_empresa_members")
    .select("user_id")
    .eq("empresa_id", data.empresa_id)
    .eq("user_id", userId)
    .eq("active", true)
    .maybeSingle();
  if (membershipError) {
    throw new HttpError(
      503,
      "operation_authorization_unavailable",
      "Não foi possível validar o acesso à campanha.",
    );
  }
  if (!membership) throw new HttpError(404, "not_found", "Campanha de e-mail não encontrada.");
  return data as EmailCampaign;
}

function testRecipientAllowlist(): Set<string> {
  return new Set(
    (Deno.env.get("EVA_EMAIL_TEST_RECIPIENTS") ?? "")
      .split(",")
      .map((value) => normalizeEmail(value))
      .filter((value): value is string => Boolean(value)),
  );
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, inputSchema);
    const service = createServiceClient();
    const userClient = createUserClient(request);

    if (input.action === "overview") {
      const { data, error } = await userClient.rpc("get_email_campaign_overview");
      if (error) throw error;
      return jsonResponse(request, 200, { overview: data ?? {} });
    }

    if (input.action === "save_template") {
      await consumeUserRateLimit(service, user.id, "email_template_write", 20, 60);
      const name = requireValue(input.name, "Nome do modelo");
      const category = input.category ?? "marketing";
      const subjectTemplate = requireValue(input.subject_template, "Assunto");
      const htmlTemplate = requireValue(input.html_template, "Conteúdo HTML");
      const payload = {
        user_id: user.id,
        name,
        description: input.description?.trim() || null,
        category,
        subject_template: subjectTemplate,
        html_template: htmlTemplate,
        text_template: input.text_template?.trim() || plainTextFromHtml(htmlTemplate),
        active: true,
      };

      if (input.template_id) {
        await ownedTemplate(service, input.template_id, user.id);
        const { data, error } = await service
          .from("email_templates")
          .update(payload)
          .eq("id", input.template_id)
          .eq("user_id", user.id)
          .select()
          .single();
        if (error) throw error;
        logEvent("email_template_updated", { user_id: user.id, template_id: input.template_id });
        return jsonResponse(request, 200, { template: data });
      }

      const { data, error } = await service
        .from("email_templates")
        .insert(payload)
        .select()
        .single();
      if (error) throw error;
      logEvent("email_template_created", { user_id: user.id, template_id: data.id });
      return jsonResponse(request, 201, { template: data });
    }

    if (input.action === "delete_template") {
      const templateId = requireValue(input.template_id, "Modelo");
      await ownedTemplate(service, templateId, user.id);
      const { error } = await service
        .from("email_templates")
        .update({ active: false })
        .eq("id", templateId)
        .eq("user_id", user.id);
      if (error) throw error;
      logEvent("email_template_archived", { user_id: user.id, template_id: templateId });
      return jsonResponse(request, 200, { archived: true });
    }

    if (input.action === "create_campaign") {
      await consumeUserRateLimit(service, user.id, "email_campaign_write", 10, 60);
      const category = input.category ?? "marketing";
      const template = input.template_id
        ? await ownedTemplate(service, input.template_id, user.id)
        : null;
      if (template && template.category !== category) {
        throw new HttpError(
          400,
          "invalid_payload",
          "O tipo da campanha deve corresponder ao modelo.",
        );
      }
      const subjectTemplate = input.subject_template?.trim() || template?.subject_template;
      const htmlTemplate = input.html_template?.trim() || template?.html_template;
      const textTemplate = input.text_template?.trim() || template?.text_template || undefined;
      const fromEmail = normalizeSender(input.from_email ?? DEFAULT_FROM_EMAIL, "Remetente");
      if (fromEmail !== DEFAULT_FROM_EMAIL) {
        throw new HttpError(
          400,
          "invalid_sender",
          "O remetente precisa usar comunicacao@mail.yattatecnologia.com.",
        );
      }
      const replyTo = input.reply_to?.trim()
        ? normalizeSender(input.reply_to, "Responder para")
        : null;
      const { data, error } = await service
        .from("email_campaigns")
        .insert({
          user_id: user.id,
          template_id: template?.id ?? null,
          name: requireValue(input.name, "Nome da campanha"),
          category,
          topic: input.topic?.trim() || "marketing",
          status: input.scheduled_at ? "scheduled" : "draft",
          from_name: input.from_name?.trim() || "EVA",
          from_email: fromEmail,
          reply_to: replyTo,
          subject_template: requireValue(subjectTemplate, "Assunto"),
          html_template: requireValue(htmlTemplate, "Conteúdo HTML"),
          text_template:
            textTemplate || plainTextFromHtml(requireValue(htmlTemplate, "Conteúdo HTML")),
          scheduled_at: input.scheduled_at ?? null,
          rate_per_minute: input.rate_per_minute ?? 60,
        })
        .select()
        .single();
      if (error) throw error;
      logEvent("email_campaign_created", { user_id: user.id, campaign_id: data.id, category });
      return jsonResponse(request, 201, { campaign: data });
    }

    if (input.action === "import_recipients") {
      await consumeUserRateLimit(service, user.id, "email_recipient_import", 20, 60);
      const campaignId = requireValue(input.campaign_id, "Campanha");
      const campaign = await ownedCampaign(service, campaignId, user.id);
      const contacts = input.contacts ?? [];
      if (contacts.length === 0)
        throw new HttpError(400, "invalid_payload", "Informe pelo menos um destinatário.");
      if (campaign.category === "marketing" && (!input.consent_source || !input.consented_at)) {
        throw new HttpError(
          400,
          "marketing_consent_required",
          "Campanhas de marketing exigem origem e data de consentimento.",
        );
      }

      const consentedAt = input.consented_at ? new Date(input.consented_at).toISOString() : null;
      if (consentedAt && Number.isNaN(new Date(consentedAt).getTime())) {
        throw new HttpError(400, "invalid_payload", "A data de consentimento é inválida.");
      }

      const uniqueContacts = new Map<string, (typeof contacts)[number]>();
      const invalidEmails: string[] = [];
      let invalidCount = 0;
      for (const contact of contacts) {
        const email = normalizeEmail(String(contact.email ?? ""));
        if (!email) {
          invalidCount += 1;
          if (invalidEmails.length < 50)
            invalidEmails.push(String(contact.email ?? "").slice(0, 120));
          continue;
        }
        uniqueContacts.set(email, contact);
      }
      if (uniqueContacts.size === 0) {
        return jsonResponse(request, 201, {
          received: contacts.length,
          imported: 0,
          duplicates: 0,
          invalid: invalidCount,
          invalid_emails: invalidEmails,
        });
      }

      const rows = [...uniqueContacts.entries()].map(([email, contact]) => {
        const geography = deriveBrazilianGeography(contact.phone);
        return {
          campaign_id: campaignId,
          email,
          name: contact.name?.trim() || null,
          phone: contact.phone?.trim() || null,
          ddd: geography.ddd,
          state: geography.state,
          macro_region: geography.macroRegion,
          custom_vars: contact.custom_vars,
          consent_source: campaign.category === "marketing" ? input.consent_source?.trim() : null,
          consented_at: campaign.category === "marketing" ? consentedAt : null,
        };
      });

      // Recheck membership under the same transaction as both writes: an earlier
      // Edge lookup is not authorization after a concurrent membership revocation.
      const { data, error } = await service.rpc("eva_import_email_campaign_recipients", {
        p_campaign_id: campaignId,
        p_user_id: user.id,
        p_rows: rows,
      });
      if (error) throw error;
      const inserted = data?.inserted;
      if (!Number.isInteger(inserted) || inserted < 0 || inserted > rows.length) {
        throw new HttpError(
          503,
          "import_result_unavailable",
          "Não foi possível confirmar a importação.",
        );
      }
      logEvent("email_recipients_imported", {
        user_id: user.id,
        campaign_id: campaignId,
        received: contacts.length,
        inserted,
      });
      return jsonResponse(request, 201, {
        received: contacts.length,
        imported: inserted,
        duplicates: Math.max(0, uniqueContacts.size - inserted),
        in_batch_duplicates: Math.max(0, contacts.length - invalidCount - uniqueContacts.size),
        invalid: invalidCount,
        invalid_emails: invalidEmails,
      });
    }

    if (input.action === "start_campaign") {
      const campaignId = requireValue(input.campaign_id, "Campanha");
      await ownedCampaign(service, campaignId, user.id);
      const { data, error } = await userClient.rpc("start_email_campaign", {
        p_campaign_id: campaignId,
      });
      if (error) throw error;
      logEvent("email_campaign_started", { user_id: user.id, campaign_id: campaignId });
      return jsonResponse(request, 200, { campaign: data });
    }

    if (input.action === "control_campaign") {
      const campaignId = requireValue(input.campaign_id, "Campanha");
      const action = input.control_action;
      if (!action) throw new HttpError(400, "invalid_payload", "Ação de campanha é obrigatória.");
      await ownedCampaign(service, campaignId, user.id);
      const { data, error } = await userClient.rpc("control_email_campaign", {
        p_campaign_id: campaignId,
        p_action: action,
      });
      if (error) throw error;
      logEvent("email_campaign_controlled", { user_id: user.id, campaign_id: campaignId, action });
      return jsonResponse(request, 200, { campaign: data });
    }

    if (input.action === "send_test") {
      await consumeUserRateLimit(service, user.id, "email_test_send", 10, 60);
      const campaignId = requireValue(input.campaign_id, "Campanha");
      const campaign = await ownedCampaign(service, campaignId, user.id);
      const email = normalizeEmail(requireValue(input.test_email, "E-mail de teste"));
      if (!email) throw new HttpError(400, "invalid_payload", "E-mail de teste inválido.");
      const allowlist = testRecipientAllowlist();
      if (allowlist.size === 0 || !allowlist.has(email)) {
        throw new HttpError(
          409,
          "test_recipient_not_allowed",
          "Este e-mail não está autorizado para testes. Configure EVA_EMAIL_TEST_RECIPIENTS.",
        );
      }

      const recipient = {
        email,
        name: "Contato de teste",
        customVars: { campanha: campaign.name },
      };
      const subject = renderEmailTemplate(campaign.subject_template, recipient);
      const htmlContent = renderEmailTemplate(campaign.html_template, recipient);
      const textContent = renderEmailTemplate(
        campaign.text_template || plainTextFromHtml(campaign.html_template),
        recipient,
      );
      const { data, error } = await service.rpc("eva_enqueue_email_campaign_test", {
        p_campaign_id: campaignId,
        p_user_id: user.id,
        p_recipient_email: email,
        p_subject: subject,
        p_html_content: htmlContent,
        p_text_content: textContent,
        p_idempotency_key: `email-test:${campaignId}:${crypto.randomUUID()}`,
      });
      if (error) throw error;
      logEvent("email_test_queued", {
        user_id: user.id,
        campaign_id: campaignId,
        outbox_id: data.id,
      });
      return jsonResponse(request, 202, { delivery: data });
    }

    if (input.action === "resolve_delivery") {
      const outboxId = requireValue(input.outbox_id, "Entrega");
      const resolution = input.resolution;
      if (!resolution) throw new HttpError(400, "invalid_payload", "Resolução é obrigatória.");
      const { data, error } = await userClient.rpc("resolve_email_delivery", {
        p_outbox_id: outboxId,
        p_resolution: resolution,
      });
      if (error) throw error;
      logEvent("email_delivery_resolved", { user_id: user.id, outbox_id: outboxId, resolution });
      return jsonResponse(request, 200, { delivery: data });
    }

    throw new HttpError(400, "invalid_action", "Ação não suportada.");
  } catch (error) {
    logEvent("email_campaign_request_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
