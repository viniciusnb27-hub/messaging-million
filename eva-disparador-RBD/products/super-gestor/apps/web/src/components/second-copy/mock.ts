/**
 * Dados fictícios da segunda via para demonstração (VITE_USE_MOCKS=true).
 * Nada aqui é cobrança real: o QR code é um desenho de exemplo, não paga nada,
 * e o código Pix aponta para um domínio reservado (.invalid).
 */
import type { PaymentGateway, PaymentMethod, PublicReceivable, RawIssueResponse } from "./types";

export const MOCK_OTP = "123456";
export const MOCK_DESTINATION = "WhatsApp terminado em 0182";

/** PNG 33x33 com padrão de QR fictício (gerado offline, sem conteúdo pagável). */
export const MOCK_QR_PNG_BASE64 =
  "iVBORw0KGgoAAAANSUhEUgAAACEAAAAhAQAAAAB/n//CAAAAu0lEQVR42jXOPwsBYQAH4J98ALMMstItlhtkUTLrupCUhUFhOCWifqtB5svkm1wmJepFSZw3s26gDP7UK2R55gdKKUX8dDIJHyGtZp8QlWGaEKn6x+o+TciC1icc0/QR6uxXxENvBYm5mw0Q815nS8hjwyUWUSNEeFftTpxqqxFx3iUjxDM8tonpxtaJmdZdE6+DNyBuOUsn1CW5JZzyMkbIYqlNCHNXIEQtYRDC8iaEzMddwmneiv/z1zcTk2IJUMOiFQAAAABJRU5ErkJggg==";

function isoDate(base: Date, offsetDays: number): string {
  const date = new Date(base.getFullYear(), base.getMonth(), base.getDate() + offsetDays);
  const pad = (part: number) => String(part).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

function receivable(input: {
  id: string;
  agreementNumber: string;
  agreementType: string;
  assetName: string;
  sequence: number;
  installmentCount: number;
  offsetDays: number;
  originalCents: bigint;
  today: Date;
}): PublicReceivable {
  const daysLate = input.offsetDays < 0 ? -input.offsetDays : 0;
  // Mesmas regras de exemplo do cadastro: multa 2% e mora de 1% ao mês, pro rata.
  const lateFee = daysLate > 0 ? (input.originalCents * 200n) / 10_000n : 0n;
  const interest =
    daysLate > 0 ? (input.originalCents * 100n * BigInt(daysLate)) / (10_000n * 30n) : 0n;
  const updated = input.originalCents + lateFee + interest;
  return {
    installmentId: input.id,
    agreementNumber: input.agreementNumber,
    agreementType: input.agreementType,
    assetName: input.assetName,
    sequence: input.sequence,
    installmentCount: input.installmentCount,
    dueDate: isoDate(input.today, input.offsetDays),
    originalAmountCents: input.originalCents.toString(),
    paidAmountCents: "0",
    status: daysLate > 0 ? "OVERDUE" : "OPEN",
    daysLate,
    daysUntilDue: input.offsetDays > 0 ? input.offsetDays : 0,
    discountCents: "0",
    lateFeeCents: lateFee.toString(),
    interestCents: interest.toString(),
    correctionCents: "0",
    updatedAmountCents: updated.toString(),
  };
}

export interface MockVehicleReceivablesOptions {
  /** Parcelas de venda parcelada (módulo vehicle_sales). Padrão: sim. */
  sales?: boolean;
  /** Parcelas semanais de locação (módulo vehicle_rentals). Padrão: sim. */
  rentals?: boolean;
}

/**
 * Parcelas fictícias de um comprador de carro parcelado (24x, uma vencida e a
 * próxima) e de um motorista que aluga por semana (a desta semana e a seguinte),
 * para os tenants de veículos.
 */
export function buildMockVehicleReceivables(
  today = new Date(),
  options: MockVehicleReceivablesOptions = {},
): PublicReceivable[] {
  const sales = options.sales ?? true;
  const rentals = options.rentals ?? true;
  return [
    receivable({
      id: "demo-celomar-venda-0412-03",
      agreementNumber: "CEL-VD-000412",
      agreementType: "VEHICLE_SALE",
      assetName: "Fiat Argo Drive 1.0 · RTA4F21",
      sequence: 3,
      installmentCount: 24,
      offsetDays: -12,
      originalCents: 128_990n,
      today,
    }),
    receivable({
      id: "demo-celomar-locacao-0087-01",
      agreementNumber: "CEL-LC-000087",
      agreementType: "VEHICLE_RENTAL",
      assetName: "Chevrolet Onix LT 1.0 Turbo · SFD2B47",
      sequence: 1,
      installmentCount: 52,
      offsetDays: 0,
      originalCents: 65_000n,
      today,
    }),
    receivable({
      id: "demo-celomar-venda-0412-04",
      agreementNumber: "CEL-VD-000412",
      agreementType: "VEHICLE_SALE",
      assetName: "Fiat Argo Drive 1.0 · RTA4F21",
      sequence: 4,
      installmentCount: 24,
      offsetDays: 18,
      originalCents: 128_990n,
      today,
    }),
    receivable({
      id: "demo-celomar-locacao-0087-02",
      agreementNumber: "CEL-LC-000087",
      agreementType: "VEHICLE_RENTAL",
      assetName: "Chevrolet Onix LT 1.0 Turbo · SFD2B47",
      sequence: 2,
      installmentCount: 52,
      offsetDays: 7,
      originalCents: 65_000n,
      today,
    }),
  ].filter((item) => (item.agreementType === "VEHICLE_RENTAL" ? rentals : sales));
}

/** Resposta fictícia no formato novo da Edge Function. */
export function buildMockIssueResponse(input: {
  receivable: PublicReceivable;
  method: PaymentMethod;
  gateway: PaymentGateway;
  now?: Date;
}): RawIssueResponse {
  const now = input.now ?? new Date();
  const { receivable: item } = input;
  const base: RawIssueResponse = {
    gateway: input.gateway,
    installmentId: item.installmentId,
    dueDate: item.dueDate,
    amounts: {
      originalCents: item.originalAmountCents,
      discountCents: item.discountCents ?? "0",
      lateFeeCents: item.lateFeeCents,
      lateInterestCents: item.interestCents,
      totalCents: item.updatedAmountCents,
    },
  };
  if (input.method === "PIX") {
    const expires = new Date(now.getTime() + 24 * 60 * 60 * 1000);
    return {
      ...base,
      pix: {
        payload: `00020101021226800014br.gov.bcb.pix2558pix.exemplo.invalid/qr/v2/DEMONSTRACAO-${item.installmentId}5204000053039865802BR5915DEMONSTRACAO6009SAO PAULO62070503***6304ABCD`,
        encodedImage: MOCK_QR_PNG_BASE64,
        expiresAt: expires.toISOString(),
      },
    };
  }
  return {
    ...base,
    boleto: {
      identificationField: "00190.00009 01234.567004 00000.000000 1 00000000000000",
      barCode: "00191000000000000000000901234567000000000000",
      bankSlipUrl: `https://pagamento.demo.yatta.app.br/boleto/${item.installmentId}.pdf`,
    },
  };
}
