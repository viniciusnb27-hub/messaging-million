import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// RPCs do pagamento pela conta bancária ainda não existem neste branch: simuladas no cliente.
const m = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: m.rpc } }));

import { FranchiseBankBalanceCard } from "@/components/eva/bank/FranchiseBankBalanceCard";
import { PayoutApprovalsCard } from "@/components/eva/bank/PayoutApprovalsCard";
import { SaleSplitCard } from "@/components/eva/bank/SaleSplitCard";
import { SellerBalanceCard } from "@/components/eva/bank/SellerBalanceCard";
import { SellerBankCard } from "@/components/eva/bank/SellerBankCard";
import {
  readBankAccount,
  readChargeReviews,
  readFranchiseBalance,
  readPayoutAttention,
  readPendingPayouts,
  readSellerBalance,
  validatePixKey,
} from "@/lib/eva/bank";

const empresaId = "11111111-1111-4111-8111-111111111111";
let answers: Record<string, unknown>;

beforeEach(() => {
  answers = {};
  m.rpc.mockImplementation(async (name: string) => {
    const answer = answers[name];
    if (answer instanceof Error) return { data: null, error: { message: answer.message } };
    return { data: answer ?? null, error: null };
  });
});
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

function wrap(node: React.ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={client}>{node}</QueryClientProvider>);
}

describe("caixinhas e split", () => {
  it("lê as caixinhas sem quebrar com lixo", () => {
    expect(readSellerBalance(null)).toEqual({
      enabled: false,
      franchiseSeller: false,
      currentMonthCents: 0,
      nextMonthCents: 0,
      thirdMonthCents: 0,
      releasedCents: 0,
      debtCents: 0,
    });
  });

  it("mostra a liberar por mês e o liberado", async () => {
    answers.eva_seller_balance_boxes = {
      enabled: true,
      status: "ok",
      currentMonthCents: 1330,
      nextMonthCents: 2660,
      thirdMonthCents: 3990,
      releasedCents: 5000,
      debtCents: 0,
    };
    answers.eva_bank_my_account = { status: "active", pixKeyMasked: "***.123.456-**" };
    wrap(
      <MemoryRouter>
        <SellerBalanceCard empresaId={empresaId} />
      </MemoryRouter>,
    );
    expect(await screen.findByText("A liberar neste mês")).toBeTruthy();
    expect(screen.getByText("A liberar no próximo mês")).toBeTruthy();
    expect(screen.getByText("A liberar no terceiro mês")).toBeTruthy();
    expect(screen.getByText("Liberado para saque")).toBeTruthy();
    expect(screen.getByText(/R\$\s*50,00/)).toBeTruthy();
    expect(screen.queryByText(/Cadastre sua chave Pix/)).toBeNull();
  });

  it("pede a chave Pix quando falta", async () => {
    answers.eva_seller_balance_boxes = { enabled: true, status: "ok" };
    answers.eva_bank_my_account = { status: "missing" };
    wrap(
      <MemoryRouter>
        <SellerBalanceCard empresaId={empresaId} />
      </MemoryRouter>,
    );
    expect(await screen.findByText(/Cadastre sua chave Pix/)).toBeTruthy();
  });

  it("não mostra caixinhas com a flag desligada no banco", async () => {
    answers.eva_seller_balance_boxes = { enabled: false };
    const { container } = wrap(
      <MemoryRouter>
        <SellerBalanceCard empresaId={empresaId} />
      </MemoryRouter>,
    );
    await waitFor(() => expect(container.querySelector("section")).toBeNull());
    await waitFor(() => expect(container.textContent).toBe(""));
  });

  it("mostra a franquia negativa no split do mês", async () => {
    answers.eva_sale_split_month = {
      enabled: true,
      totals: {
        grossCents: 3990,
        taxCents: 618,
        lsxCents: 690,
        sellerCents: 1330,
        franchiseNetCents: -526,
        yattaCents: 1878,
        count: 1,
      },
    };
    wrap(<SaleSplitCard empresaId={empresaId} />);
    expect(await screen.findByText("Divisão do recebido no mês")).toBeTruthy();
    expect(screen.getByText(/-\s*R\$\s*5,26/).className).toContain("text-destructive");
  });

  it("some sem permissão para ler o split", async () => {
    answers.eva_sale_split_month = new Error("sale_split_forbidden");
    const { container } = wrap(<SaleSplitCard empresaId={empresaId} />);
    await waitFor(() => expect(m.rpc).toHaveBeenCalled());
    await waitFor(() => expect(container.textContent).toBe(""));
  });
});

describe("leitura defensiva", () => {
  it("aceita lixo sem quebrar", () => {
    expect(readBankAccount(null)).toEqual({
      status: "none",
      pixKeyMasked: null,
      provider: null,
      debtCents: 0,
      negativeBalanceCents: 0,
      cancellations: [],
    });
    expect(readBankAccount({ negativeBalanceCents: 50 }).negativeBalanceCents).toBe(0);
    expect(readBankAccount({ debtCents: "1500" }).debtCents).toBe(1500);
    expect(readBankAccount({ debtCents: -5 }).debtCents).toBe(0);
    expect(readBankAccount({ status: "xyz" }).status).toBe("unknown");
    expect(readBankAccount({ status: "pending_validation" }).status).toBe("pending");
    expect(readBankAccount({ status: "missing" }).status).toBe("none");
    expect(readFranchiseBalance("x")).toEqual({ balanceCents: 0, entries: [] });
    expect(readPayoutAttention("x")).toEqual({
      stuck: [],
      parked: [],
      failed: [],
      sourceAccounts: [],
    });
    expect(readPayoutAttention({ stuck: [{ id: "a" }] }).stuck[0]?.ownPayout).toBe(true);
    expect(readChargeReviews({ items: [{ amountCents: 5 }] })).toEqual([]);
    expect(
      readPendingPayouts({ items: [{ amountCents: 5 }, { id: "a", amountCents: "700" }] }),
    ).toEqual([
      { id: "a", beneficiaryName: "Sem nome", amountCents: 700, kind: "", createdAt: null },
    ]);
  });

  it("valida o formato da chave", () => {
    expect(validatePixKey("cpf", "123.456.789-01")).toBeNull();
    expect(validatePixKey("cpf", "123")).not.toBeNull();
    expect(validatePixKey("email", "a@b.com")).toBeNull();
    expect(validatePixKey("phone", "")).toBe("Informe a chave Pix.");
  });
});

describe("vendedor", () => {
  it("salva a chave sem botão de saque", async () => {
    answers.eva_bank_my_account = { status: "none", pixKeyMasked: null, provider: null };
    wrap(<SellerBankCard />);
    expect(await screen.findByText("Sem conta cadastrada")).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Sacar saldo" })).toBeNull();

    fireEvent.change(screen.getByLabelText("Chave Pix"), { target: { value: "123.456.789-01" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar chave" }));
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_bank_my_pix_key_set", {
        p_pix_key: "12345678901",
        p_pix_key_type: "CPF",
      }),
    );
  });

  it("nunca mostra a chave inteira depois de salva", async () => {
    answers.eva_bank_my_account = {
      status: "active",
      pixKeyMasked: "***.456.789-**",
      provider: "x",
    };
    wrap(<SellerBankCard />);
    expect(await screen.findByText("***.456.789-**")).toBeTruthy();
    expect(screen.queryByLabelText("Chave Pix")).toBeNull();
  });

  it("mostra o saldo negativo e a venda cancelada", async () => {
    answers.eva_bank_my_account = {
      status: "active",
      pixKeyMasked: "***",
      debtCents: 0,
      negativeBalanceCents: -12345,
      cancellations: [
        {
          id: "c1",
          saleLabel: "Contrato 77 · Cliente Teste",
          amountCents: -12345,
          reason: "Cliente cancelou",
          status: "awaiting_payout_outcome",
          createdAt: "2026-11-06T12:00:00Z",
        },
      ],
    };
    wrap(<SellerBankCard />);
    expect(await screen.findByText("Contrato 77 · Cliente Teste")).toBeTruthy();
    expect(screen.getAllByText(/123,45/).length).toBe(2);
    expect(screen.getByText(/próximas comissões/)).toBeTruthy();
    expect(screen.getByText(/Aguardando o resultado do pagamento/)).toBeTruthy();
  });

  it("sem saldo negativo não mostra o aviso", async () => {
    answers.eva_bank_my_account = { status: "active", pixKeyMasked: "***", debtCents: 0 };
    wrap(<SellerBankCard />);
    await screen.findByText("Conta ativa");
    expect(screen.queryByText(/próximas comissões/)).toBeNull();
  });

  it("rejeita chave inválida sem chamar o banco", async () => {
    answers.eva_bank_my_account = { status: "none" };
    wrap(<SellerBankCard />);
    await screen.findByText("Sem conta cadastrada");
    fireEvent.change(screen.getByLabelText("Chave Pix"), { target: { value: "12" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar chave" }));
    expect(await screen.findByText("O CPF precisa ter 11 números.")).toBeTruthy();
    expect(m.rpc).not.toHaveBeenCalledWith("eva_bank_my_pix_key_set", expect.anything());
  });
});

describe("franquia", () => {
  it("destaca saldo negativo e lista o extrato", async () => {
    answers.eva_franchise_balance = {
      balanceCents: -12345,
      entries: [
        {
          id: "e1",
          kind: "commission",
          amountCents: -5000,
          createdAt: "2026-11-01",
          description: "Ajuste",
        },
      ],
    };
    wrap(<FranchiseBankBalanceCard empresaId={empresaId} />);
    expect(await screen.findByText(/-R\$\s?123,45/)).toBeTruthy();
    expect(screen.getByText(/Saldo negativo/)).toBeTruthy();
    expect(screen.getByText("Comissão")).toBeTruthy();
    expect(screen.getByText(/01\/11\/2026 · Ajuste/)).toBeTruthy();
  });
});

describe("C-Level", () => {
  it("aprova só com motivo", async () => {
    answers.eva_payout_pending_list = {
      items: [
        {
          id: "p1",
          beneficiaryName: "Ana",
          amountCents: 25000,
          kind: "commission",
          createdAt: "2026-11-02",
        },
      ],
    };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText(/Ana/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Aprovar" }));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar aprovação" }));
    expect(await screen.findByText(/Escreva o motivo/)).toBeTruthy();
    expect(m.rpc).not.toHaveBeenCalledWith("eva_payout_approve", expect.anything());

    fireEvent.change(screen.getByLabelText("Motivo da aprovação"), {
      target: { value: "Conferido com o contrato" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar aprovação" }));
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_payout_approve", {
        p_payout_id: "p1",
        p_reason: "Conferido com o contrato",
      }),
    );
  });

  const stuck = {
    id: "t1",
    beneficiaryName: "Bia",
    amountCents: 70000,
    kind: "commission",
    createdAt: "2026-11-03",
    failureReason: "O extrato mostra mais de um lançamento para esta ordem.",
    providerPayoutId: null,
    providerStatus: "REJECTED",
    failedNeedsConfirmation: false,
    idempotencyKey: "eva-payout:t1",
    ownPayout: false,
  };
  const parkedItem = {
    ...stuck,
    id: "s1",
    beneficiaryUserId: "u1",
    parkedReason: "account_replaced",
  };
  const sourceAccounts = [{ provider: "banco_x", environment: "production" }];
  const fill = (label: string, value: string) =>
    fireEvent.change(screen.getByLabelText(label), { target: { value } });
  const confirmDecision = () =>
    fireEvent.click(screen.getByRole("button", { name: "Confirmar decisão" }));

  it("mostra a ordem travada e só resolve como paga com número e motivo", async () => {
    answers.eva_payout_attention_list = { stuck: [stuck], parked: [], enabled: true };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText("Pagamentos travados")).toBeTruthy();
    expect(screen.getByText(/mais de um lançamento/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "O dinheiro saiu" }));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar decisão" }));
    expect(await screen.findByText(/Informe o número/)).toBeTruthy();
    fireEvent.change(screen.getByLabelText("Número do lançamento no banco"), {
      target: { value: "bank-1" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar decisão" }));
    expect(await screen.findByText(/Escreva o motivo/)).toBeTruthy();
    expect(m.rpc).not.toHaveBeenCalledWith("eva_payout_resolve", expect.anything());

    fireEvent.change(screen.getByLabelText("Motivo da decisão"), {
      target: { value: "Conferido no extrato" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar decisão" }));
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_payout_resolve", {
        p_payout_id: "t1",
        p_resolution: "paid",
        p_reason: "Conferido no extrato",
        p_provider_payout_id: "bank-1",
        p_confirm_bank_outcome: false,
      }),
    );
  });

  it("resolve como falha sem pedir número do banco", async () => {
    answers.eva_payout_attention_list = { stuck: [stuck], parked: [], enabled: true };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    fireEvent.click(await screen.findByRole("button", { name: "O dinheiro não saiu" }));
    expect(screen.queryByLabelText("Número do lançamento no banco")).toBeNull();
    fireEvent.change(screen.getByLabelText("Motivo da decisão"), {
      target: { value: "O extrato não mostra a saída" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar decisão" }));
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_payout_resolve", {
        p_payout_id: "t1",
        p_resolution: "failed",
        p_reason: "O extrato não mostra a saída",
        p_provider_payout_id: null,
        p_confirm_bank_outcome: false,
      }),
    );
    expect(await screen.findByText(/Nada foi reenviado/)).toBeTruthy();
  });

  it("fechar como falha o que o banco pode concluir mostra o status e pede confirmação", async () => {
    answers.eva_payout_attention_list = {
      stuck: [
        {
          ...stuck,
          providerPayoutId: "bank-1",
          providerStatus: "PROCESSING",
          failedNeedsConfirmation: true,
        },
      ],
      parked: [],
    };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText(/O banco aceitou e ainda está processando/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "O dinheiro não saiu" }));
    fill("Motivo da decisão", "O extrato não mostra a saída");
    confirmDecision();
    expect(await screen.findByText("Marque a confirmação para continuar.")).toBeTruthy();
    expect(m.rpc).not.toHaveBeenCalledWith("eva_payout_resolve", expect.anything());

    fireEvent.click(screen.getByRole("checkbox", { name: /não vai ser concluída/ }));
    confirmDecision();
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith(
        "eva_payout_resolve",
        expect.objectContaining({ p_resolution: "failed", p_confirm_bank_outcome: true }),
      ),
    );
  });

  it("a ordem da própria pessoa não oferece a ação", async () => {
    answers.eva_payout_attention_list = {
      stuck: [{ ...stuck, ownPayout: true }],
      parked: [],
      enabled: true,
    };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText(/Este pagamento é seu/)).toBeTruthy();
    expect(screen.queryByRole("button", { name: "O dinheiro saiu" })).toBeNull();
  });

  it("erro do banco vira frase, sem o código", async () => {
    answers.eva_payout_attention_list = { stuck: [stuck], parked: [], enabled: true };
    answers.eva_payout_resolve = new Error("payout_provider_id_in_use");
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    fireEvent.click(await screen.findByRole("button", { name: "O dinheiro saiu" }));
    fireEvent.change(screen.getByLabelText("Número do lançamento no banco"), {
      target: { value: "bank-1" },
    });
    fireEvent.change(screen.getByLabelText("Motivo da decisão"), {
      target: { value: "Conferido no extrato" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar decisão" }));
    expect(await screen.findByText("Este número do banco já está em outra ordem.")).toBeTruthy();
  });

  it("mostra por que a ordem aprovada está parada", async () => {
    answers.eva_payout_attention_list = {
      stuck: [],
      parked: [{ ...parkedItem, parkedReason: "account_pending" }],
      enabled: true,
    };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText("Pagamentos aprovados parados")).toBeTruthy();
    expect(screen.getByText("A conta do vendedor ainda está em análise.")).toBeTruthy();
    expect(screen.queryByRole("button", { name: "O dinheiro saiu" })).toBeNull();
  });

  it("ordem parada: registra a carteira na conta da empresa e ativa a pessoa", async () => {
    answers.eva_payout_attention_list = { stuck: [], parked: [parkedItem], sourceAccounts };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    fireEvent.click(await screen.findByRole("button", { name: "Registrar carteira" }));
    fill("Número da carteira no banco", "wallet-1");
    fill("Motivo da decisão", "Conta aberta com o banco");
    confirmDecision();
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_bank_person_wallet_set", {
        p_empresa_id: empresaId,
        p_user_id: "u1",
        p_provider: "banco_x",
        p_environment: "production",
        p_wallet_id: "wallet-1",
        p_reason: "Conta aberta com o banco",
      }),
    );
    expect(await screen.findByText("Carteira registrada e conta ativada.")).toBeTruthy();
  });

  it("ordem parada volta como nova ordem", async () => {
    answers.eva_payout_attention_list = { stuck: [], parked: [parkedItem], sourceAccounts };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    fireEvent.click(await screen.findByRole("button", { name: "Devolver como nova ordem" }));
    fill("Motivo da decisão", "O vendedor trocou de conta");
    confirmDecision();
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_payout_reopen", {
        p_payout_id: "s1",
        p_reason: "O vendedor trocou de conta",
        p_confirm_old_key_closed: false,
      }),
    );
    expect(await screen.findByText(/precisa de aprovação/)).toBeTruthy();
  });

  it("a ordem parada da própria pessoa não oferece a ação", async () => {
    answers.eva_payout_attention_list = {
      stuck: [],
      parked: [{ ...parkedItem, ownPayout: true }],
      sourceAccounts,
    };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText(/Este pagamento é seu/)).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Registrar carteira" })).toBeNull();
  });

  const failedItem = { ...stuck, id: "f1", keyOpenUntil: null };

  it("ordem que falhou tem caminho: abre nova ordem", async () => {
    answers.eva_payout_attention_list = { stuck: [], parked: [], failed: [failedItem] };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText("Pagamentos que falharam")).toBeTruthy();
    expect(screen.getByText(/O banco recusou/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Abrir nova ordem" }));
    fill("Motivo da decisão", "Saldo reposto na conta");
    confirmDecision();
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_payout_reopen", {
        p_payout_id: "f1",
        p_reason: "Saldo reposto na conta",
        p_confirm_old_key_closed: false,
      }),
    );
  });

  it("enquanto a chave antiga pode concluir, não oferece nova ordem", async () => {
    answers.eva_payout_attention_list = {
      stuck: [],
      parked: [],
      failed: [{ ...failedItem, keyOpenUntil: "2999-01-01T00:00:00Z" }],
    };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText(/ainda pode concluir a ordem antiga/)).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Abrir nova ordem" })).toBeNull();
  });

  it("chave vencida: a nova ordem pede a confirmação de que a antiga não concluiu", async () => {
    answers.eva_payout_attention_list = {
      stuck: [],
      parked: [],
      failed: [{ ...failedItem, keyOpenUntil: "2020-01-01T00:00:00Z" }],
    };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    fireEvent.click(await screen.findByRole("button", { name: "Abrir nova ordem" }));
    fill("Motivo da decisão", "O extrato segue sem a saída");
    fireEvent.click(screen.getByRole("checkbox", { name: /não vai ser concluída/ }));
    confirmDecision();
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith(
        "eva_payout_reopen",
        expect.objectContaining({ p_confirm_old_key_closed: true }),
      ),
    );
  });

  it("confere a cobrança: existe com número, e não existe sem número", async () => {
    answers.eva_gateway_charge_review_list = {
      items: [
        {
          id: "c1",
          amountCents: 9990,
          dueDate: "2026-11-20",
          method: "PIX",
          reviewReason: "gateway_charge_outcome_unknown",
          externalReference: "EVA-REF-1",
          externalChargeId: null,
        },
      ],
      enabled: true,
    };
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText("Cobranças em conferência")).toBeTruthy();
    expect(screen.getByText(/O envio não teve resposta/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "A cobrança existe" }));
    fireEvent.change(screen.getByLabelText("Número da cobrança no provedor"), {
      target: { value: "ext-1" },
    });
    fireEvent.change(screen.getByLabelText("Motivo da decisão"), {
      target: { value: "Conferido no painel" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar decisão" }));
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_gateway_charge_review_resolve", {
        p_charge_id: "c1",
        p_resolution: "OPEN",
        p_reason: "Conferido no painel",
        p_external_charge_id: "ext-1",
      }),
    );
  });

  it("flag desligada sem item aberto: o cartão não aparece", async () => {
    answers.eva_payout_attention_list = { stuck: [], parked: [], enabled: false };
    answers.eva_gateway_charge_review_list = { items: [], enabled: false };
    const { container } = wrap(<PayoutApprovalsCard empresaId={empresaId} flagEnabled={false} />);
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_gateway_charge_review_list", {
        p_empresa_id: empresaId,
      }),
    );
    await waitFor(() => expect(container.textContent).toBe(""));
    expect(m.rpc).not.toHaveBeenCalledWith("eva_payout_pending_list", expect.anything());
  });

  it("flag desligada com ordem travada: o cartão aparece e resolve", async () => {
    answers.eva_payout_attention_list = { stuck: [stuck], parked: [], enabled: false };
    answers.eva_gateway_charge_review_list = { items: [], enabled: false };
    wrap(<PayoutApprovalsCard empresaId={empresaId} flagEnabled={false} />);
    expect(await screen.findByText("Pagamentos travados")).toBeTruthy();
    expect(screen.queryByText("Pagamentos de comissão para aprovar")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "O dinheiro não saiu" }));
    fill("Motivo da decisão", "O extrato não mostra a saída");
    confirmDecision();
    await waitFor(() =>
      expect(m.rpc).toHaveBeenCalledWith("eva_payout_resolve", expect.anything()),
    );
  });

  it("flag desligada com cobrança em conferência: o cartão aparece", async () => {
    answers.eva_payout_attention_list = { stuck: [], parked: [], enabled: false };
    answers.eva_gateway_charge_review_list = {
      items: [
        {
          id: "c1",
          amountCents: 9990,
          dueDate: "2026-11-20",
          method: "PIX",
          reviewReason: "gateway_charge_outcome_unknown",
          externalReference: "EVA-REF-1",
          externalChargeId: null,
        },
      ],
      enabled: false,
    };
    wrap(<PayoutApprovalsCard empresaId={empresaId} flagEnabled={false} />);
    expect(await screen.findByText("Cobranças em conferência")).toBeTruthy();
  });

  it("flag desligada sem permissão: nada aparece", async () => {
    answers.eva_payout_attention_list = new Error("forbidden");
    answers.eva_gateway_charge_review_list = new Error("forbidden");
    const { container } = wrap(<PayoutApprovalsCard empresaId={empresaId} flagEnabled={false} />);
    await waitFor(() => expect(m.rpc).toHaveBeenCalled());
    await waitFor(() => expect(container.textContent).toBe(""));
  });

  it("leitura que falha oferece tentar de novo", async () => {
    answers.eva_payout_attention_list = new Error("rede");
    wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    expect(await screen.findByText("Não foi possível ler os pagamentos travados.")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Tentar novamente" })).toBeTruthy();
  });

  it("some quando a leitura é negada", async () => {
    answers.eva_payout_pending_list = new Error("forbidden");
    const { container } = wrap(<PayoutApprovalsCard empresaId={empresaId} />);
    await waitFor(() => expect(m.rpc).toHaveBeenCalled());
    await waitFor(() => expect(container.textContent).toBe(""));
  });
});
