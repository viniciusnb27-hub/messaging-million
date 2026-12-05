// Trem GestorFlow multi-cliente (eva_trem_gf_20261103), frente gf-cobranca.
// Cobrança SaaS da Yatta: gera a fatura mensal de cada tenant a partir do
// metering (SQL, idempotente por competência) e emite a cobrança pela conta
// Asaas da Yatta (private.eva_billing_accounts, owner_kind = 'platform').
//
//   * flag eva.gestor_saas_billing desligada = não gera nem emite nada;
//   * chamada do agendador (mode "scheduled") só roda com job_enabled = true,
//     que nasce false: o job fica só registrado;
//   * sem preço definido o SQL devolve SKIPPED e não grava fatura;
//   * competência do mês em aberto é recusada (só mês fechado);
//   * a cobrança no Asaas usa externalReference gf-saas:<invoiceId>, e o
//     cliente busca antes de criar: repetir não duplica;
//   * a fila é consumida em lotes até esvaziar; erro inesperado devolve a fatura
//     a PENDING, sem derrubar as outras;
//   * o cliente nasce com notificação do Asaas ligada e o link de pagamento fica
//     na fatura: é assim que a cobrança chega ao pagador. A baixa volta pelo
//     webhook da conta Yatta (asaas-webhook, _shared/asaas-webhook-saas.ts).
// Resultado só com contagens e códigos; nenhum CNPJ, chave ou valor sensível.
// Arquivo sem imports remotos para os testes rodarem sem rede.

import {
  AsaasError,
  type AsaasBillingType,
  type AsaasCreatePaymentInput,
  type AsaasCredentials,
  type AsaasCustomerInput,
} from "../_shared/gestor/asaas-client.ts";

export interface SaasBillingRuntime {
  enabled: boolean;
  jobEnabled: boolean;
  billingAccountId: string | null;
  billingEnvironment: "sandbox" | "production";
  billingType: AsaasBillingType;
  previousCompetence: string;
}

export interface SaasInvoiceToEmit {
  invoiceId: string;
  tenantId: string;
  number: string;
  competence: string;
  dueDate: string;
  totalCents: number;
  billingAccountId: string | null;
  payer: {
    legalName: string;
    legalDocument: string;
    billingEmail: string | null;
    asaasCustomerId: string | null;
  } | null;
}

export interface SaasAsaasPort {
  findOrCreateCustomer(input: AsaasCustomerInput): Promise<{ id: string }>;
  createPayment(input: AsaasCreatePaymentInput): Promise<{
    id: string;
    invoiceUrl?: string | null;
    bankSlipUrl?: string | null;
  }>;
}

export interface SaasBillingDeps {
  runtime(): Promise<SaasBillingRuntime>;
  generateDue(competence: string): Promise<Record<string, unknown>>;
  /** Reserva as faturas (EMITTING); as de excludeIds já foram tratadas nesta rodada. */
  invoicesToEmit(limit: number, excludeIds: string[]): Promise<SaasInvoiceToEmit[]>;
  platformCredentials(billingAccountId: string, environment: string): Promise<AsaasCredentials>;
  asaas(credentials: AsaasCredentials): SaasAsaasPort;
  recordEmission(input: {
    invoiceId: string;
    status: "EMITTED" | "FAILED";
    externalId?: string;
    errorCode?: string;
    asaasCustomerId?: string;
    paymentUrl?: string;
  }): Promise<void>;
  /** Devolve a fatura reservada a PENDING sem marcar falha do provedor. */
  releaseInvoice(invoiceId: string, errorCode: string): Promise<void>;
  log?(entry: { message: string; code: string; context: Record<string, unknown> }): void;
}

export interface SaasBillingRequest {
  mode: "scheduled" | "manual";
  competence: string | null;
  emit: boolean;
}

export interface SaasBillingSummary {
  status: "DISABLED" | "JOB_DISABLED" | "COMPETENCE_OPEN" | "DONE";
  competence?: string;
  generation?: Record<string, unknown>;
  emission?: {
    skipped: string | null;
    emitted: number;
    failed: number;
    withoutBillingProfile: number;
  };
}

const COMPETENCE = /^\d{4}-(0[1-9]|1[0-2])$/;
const EMIT_BATCH = 20;

export function parseSaasBillingRequest(value: unknown): SaasBillingRequest | null {
  const body =
    value && typeof value === "object" && !Array.isArray(value)
      ? (value as Record<string, unknown>)
      : {};
  const mode = body.mode ?? "scheduled";
  if (mode !== "scheduled" && mode !== "manual") return null;
  const competence = body.competence ?? null;
  if (competence !== null && (typeof competence !== "string" || !COMPETENCE.test(competence))) {
    return null;
  }
  return { mode, competence, emit: body.emit !== false };
}

export async function runSaasBilling(
  deps: SaasBillingDeps,
  request: SaasBillingRequest,
): Promise<SaasBillingSummary> {
  const runtime = await deps.runtime();
  if (!runtime.enabled) return { status: "DISABLED" };
  if (request.mode === "scheduled" && !runtime.jobEnabled) return { status: "JOB_DISABLED" };

  const competence = request.competence ?? runtime.previousCompetence;
  // previousCompetence é o último mês fechado em São Paulo; YYYY-MM ordena como texto.
  if (competence > runtime.previousCompetence) return { status: "COMPETENCE_OPEN", competence };
  const generation = await deps.generateDue(competence);
  const emission = {
    skipped: null as string | null,
    emitted: 0,
    failed: 0,
    withoutBillingProfile: 0,
  };

  if (!request.emit) {
    emission.skipped = "emission_not_requested";
    return { status: "DONE", competence, generation, emission };
  }
  if (!runtime.billingAccountId) {
    emission.skipped = "billing_account_missing";
    return { status: "DONE", competence, generation, emission };
  }

  const credentials = await deps.platformCredentials(
    runtime.billingAccountId,
    runtime.billingEnvironment,
  );
  const asaas = deps.asaas(credentials);

  const handled: string[] = [];
  for (;;) {
    const batch = await deps.invoicesToEmit(EMIT_BATCH, handled);
    if (batch.length === 0) break;
    for (const invoice of batch) {
      handled.push(invoice.invoiceId);
      try {
        const outcome = await emitInvoice(deps, asaas, runtime, invoice);
        if (outcome === "emitted") emission.emitted += 1;
        else if (outcome === "failed") emission.failed += 1;
        else emission.withoutBillingProfile += 1;
      } catch {
        // createPayment é idempotente por externalReference: tentar de novo não duplica.
        emission.failed += 1;
        deps.log?.({
          message: "Erro inesperado ao emitir a fatura SaaS; ela voltou para a fila.",
          code: "gestor_saas_invoice_emission_interrupted",
          context: { invoiceId: invoice.invoiceId, tenantId: invoice.tenantId },
        });
        await deps.releaseInvoice(invoice.invoiceId, "emission_interrupted");
      }
    }
  }
  return { status: "DONE", competence, generation, emission };
}

async function emitInvoice(
  deps: SaasBillingDeps,
  asaas: SaasAsaasPort,
  runtime: SaasBillingRuntime,
  invoice: SaasInvoiceToEmit,
): Promise<"emitted" | "failed" | "waiting_profile"> {
  if (invoice.billingAccountId && invoice.billingAccountId !== runtime.billingAccountId) {
    // Fatura criada com outra conta emissora: fica para conferência manual.
    await deps.recordEmission({
      invoiceId: invoice.invoiceId,
      status: "FAILED",
      errorCode: "billing_account_changed",
    });
    return "failed";
  }
  if (!invoice.payer) {
    await deps.releaseInvoice(invoice.invoiceId, "billing_profile_missing");
    return "waiting_profile";
  }
  let customerId = invoice.payer.asaasCustomerId;
  try {
    if (!customerId) {
      customerId = (
        await asaas.findOrCreateCustomer({
          name: invoice.payer.legalName,
          cpfCnpj: invoice.payer.legalDocument,
          ...(invoice.payer.billingEmail ? { email: invoice.payer.billingEmail } : {}),
          externalReference: `gf-tenant:${invoice.tenantId}`,
          enableNotifications: true,
        })
      ).id;
    }
    const payment = await asaas.createPayment({
      customer: customerId,
      billingType: runtime.billingType,
      valueCents: BigInt(invoice.totalCents),
      dueDate: invoice.dueDate,
      description: `GestorFlow ${invoice.competence} - fatura ${invoice.number}`,
      externalReference: `gf-saas:${invoice.invoiceId}`,
      idempotencyKey: `gf-saas:${invoice.invoiceId}`,
    });
    const paymentUrl = payment.invoiceUrl ?? payment.bankSlipUrl;
    await deps.recordEmission({
      invoiceId: invoice.invoiceId,
      status: "EMITTED",
      externalId: payment.id,
      asaasCustomerId: customerId,
      ...(paymentUrl ? { paymentUrl } : {}),
    });
    return "emitted";
  } catch (error) {
    if (!(error instanceof AsaasError)) throw error;
    deps.log?.({
      message: "Não consegui emitir no Asaas da Yatta a fatura SaaS do cliente.",
      code: "gestor_saas_invoice_emission_failed",
      context: {
        invoiceId: invoice.invoiceId,
        tenantId: invoice.tenantId,
        providerCode: error.code,
      },
    });
    await deps.recordEmission({
      invoiceId: invoice.invoiceId,
      status: "FAILED",
      errorCode: error.code,
      ...(customerId ? { asaasCustomerId: customerId } : {}),
    });
    return "failed";
  }
}
