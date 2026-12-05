import { asaasCustomerLock } from "../_shared/asaas-customer.ts";
import {
  asaasDefaultAccountToken,
  BILLING_ACCOUNT_REQUIRED_CODE,
  BILLING_ACCOUNT_REQUIRED_MESSAGE,
} from "../_shared/asaas-runtime-token.ts";
import { resolveSingleProductionAsaasConnection } from "../_shared/asaas-webhook-auth.ts";
import {
  issueAsaasSaleCheckout,
  isAsaasCheckoutExternalEffectPossible,
  reconcileAsaasSaleCheckout,
} from "../_shared/finance-sale-checkout.ts";
import { isCheckoutEffectsEnabled } from "../_shared/finance-sale-checkout-command.ts";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const schema = z.discriminatedUnion("action", [
  z
    .object({
      action: z.literal("issue"),
      empresa_id: z.string().uuid(),
      contract_id: z.string().uuid(),
      installment_id: z.string().uuid(),
      idempotency_key: z.string().min(1).max(255),
      acknowledge_external_effect: z.literal(true),
      reason: z.string().trim().min(1).max(1000),
    })
    .strict(),
  z
    .object({
      action: z.literal("reconcile"),
      empresa_id: z.string().uuid(),
      intent_id: z.string().uuid(),
      reason: z.string().trim().min(1).max(1000),
    })
    .strict(),
  z
    .object({
      action: z.literal("status"),
      empresa_id: z.string().uuid(),
      intent_id: z.string().uuid(),
    })
    .strict(),
  z
    .object({
      action: z.literal("status_by_contract"),
      empresa_id: z.string().uuid(),
      contract_id: z.string().uuid(),
      installment_id: z.string().uuid(),
    })
    .strict(),
]);

function publicCode(error: unknown) {
  const text = error instanceof Error ? error.message : "";
  return /^sale_checkout_[a-z_]+$/.test(text) ? text : "sale_checkout_rejected";
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const service = createServiceClient();
    if (input.action === "issue") {
      const { data: authorization, error: authorizationError } = await service.rpc(
        "eva_finance_accepted_sale_checkout_authorization_context",
        {
          p_empresa_id: input.empresa_id,
          p_actor_user_id: actor.id,
          p_contract_id: input.contract_id,
          p_installment_id: input.installment_id,
        },
      );
      if (
        authorizationError ||
        !authorization ||
        typeof authorization !== "object" ||
        typeof (authorization as Record<string, unknown>).productCode !== "string" ||
        !isCheckoutEffectsEnabled(
          Deno.env.toObject(),
          input.empresa_id,
          (authorization as Record<string, string>).productCode,
        )
      )
        throw new HttpError(
          423,
          "external_effect_disabled",
          "A emissão de checkout permanece desativada para esta empresa e produto.",
        );
    }
    if (input.action === "status_by_contract") {
      const { data: intentId, error: findError } = await service.rpc(
        "eva_finance_accepted_sale_checkout_find",
        {
          p_empresa_id: input.empresa_id,
          p_actor_user_id: actor.id,
          p_contract_id: input.contract_id,
          p_installment_id: input.installment_id,
        },
      );
      if (findError)
        throw new HttpError(403, "sale_checkout_lookup_denied", "Checkout não autorizado.");
      if (intentId === null)
        return jsonResponse(request, 200, {
          data: { status: "DRAFT_PREPARED", externalEffects: false },
        });
      if (typeof intentId !== "string")
        throw new HttpError(
          503,
          "sale_checkout_lookup_unavailable",
          "O estado do checkout não está disponível.",
        );
      const { data, error } = await service.rpc("eva_finance_accepted_sale_checkout_context", {
        p_empresa_id: input.empresa_id,
        p_actor_user_id: actor.id,
        p_intent_id: intentId,
      });
      if (error || !data || typeof data !== "object")
        throw new HttpError(404, "sale_checkout_not_found", "Checkout não encontrado.");
      const value = data as Record<string, unknown>;
      return jsonResponse(request, 200, {
        data: {
          intentId: value.intentId,
          status: value.status,
          checkoutUrl: value.checkoutUrl,
          externalEffects: value.externalEffects,
        },
      });
    }
    const connection =
      input.action === "status" ? null : resolveSingleProductionAsaasConnection(input.empresa_id);
    if (input.action !== "status" && !connection)
      throw new HttpError(
        409,
        "asaas_account_not_configured",
        "A conta Asaas não está configurada para esta empresa.",
      );
    if (input.action === "status") {
      const { data, error } = await service.rpc("eva_finance_accepted_sale_checkout_context", {
        p_empresa_id: input.empresa_id,
        p_actor_user_id: actor.id,
        p_intent_id: input.intent_id,
      });
      if (error || !data || typeof data !== "object")
        throw new HttpError(404, "sale_checkout_not_found", "Checkout não encontrado.");
      const value = data as Record<string, unknown>;
      return jsonResponse(request, 200, {
        data: {
          intentId: value.intentId,
          status: value.status === "DISPATCHING" ? "IN_PROGRESS" : value.status,
          checkoutUrl: undefined,
          externalEffects: false,
        },
      });
    }
    if (input.action === "reconcile") {
      const { data, error } = await service.rpc("eva_finance_accepted_sale_checkout_context", {
        p_empresa_id: input.empresa_id,
        p_actor_user_id: actor.id,
        p_intent_id: input.intent_id,
      });
      if (error || !data || typeof data !== "object")
        throw new HttpError(
          409,
          "sale_checkout_not_reconcilable",
          "O checkout não está pendente de reconciliação.",
        );
      const context = data as Record<string, any>;
      if (context.status !== "UNKNOWN")
        throw new HttpError(
          409,
          "sale_checkout_not_reconcilable",
          "O checkout não está pendente de reconciliação.",
        );
      const {
        data: token,
        error: tokenError,
        refused,
      } = await asaasDefaultAccountToken(service, input.empresa_id);
      if (refused)
        throw new HttpError(409, BILLING_ACCOUNT_REQUIRED_CODE, BILLING_ACCOUNT_REQUIRED_MESSAGE);
      if (tokenError || typeof token !== "string" || !token.trim())
        throw new HttpError(409, "asaas_credential_unavailable", "Credencial Asaas indisponível.");
      if (context.currency !== "BRL" || !context.customer?.document)
        throw new HttpError(
          503,
          "sale_checkout_context_unavailable",
          "Dados do checkout indisponíveis.",
        );
      const receipt = await reconcileAsaasSaleCheckout({
        token: token.trim(),
        externalReference: String(context.externalReference),
        amountCents: Number(context.amountCents),
        dueDate: String(context.dueDate),
        customer: {
          legalName: String(context.customer.legalName),
          document: String(context.customer.document),
          phone: String(context.customer.phone),
        },
      });
      if (!receipt)
        throw new HttpError(
          409,
          "sale_checkout_provider_absent",
          "O provedor ainda não possui recibo para este checkout.",
        );
      const { data: finished, error: finishError } = await service.rpc(
        "eva_finance_accepted_sale_checkout_finish",
        {
          p_empresa_id: input.empresa_id,
          p_actor_user_id: actor.id,
          p_intent_id: context.intentId,
          p_account_ref: connection!.accountRef,
          p_provider_customer_id: receipt.customerId,
          p_provider_payment_id: receipt.paymentId,
          p_checkout_url: receipt.checkoutUrl,
          p_provider_amount_cents: receipt.amountCents,
          p_provider_currency: receipt.currency,
          p_external_reference: receipt.externalReference,
          p_reason: input.reason,
        },
      );
      if (finishError)
        throw new HttpError(
          503,
          "sale_checkout_receipt_unavailable",
          "O recibo interno não pôde ser registrado.",
        );
      return jsonResponse(request, 200, {
        data: finished,
        externalEffects: false,
        reconciled: true,
      });
    }
    const { data: claim, error: claimError } = await service.rpc(
      "eva_finance_accepted_sale_checkout_claim",
      {
        p_empresa_id: input.empresa_id,
        p_actor_user_id: actor.id,
        p_contract_id: input.contract_id,
        p_installment_id: input.installment_id,
        p_idempotency_key: input.idempotency_key,
        p_acknowledge_external_effect: input.acknowledge_external_effect,
        p_reason: input.reason,
      },
    );
    if (claimError || !claim || typeof claim !== "object")
      throw new HttpError(
        claimError?.code === "42501" ? 403 : 422,
        publicCode(new Error(claimError?.message)),
        "Checkout não autorizado.",
      );
    const result = claim as Record<string, unknown>;
    if (result.outcome === "created")
      return jsonResponse(request, 200, { data: result, externalEffects: true, replayed: true });
    if (result.outcome !== "claimed")
      throw new HttpError(
        409,
        result.outcome === "unknown"
          ? "sale_checkout_reconciliation_required"
          : "sale_checkout_in_progress",
        "O checkout já possui um estado pendente.",
      );
    let providerDispatchCompleted = false;
    try {
      const {
        data: token,
        error: tokenError,
        refused,
      } = await asaasDefaultAccountToken(service, input.empresa_id);
      if (refused)
        throw new HttpError(409, BILLING_ACCOUNT_REQUIRED_CODE, BILLING_ACCOUNT_REQUIRED_MESSAGE);
      if (tokenError || typeof token !== "string" || !token.trim())
        throw new HttpError(409, "asaas_credential_unavailable", "Credencial Asaas indisponível.");
      const { data: contextData, error: contextError } = await service.rpc(
        "eva_finance_accepted_sale_checkout_context",
        { p_empresa_id: input.empresa_id, p_actor_user_id: actor.id, p_intent_id: result.intentId },
      );
      if (contextError || !contextData || typeof contextData !== "object")
        throw new HttpError(
          503,
          "sale_checkout_context_unavailable",
          "Contexto de checkout indisponível.",
        );
      const context = contextData as Record<string, any>;
      if (context.currency !== "BRL" || !context.customer?.document)
        throw new HttpError(
          503,
          "sale_checkout_context_unavailable",
          "Dados do checkout indisponíveis.",
        );
      const receipt = await issueAsaasSaleCheckout(
        {
          token: token.trim(),
          externalReference: String(context.externalReference),
          amountCents: Number(context.amountCents),
          dueDate: String(context.dueDate),
          customer: {
            legalName: String(context.customer.legalName),
            document: String(context.customer.document),
            phone: String(context.customer.phone),
          },
        },
        fetch,
        // One Asaas customer per CPF/CNPJ, even for two checkouts at once.
        asaasCustomerLock(service, token.trim(), String(context.customer.document)),
      );
      // A validated receipt proves the provider dispatch has completed.  A
      // subsequent durable finish failure is reconciliation-only, never a
      // retryable pre-dispatch failure.
      providerDispatchCompleted = true;
      const { data, error } = await service.rpc("eva_finance_accepted_sale_checkout_finish", {
        p_empresa_id: input.empresa_id,
        p_actor_user_id: actor.id,
        p_intent_id: context.intentId,
        p_account_ref: connection!.accountRef,
        p_provider_customer_id: receipt.customerId,
        p_provider_payment_id: receipt.paymentId,
        p_checkout_url: receipt.checkoutUrl,
        p_provider_amount_cents: receipt.amountCents,
        p_provider_currency: receipt.currency,
        p_external_reference: receipt.externalReference,
        p_reason: input.reason,
      });
      if (error)
        throw new HttpError(
          503,
          "sale_checkout_receipt_unavailable",
          "O recibo interno não pôde ser registrado.",
        );
      return jsonResponse(request, 200, { data, externalEffects: true });
    } catch (error) {
      // Only a provider POST (or its response) can make the external outcome
      // uncertain. Validation and read-only lookup failures are durably marked
      // FAILED so the same intent may be safely retried; they never become an
      // UNKNOWN reconciliation lock.
      if (!providerDispatchCompleted && !isAsaasCheckoutExternalEffectPossible(error)) {
        const { error: failedError } = await service.rpc(
          "eva_finance_accepted_sale_checkout_failed_before_dispatch",
          {
            p_empresa_id: input.empresa_id,
            p_intent_id: result.intentId,
            p_error_code: "pre_dispatch_failed",
          },
        );
        if (failedError)
          throw new HttpError(
            503,
            "sale_checkout_state_unavailable",
            "O estado do checkout não pôde ser atualizado.",
          );
        if (error instanceof HttpError) throw error;
        throw new HttpError(
          503,
          "sale_checkout_pre_dispatch_failed",
          "O checkout não foi enviado ao provedor.",
        );
      }
      await service.rpc("eva_finance_accepted_sale_checkout_unknown", {
        p_empresa_id: input.empresa_id,
        p_intent_id: result.intentId,
        p_error_code: "provider_outcome_unknown",
      });
      return jsonResponse(request, 202, {
        data: { intentId: result.intentId, status: "UNKNOWN", externalEffects: true },
        reconciled: false,
      });
    }
  } catch (error) {
    return errorResponse(request, error);
  }
});
