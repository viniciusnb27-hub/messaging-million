export type PaymentMethod = "PIX" | "BOLETO";
export type PaymentGateway = "ASAAS" | "MANUAL";

/** Parcela em aberto devolvida pela ação `verify`/`list` do portal público. */
export interface PublicReceivable {
  installmentId: string;
  receivableSource?: string;
  agreementNumber: string;
  agreementType: string;
  assetName: string;
  /** Campos opcionais que o portal pode passar a enviar para veículos. */
  vehicleModel?: string;
  vehiclePlate?: string;
  sequence: number;
  installmentCount?: number;
  dueDate: string;
  originalAmountCents: string;
  paidAmountCents: string;
  status: string;
  daysLate: number;
  daysUntilDue?: number;
  discountCents?: string;
  lateFeeCents: string;
  interestCents: string;
  correctionCents: string;
  updatedAmountCents: string;
}

/** Discriminação do valor, em centavos. */
export interface AmountBreakdownCents {
  originalCents: bigint;
  discountCents: bigint;
  lateFeeCents: bigint;
  lateInterestCents: bigint;
  totalCents: bigint;
  /** Só aparecem no formato antigo, quando diferentes de zero. */
  correctionCents?: bigint;
  paidCents?: bigint;
}

export interface IssuedPix {
  payload: string;
  /** Imagem PNG já pronta para `src` (data URL). */
  imageSrc?: string;
  expiresAt?: string;
}

export interface IssuedBoleto {
  identificationField: string;
  barCode?: string;
  bankSlipUrl?: string;
}

/** Pagamento emitido, já normalizado a partir do formato novo ou do antigo. */
export interface IssuedPayment {
  method: PaymentMethod;
  gateway?: PaymentGateway;
  installmentId?: string;
  dueDate?: string;
  amounts: AmountBreakdownCents;
  pix?: IssuedPix;
  boleto?: IssuedBoleto;
  invoiceUrl?: string;
}

/** Resposta crua da ação `issue`/`status`: formato novo e campos antigos. */
export interface RawIssueResponse {
  requestId?: string;
  status?: string;
  message?: string;
  expiresAt?: string;
  // Formato novo
  gateway?: string;
  installmentId?: string;
  dueDate?: string;
  amounts?: {
    originalCents?: string | number;
    discountCents?: string | number;
    lateFeeCents?: string | number;
    lateInterestCents?: string | number;
    totalCents?: string | number;
  };
  pix?: { payload?: string; encodedImage?: string; expiresAt?: string };
  boleto?: { identificationField?: string; barCode?: string; bankSlipUrl?: string };
  invoiceUrl?: string;
  // Formato antigo
  method?: PaymentMethod;
  amountCents?: string | number;
  paymentUrl?: string;
  pixCopyPaste?: string;
  boletoBarcode?: string;
}

export type IssueOutcome =
  | { kind: "issued"; payment: IssuedPayment }
  | { kind: "processing"; requestId: string; amountCents: bigint }
  | { kind: "failed"; message: string };
