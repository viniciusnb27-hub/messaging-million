import { describe, expect, it } from "vitest";
import {
  canIssueCharge,
  percentToBasisPoints,
  previewInstallments,
  safeDocumentFileName,
  successFeeCents,
  validateDocumentFile,
} from "../src/pages/juridico/juridico-rules";
import { friendlyCommandError, mapInstallmentRow } from "../src/pages/juridico/juridico-data";
import { validateNewClient } from "../src/pages/juridico/JuridicoClientesPage";
import {
  buildFeeAgreementInput,
  type FeeDraft,
} from "../src/pages/juridico/JuridicoHonorariosPage";

describe("regras do jurídico (mesmas do banco)", () => {
  it("parcelado: centavo que sobra vai na primeira, vencimento mensal", () => {
    expect(previewInstallments(100001n, 3, "2026-12-10")).toEqual([
      { sequence: 1, dueDate: "2026-12-10", amountCents: 33335n },
      { sequence: 2, dueDate: "2027-01-10", amountCents: 33333n },
      { sequence: 3, dueDate: "2027-02-10", amountCents: 33333n },
    ]);
  });

  it("fim de mês segue o Postgres (31/01 + 1 mês = 28/02)", () => {
    expect(previewInstallments(20000n, 2, "2027-01-31").map((item) => item.dueDate)).toEqual([
      "2027-01-31",
      "2027-02-28",
    ]);
  });

  it("prévia vazia para valor, quantidade ou data inválidos", () => {
    expect(previewInstallments(0n, 2, "2026-12-10")).toEqual([]);
    expect(previewInstallments(1000n, 0, "2026-12-10")).toEqual([]);
    expect(previewInstallments(1000n, 2, "10/12/2026")).toEqual([]);
  });

  it("êxito: base × percentual com arredondamento do banco", () => {
    expect(successFeeCents(1234567n, 2000)).toBe(246913n);
    expect(successFeeCents(5n, 1000)).toBe(1n);
    expect(successFeeCents(0n, 2000)).toBe(0n);
  });

  it("percentual em pontos-base", () => {
    expect(percentToBasisPoints("20")).toBe(2000);
    expect(percentToBasisPoints("12,5")).toBe(1250);
    expect(percentToBasisPoints("0")).toBeNull();
    expect(percentToBasisPoints("101")).toBeNull();
    expect(percentToBasisPoints("abc")).toBeNull();
  });

  it("cobrança só de parcela com saldo", () => {
    expect(canIssueCharge("OPEN")).toBe(true);
    expect(canIssueCharge("OVERDUE")).toBe(true);
    expect(canIssueCharge("PAID")).toBe(false);
    expect(canIssueCharge(null)).toBe(false);
  });

  it("arquivo do caso: nome seguro para o Storage e tipos aceitos", () => {
    expect(safeDocumentFileName("Procuração assinada.PDF", 1)).toBe("1-Procuracao-assinada.pdf");
    expect(safeDocumentFileName("../segredo.pdf", 1)).toBe("1-segredo.pdf");
    expect(safeDocumentFileName("planilha.xlsx", 1)).toBeNull();
    expect(validateDocumentFile({ type: "application/pdf", size: 1000 })).toBeNull();
    expect(validateDocumentFile({ type: "text/plain", size: 10 })).toMatch(/PDF/);
    expect(validateDocumentFile({ type: "application/pdf", size: 30 * 1024 * 1024 })).toMatch(
      /20 MB/,
    );
  });
});

describe("formulários", () => {
  const base: FeeDraft = {
    matterId: "caso-1",
    feeType: "FIXED",
    total: "",
    installmentCount: "2",
    firstDueDate: "2026-12-10",
    successPercent: "",
    adjustmentIndex: "",
  };

  it("contrato fixo em centavos", () => {
    expect(buildFeeAgreementInput({ ...base, total: "1.500,00" })).toEqual({
      input: {
        matterId: "caso-1",
        feeType: "FIXED",
        totalAmountCents: "150000",
        installmentCount: 1,
        firstDueDate: "2026-12-10",
        adjustmentIndex: "",
      },
    });
  });

  it("parcelado exige 2 a 120 parcelas; êxito exige percentual", () => {
    expect(
      buildFeeAgreementInput({
        ...base,
        feeType: "INSTALLMENTS",
        total: "100",
        installmentCount: "1",
      }),
    ).toEqual({ error: "Parcelado: de 2 a 120 parcelas." });
    expect(buildFeeAgreementInput({ ...base, feeType: "SUCCESS" })).toEqual({
      error: "Informe o percentual de êxito (ex.: 20).",
    });
    expect(
      buildFeeAgreementInput({
        ...base,
        feeType: "SUCCESS",
        successPercent: "30",
        adjustmentIndex: "IPCA",
      }),
    ).toEqual({
      input: {
        matterId: "caso-1",
        feeType: "SUCCESS",
        successBasisPoints: 3000,
        adjustmentIndex: "IPCA",
      },
    });
    expect(buildFeeAgreementInput({ ...base, matterId: "" })).toEqual({ error: "Escolha o caso." });
  });

  it("cliente: documento válido e contato de cobrança", () => {
    const client = {
      clientType: "PF" as const,
      displayName: "Maria Exemplo",
      identifier: "529.982.247-25",
      billingEmail: "maria@example.test",
      billingPhone: "",
    };
    expect(validateNewClient(client)).toBeNull();
    expect(validateNewClient({ ...client, identifier: "111.111.111-11" })).toBe("CPF inválido.");
    expect(validateNewClient({ ...client, billingEmail: "" })).toBe(
      "Informe e-mail ou telefone para cobrança.",
    );
    expect(
      validateNewClient({ ...client, clientType: "PJ", identifier: "11.222.333/0001-81" }),
    ).toBeNull();
  });
});

describe("dados", () => {
  it("parcela da view com situação de pagamento", () => {
    expect(
      mapInstallmentRow({
        id: "p1",
        fee_agreement_id: "h1",
        sequence: 2,
        installment_kind: "INSTALLMENT",
        due_date: "2027-01-10",
        amount_cents: "33333",
        receivable_obligation_id: "o1",
        payment_status: "PAID",
        paid_amount_cents: "33333",
      }),
    ).toMatchObject({
      sequence: 2,
      amountCents: 33333n,
      paymentStatus: "PAID",
      paidAmountCents: 33333n,
    });
  });

  it("erro do banco vira mensagem para a equipe, sem detalhe técnico", () => {
    expect(friendlyCommandError({ message: "Legal fees permission required" }, "x").message).toBe(
      "Seu cargo não permite esta ação neste escritório.",
    );
    expect(friendlyCommandError(new Error("success base already informed"), "x").message).toBe(
      "O valor-base do êxito já foi informado.",
    );
    expect(friendlyCommandError(new Error("boom at line 3"), "Falhou.").message).toBe("Falhou.");
  });
});
