// @vitest-environment jsdom
import { afterEach, describe, expect, it } from "vitest";
import { AmountBreakdown, breakdownLines } from "./AmountBreakdown";
import { normalizeIssueResponse } from "./normalize";
import { mount, type Mounted } from "./test-utils";
import type { PublicReceivable } from "./types";

function rows(container: HTMLElement) {
  return Array.from(container.querySelectorAll("dl > div")).map((row) => [
    row.querySelector("dt")?.textContent,
    row.querySelector("dd")?.textContent,
  ]);
}

const receivable: PublicReceivable = {
  installmentId: "parcela-1",
  agreementNumber: "CEL-VD-000412",
  agreementType: "VEHICLE_SALE",
  assetName: "Fiat Argo Drive 1.0 · RTA4F21",
  sequence: 3,
  dueDate: "2026-10-05",
  originalAmountCents: "128990",
  paidAmountCents: "0",
  status: "OVERDUE",
  daysLate: 12,
  discountCents: "0",
  lateFeeCents: "2580",
  interestCents: "516",
  correctionCents: "0",
  updatedAmountCents: "132086",
};

describe("AmountBreakdown", () => {
  let mounted: Mounted | undefined;

  afterEach(async () => {
    await mounted?.unmount();
    mounted = undefined;
  });

  it("discrimina original, desconto, multa, juros de mora e total", async () => {
    mounted = await mount(
      <AmountBreakdown
        amounts={{
          originalCents: 128990n,
          discountCents: 1000n,
          lateFeeCents: 2580n,
          lateInterestCents: 516n,
          totalCents: 131086n,
        }}
      />,
    );
    expect(rows(mounted.container)).toEqual([
      ["Valor original", "R$ 1.289,90"],
      ["Desconto", "− R$ 10,00"],
      ["Multa por atraso", "+ R$ 25,80"],
      ["Juros de mora", "+ R$ 5,16"],
      ["Total a pagar", "R$ 1.310,86"],
    ]);
    const section = mounted.container.querySelector("section");
    const heading = mounted.container.querySelector("h2");
    expect(section?.getAttribute("aria-labelledby")).toBe(heading?.id);
  });

  it("mostra R$ 0,00 quando não há desconto, multa ou juros", () => {
    const lines = breakdownLines({
      originalCents: 65000n,
      discountCents: 0n,
      lateFeeCents: 0n,
      lateInterestCents: 0n,
      totalCents: 65000n,
    });
    expect(lines.map((line) => [line.label, line.value])).toEqual([
      ["Valor original", "R$ 650,00"],
      ["Desconto", "R$ 0,00"],
      ["Multa por atraso", "R$ 0,00"],
      ["Juros de mora", "R$ 0,00"],
    ]);
  });

  it("inclui correção e valor já pago do formato antigo só quando existem", () => {
    const lines = breakdownLines({
      originalCents: 10000n,
      discountCents: 0n,
      lateFeeCents: 0n,
      lateInterestCents: 0n,
      correctionCents: 150n,
      paidCents: 2000n,
      totalCents: 8150n,
    });
    expect(lines.map((line) => line.label)).toEqual([
      "Valor original",
      "Já pago",
      "Desconto",
      "Multa por atraso",
      "Juros de mora",
      "Correção",
    ]);
  });
});

describe("normalizeIssueResponse", () => {
  it("lê o formato novo com centavos em texto, Pix e boleto", () => {
    const outcome = normalizeIssueResponse(
      {
        gateway: "ASAAS",
        installmentId: "parcela-1",
        dueDate: "2026-10-05",
        amounts: {
          originalCents: "128990",
          discountCents: "0",
          lateFeeCents: "2580",
          lateInterestCents: "516",
          totalCents: "132086",
        },
        pix: {
          payload: "000201PIX",
          encodedImage: "iVBORw0KGgo=",
          expiresAt: "2026-10-18 23:59:59",
        },
        boleto: { identificationField: "0019 0000", bankSlipUrl: "https://exemplo.test/b.pdf" },
        invoiceUrl: "https://exemplo.test/fatura",
      },
      { method: "PIX" },
    );
    expect(outcome.kind).toBe("issued");
    if (outcome.kind !== "issued") return;
    expect(outcome.payment).toMatchObject({
      method: "PIX",
      gateway: "ASAAS",
      installmentId: "parcela-1",
      amounts: {
        originalCents: 128990n,
        discountCents: 0n,
        lateFeeCents: 2580n,
        lateInterestCents: 516n,
        totalCents: 132086n,
      },
      pix: { payload: "000201PIX", imageSrc: "data:image/png;base64,iVBORw0KGgo=" },
      boleto: { identificationField: "0019 0000", bankSlipUrl: "https://exemplo.test/b.pdf" },
      invoiceUrl: "https://exemplo.test/fatura",
    });
  });

  it("continua aceitando os campos antigos e monta a discriminação pela parcela", () => {
    const outcome = normalizeIssueResponse(
      {
        requestId: "req-1",
        status: "ISSUED",
        method: "BOLETO",
        amountCents: "132086",
        paymentUrl: "https://pagamento.demo.yatta.app.br/abc",
        boletoBarcode: "34191.79001 01043.510047",
      },
      { method: "BOLETO", receivable },
    );
    expect(outcome.kind).toBe("issued");
    if (outcome.kind !== "issued") return;
    expect(outcome.payment.boleto?.identificationField).toBe("34191.79001 01043.510047");
    expect(outcome.payment.invoiceUrl).toBe("https://pagamento.demo.yatta.app.br/abc");
    expect(outcome.payment.amounts).toEqual({
      originalCents: 128990n,
      discountCents: 0n,
      lateFeeCents: 2580n,
      lateInterestCents: 516n,
      totalCents: 132086n,
    });
  });

  it("trata emissão ainda em andamento e falha", () => {
    expect(
      normalizeIssueResponse(
        { requestId: "req-2", status: "PROCESSING", amountCents: "500" },
        { method: "PIX" },
      ),
    ).toEqual({ kind: "processing", requestId: "req-2", amountCents: 500n });
    expect(
      normalizeIssueResponse(
        { status: "FAILED", message: "Gateway fora do ar" },
        { method: "PIX" },
      ),
    ).toEqual({ kind: "failed", message: "Gateway fora do ar" });
  });

  it("descarta links que não são https e imagens que não são base64", () => {
    const outcome = normalizeIssueResponse(
      {
        pix: { payload: "000201PIX", encodedImage: "<svg onload=alert(1)>" },
        invoiceUrl: "javascript:alert(1)",
        boleto: { identificationField: "123", bankSlipUrl: "http://exemplo.test/b.pdf" },
      },
      { method: "PIX", receivable },
    );
    if (outcome.kind !== "issued") throw new Error("esperava emitido");
    expect(outcome.payment.pix?.imageSrc).toBeUndefined();
    expect(outcome.payment.invoiceUrl).toBeUndefined();
    expect(outcome.payment.boleto?.bankSlipUrl).toBeUndefined();
  });
});
