import { parseCents, pixImageSrc, safeExternalUrl } from "./format";
import type {
  AmountBreakdownCents,
  IssueOutcome,
  IssuedPayment,
  PaymentGateway,
  PaymentMethod,
  PublicReceivable,
  RawIssueResponse,
} from "./types";

const FAILED_STATUSES = new Set(["FAILED", "EXPIRED", "CANCELLED", "CANCELED", "REJECTED"]);

/** Discriminação a partir da parcela listada (usada quando o portal não manda `amounts`). */
export function amountsFromReceivable(
  receivable: PublicReceivable | undefined,
  totalOverride?: bigint,
): AmountBreakdownCents {
  const original = parseCents(receivable?.originalAmountCents) ?? 0n;
  const discount = parseCents(receivable?.discountCents) ?? 0n;
  const lateFee = parseCents(receivable?.lateFeeCents) ?? 0n;
  const lateInterest = parseCents(receivable?.interestCents) ?? 0n;
  const correction = parseCents(receivable?.correctionCents) ?? 0n;
  const paid = parseCents(receivable?.paidAmountCents) ?? 0n;
  const updated = parseCents(receivable?.updatedAmountCents);
  const total =
    totalOverride ?? updated ?? original - paid - discount + lateFee + lateInterest + correction;
  return {
    originalCents: original,
    discountCents: discount,
    lateFeeCents: lateFee,
    lateInterestCents: lateInterest,
    totalCents: total,
    ...(correction > 0n ? { correctionCents: correction } : {}),
    ...(paid > 0n ? { paidCents: paid } : {}),
  };
}

function normalizeAmounts(
  raw: RawIssueResponse,
  receivable: PublicReceivable | undefined,
): AmountBreakdownCents {
  const legacyTotal = parseCents(raw.amountCents);
  if (raw.amounts) {
    const fallback = amountsFromReceivable(receivable, legacyTotal);
    const original = parseCents(raw.amounts.originalCents) ?? fallback.originalCents;
    const discount = parseCents(raw.amounts.discountCents) ?? 0n;
    const lateFee = parseCents(raw.amounts.lateFeeCents) ?? 0n;
    const lateInterest = parseCents(raw.amounts.lateInterestCents) ?? 0n;
    const total =
      parseCents(raw.amounts.totalCents) ??
      legacyTotal ??
      original - discount + lateFee + lateInterest;
    return {
      originalCents: original,
      discountCents: discount,
      lateFeeCents: lateFee,
      lateInterestCents: lateInterest,
      totalCents: total,
    };
  }
  return amountsFromReceivable(receivable, legacyTotal);
}

function normalizeGateway(value: string | undefined): PaymentGateway | undefined {
  return value === "ASAAS" || value === "MANUAL" ? value : undefined;
}

/**
 * Lê a resposta das ações `issue` e `status` do portal público.
 * Aceita o formato novo (`amounts`, `pix`, `boleto`, `invoiceUrl`) e os campos
 * antigos (`method`, `amountCents`, `pixCopyPaste`, `boletoBarcode`, `paymentUrl`).
 */
export function normalizeIssueResponse(
  raw: RawIssueResponse,
  context: { method: PaymentMethod; receivable?: PublicReceivable },
): IssueOutcome {
  const status = raw.status?.toUpperCase();
  if (status && FAILED_STATUSES.has(status)) {
    return {
      kind: "failed",
      message: raw.message ?? "Não foi possível gerar a cobrança. Tente de novo.",
    };
  }

  const pixPayload = raw.pix?.payload?.trim() || raw.pixCopyPaste?.trim();
  const boletoLine = raw.boleto?.identificationField?.trim() || raw.boletoBarcode?.trim();
  const invoiceUrl = safeExternalUrl(raw.invoiceUrl ?? raw.paymentUrl);
  const bankSlipUrl = safeExternalUrl(raw.boleto?.bankSlipUrl);
  const isNewFormat = Boolean(raw.pix || raw.boleto || raw.amounts);
  const hasArtifact = Boolean(pixPayload || boletoLine || bankSlipUrl || invoiceUrl);
  const issued = isNewFormat ? hasArtifact : status === "ISSUED" && hasArtifact;

  if (!issued) {
    if (raw.requestId) {
      return {
        kind: "processing",
        requestId: raw.requestId,
        amountCents:
          parseCents(raw.amounts?.totalCents) ??
          parseCents(raw.amountCents) ??
          parseCents(context.receivable?.updatedAmountCents) ??
          0n,
      };
    }
    return { kind: "failed", message: "Resposta de pagamento incompleta. Tente de novo." };
  }

  const method: PaymentMethod =
    raw.method ?? (pixPayload ? "PIX" : boletoLine || bankSlipUrl ? "BOLETO" : context.method);
  const gateway = normalizeGateway(raw.gateway);
  const imageSrc = pixImageSrc(raw.pix?.encodedImage);
  const payment: IssuedPayment = {
    method,
    amounts: normalizeAmounts(raw, context.receivable),
    ...(gateway ? { gateway } : {}),
    ...(raw.installmentId || context.receivable
      ? { installmentId: raw.installmentId ?? context.receivable?.installmentId }
      : {}),
    ...(raw.dueDate || context.receivable
      ? { dueDate: raw.dueDate ?? context.receivable?.dueDate }
      : {}),
    ...(pixPayload
      ? {
          pix: {
            payload: pixPayload,
            ...(imageSrc ? { imageSrc } : {}),
            ...(raw.pix?.expiresAt ? { expiresAt: raw.pix.expiresAt } : {}),
          },
        }
      : {}),
    ...(boletoLine || bankSlipUrl
      ? {
          boleto: {
            identificationField: boletoLine ?? "",
            ...(raw.boleto?.barCode ? { barCode: raw.boleto.barCode } : {}),
            ...(bankSlipUrl ? { bankSlipUrl } : {}),
          },
        }
      : {}),
    ...(invoiceUrl ? { invoiceUrl } : {}),
  };
  return { kind: "issued", payment };
}
