import { asaasRuntimeToken } from "../_shared/asaas-runtime-token.ts";
import { resolveSingleProductionAsaasConnection } from "../_shared/asaas-webhook-auth.ts";
import { failureLogger } from "../_shared/failure-log.ts";
import { isCheckoutEffectsEnabled } from "../_shared/finance-sale-checkout-command.ts";
import { issueAsaasRefund, readAsaasRefundState } from "../_shared/finance-refund.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

/**
 * Executa um estorno já aprovado (20261031236100, flag eva.finance_estorno).
 * 1. A RPC eva_finance_refund_dispatch_claim, com a sessão de quem executa, confere o
 *    financeiro com escrita, a flag e o pedido aprovado (ou incerto, para conferir).
 * 2. Sem a permissão de efeito que já existe (EVA_ASAAS_CHECKOUT_ENABLED + autorização da
 *    empresa e do produto) ou sem a conexão do Asaas, nada sai: o pedido volta a "aprovado".
 * 3. Um POST só por pedido; resultado incerto fica UNKNOWN e depois só é conferido por GET.
 */
const schema = z.object({ request_id: z.string().uuid() }).strict();
const fail = failureLogger("eva-finance-refund");

type Claim = {
  id: string;
  mode: "DISPATCH" | "RECONCILE";
  empresaId: string;
  productCode: string;
  providerPaymentId: string;
  amountCents: number;
  fullRefund: boolean;
  version: number;
};

function readClaim(value: unknown): Claim | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const claim = value as Record<string, unknown>;
  if (
    typeof claim.id !== "string" ||
    (claim.mode !== "DISPATCH" && claim.mode !== "RECONCILE") ||
    typeof claim.empresaId !== "string" ||
    typeof claim.productCode !== "string" ||
    typeof claim.providerPaymentId !== "string" ||
    typeof claim.amountCents !== "number" ||
    typeof claim.fullRefund !== "boolean" ||
    typeof claim.version !== "number"
  )
    return null;
  return claim as Claim;
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const userClient = createUserClient(request);
    const service = createServiceClient();
    const { data, error } = await userClient.rpc("eva_finance_refund_dispatch_claim", {
      p_request_id: input.request_id,
    });
    const claim = error ? null : readClaim(data);
    if (!claim) {
      const code = (error as { message?: unknown } | null)?.message;
      throw new HttpError(
        409,
        typeof code === "string" && /^finance_refund_[a-z_]{3,60}$/.test(code)
          ? code
          : "finance_refund_unavailable",
        "Não foi possível executar o estorno agora.",
      );
    }
    const finish = async (
      outcome: "REFUNDED" | "FAILED" | "UNKNOWN" | "RELEASED",
      providerStatus: string | null,
      errorCode: string | null,
    ) => {
      const { data: finished, error: finishError } = await service.rpc(
        "eva_finance_refund_dispatch_finish",
        {
          p_request_id: claim.id,
          p_version: claim.version,
          p_outcome: outcome,
          p_provider_status: providerStatus,
          p_error_code: errorCode,
        },
      );
      if (finishError || !finished)
        fail("finance_refund_finish_unrecorded", "finish_rpc_error", {
          status: 503,
          message:
            "Não consegui gravar na Eva o resultado do estorno no Asaas; o pedido fica em execução e a próxima tentativa só confere o Asaas, sem outro estorno.",
          context: { requestId: claim.id, outcome },
        });
      return jsonResponse(request, outcome === "REFUNDED" ? 200 : 202, {
        id: claim.id,
        status: outcome === "RELEASED" ? "APPROVED" : outcome,
        externalEffects: outcome === "REFUNDED" || outcome === "UNKNOWN",
      });
    };
    if (!isCheckoutEffectsEnabled(Deno.env.toObject(), claim.empresaId, claim.productCode))
      return await finish("RELEASED", null, "refund_effects_disabled");
    if (!resolveSingleProductionAsaasConnection(claim.empresaId))
      return await finish("RELEASED", null, "refund_provider_unavailable");
    const { data: tokenData, error: tokenError } = await asaasRuntimeToken(service);
    const token = !tokenError && typeof tokenData === "string" ? tokenData.trim() : "";
    if (!token) return await finish("RELEASED", null, "refund_provider_unavailable");
    const result =
      claim.mode === "RECONCILE"
        ? await readAsaasRefundState({
            token,
            paymentId: claim.providerPaymentId,
            fullRefund: claim.fullRefund,
            amountCents: claim.amountCents,
          })
        : await issueAsaasRefund({
            token,
            paymentId: claim.providerPaymentId,
            amountCents: claim.amountCents,
            fullRefund: claim.fullRefund,
            description: "Estorno aprovado na EVA",
          });
    if (result.outcome !== "REFUNDED")
      fail("finance_refund_not_confirmed", result.errorCode ?? "refund_unknown", {
        status: 202,
        message:
          result.outcome === "FAILED"
            ? "O Asaas recusou o estorno; nada foi devolvido. Confira o pagamento no Asaas antes de pedir de novo."
            : "Não deu para confirmar o estorno no Asaas agora; o pedido fica em conferência e só é conferido por consulta, nunca com outro estorno.",
        context: { requestId: claim.id, mode: claim.mode, providerStatus: result.providerStatus },
      });
    return await finish(result.outcome, result.providerStatus, result.errorCode);
  } catch (error) {
    return errorResponse(request, error);
  }
});
