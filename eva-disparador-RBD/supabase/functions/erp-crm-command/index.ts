import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const inputSchema = z.object({
  empresa_id: z.string().uuid(),
  lead_id: z.string().uuid(),
  action: z.enum(["opportunity", "close_sale", "start_trial", "convert_trial"]),
  product_code: z.string().trim().min(1).max(120),
  product_name: z.string().trim().min(1).max(200),
  amount: z.number().finite().nonnegative(),
  quantity: z.number().int().positive().max(100000).default(1),
  contact_email: z.string().trim().email().max(320).optional(),
  document: z.string().trim().max(32).optional(),
  company_name: z.string().trim().max(200).optional(),
  force_retry: z.boolean().optional(),
});

type QueueResult = {
  outbox_id: string;
  outbox_status: string;
  attempts: number;
  queued: boolean;
  idempotent: boolean;
};

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, inputSchema);
    const db = createServiceClient();

    const { data: effectAllowed, error: effectError } = await db.rpc(
      "eva_external_effect_allowed",
      {
        p_effect: "erp",
        p_empresa_id: input.empresa_id,
      },
    );
    if (effectError) {
      throw new HttpError(
        503,
        "external_effect_guard_unavailable",
        "Não foi possível validar a integração ERP.",
      );
    }
    if (effectAllowed !== true) {
      throw new HttpError(
        423,
        "external_effect_disabled",
        "Integração ERP desabilitada. Ative-a manualmente antes de enviar comandos.",
      );
    }

    const { data: lead, error: leadError } = await db
      .from("crm_leads")
      .select("id,empresa_id,contact_name,contact_number,conversation_id,assigned_seller_id,notes")
      .eq("id", input.lead_id)
      .eq("empresa_id", input.empresa_id)
      .maybeSingle();
    if (leadError) throw leadError;
    if (!lead) throw new HttpError(404, "lead_not_found", "Lead não encontrado.");

    const { data: membership, error: membershipError } = await db
      .from("crm_empresa_members")
      .select("role,permissions")
      .eq("empresa_id", input.empresa_id)
      .eq("user_id", user.id)
      .eq("active", true)
      .maybeSingle();
    if (membershipError) throw membershipError;

    const roles = new Set([
      "admin",
      "operator",
      "c_level",
      "sales_manager",
      "franchise_manager",
      "supervisor",
    ]);
    const permissions =
      membership?.permissions && typeof membership.permissions === "object"
        ? (membership.permissions as Record<string, unknown>)
        : {};
    if (
      !membership ||
      !(
        lead.assigned_seller_id === user.id ||
        roles.has(membership.role) ||
        permissions["erp:write"] === true
      )
    ) {
      throw new HttpError(403, "forbidden", "Você não pode integrar este lead.");
    }

    if (input.action !== "opportunity" && (!input.contact_email || !input.document)) {
      throw new HttpError(
        422,
        "commercial_identity_required",
        "E-mail e documento são obrigatórios para trial ou fechamento.",
      );
    }

    const cents = Math.round(input.amount * 100);
    const payload =
      input.action === "opportunity"
        ? {
            customerExternalId: lead.id,
            conversationExternalId: lead.conversation_id,
            sellerExternalId: lead.assigned_seller_id,
            productCode: input.product_code,
            estimatedValueCents: cents,
            lives: input.quantity,
            qualificationNotes: lead.notes,
            status: "qualified",
            metadata: { sourceSystem: "eva_crm", productName: input.product_name },
          }
        : input.action === "convert_trial"
          ? {
              productCode: input.product_code,
              valueCents: cents,
              lives: input.quantity,
              productSnapshot: { name: input.product_name },
              metadata: { sourceSystem: "eva_crm" },
            }
          : {
              externalId: lead.id,
              customerExternalId: lead.id,
              opportunityExternalId: lead.id,
              productCode: input.product_code,
              valueCents: cents,
              lives: input.quantity,
              sellerExternalId: lead.assigned_seller_id,
              productSnapshot: { name: input.product_name },
              metadata: {
                sourceSystem: "eva_crm",
                conversationExternalId: lead.conversation_id,
              },
              saleType: input.action === "start_trial" ? "trial" : "subscription",
              ...(input.action === "start_trial"
                ? {
                    trialExpiresAt: new Date(Date.now() + 14 * 24 * 60 * 60 * 1000).toISOString(),
                  }
                : {}),
            };

    const { data, error } = await db.rpc("enqueue_erp_integration_outbox_for_service", {
      p_empresa_id: input.empresa_id,
      p_lead_id: lead.id,
      p_action: input.action,
      p_idempotency_key: `crm:${input.empresa_id}:${lead.id}:${input.action}`,
      p_payload: payload,
      p_created_by: user.id,
      p_product_code: input.product_code,
      p_product_name: input.product_name,
      p_amount: input.amount,
      p_quantity: input.quantity,
      p_contact_email: input.contact_email ?? null,
      p_document: input.document ?? null,
      p_company_name: input.company_name ?? null,
      p_force_retry: input.force_retry ?? false,
    });
    if (error) throw error;

    const result = (Array.isArray(data) ? data[0] : data) as QueueResult | null;
    if (!result?.outbox_id) throw new Error("OUTBOX_ENQUEUE_REJECTED");

    if (result.outbox_status === "dead_letter") {
      throw new HttpError(
        409,
        "retry_limit",
        "Limite de tentativas atingido; solicite uma nova tentativa.",
      );
    }
    if (result.outbox_status === "delivered") {
      return jsonResponse(request, 200, {
        delivered: true,
        idempotent: true,
        outbox_id: result.outbox_id,
      });
    }

    logEvent("erp_crm_command_queued", {
      empresa_id: input.empresa_id,
      lead_id: lead.id,
      outbox_id: result.outbox_id,
      action: input.action,
      idempotent: result.idempotent,
    });

    return jsonResponse(request, 202, {
      delivered: false,
      queued: result.queued,
      idempotent: result.idempotent,
      status: result.outbox_status,
      outbox_id: result.outbox_id,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
