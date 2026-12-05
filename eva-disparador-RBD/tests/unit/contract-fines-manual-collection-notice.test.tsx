import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { ContractFinesManualCollectionNotice } from "@/components/eva/ContractFinesManualCollectionNotice";

const state = vi.hoisted(() => ({
  data: null as unknown,
  inputs: [] as Array<{ name: string; args: unknown; enabled?: boolean }>,
}));

vi.mock("@/lib/eva/v11/api", () => ({
  useEvaV11ReadModel: (input: { name: string; args: unknown; enabled?: boolean }) => {
    state.inputs.push(input);
    return { data: state.data, isLoading: false, isError: false };
  },
}));

afterEach(() => {
  cleanup();
  state.data = null;
  state.inputs = [];
});

describe("manual fine collection notice", () => {
  it("lists the fines the automatic collection handed to the finance team", () => {
    state.data = {
      items: [
        {
          collectionId: "k1",
          contractNumber: "C-1",
          customerName: "Pessoa Teste",
          amountCents: 19767,
          rounds: 3,
          lastDueDate: "2026-11-10",
        },
      ],
      totalCents: 19767,
    };
    render(<ContractFinesManualCollectionNotice empresaId="e1" />);
    expect(state.inputs[0]).toMatchObject({
      name: "eva_finance_contract_fines_manual_collection",
      args: { p_empresa_id: "e1" },
      enabled: true,
    });
    expect(screen.getByRole("status").textContent).toContain(
      "1 multa de cancelamento para cobrar manualmente",
    );
    expect(screen.getByText(/Pessoa Teste/).textContent).toContain("contrato C-1");
    expect(screen.getByText(/venceu em 10\/11\/2026/).textContent).toContain("3 tentativas");
  });

  it("renders nothing when there is no fine or no company", () => {
    state.data = { items: [], totalCents: 0 };
    const { container } = render(<ContractFinesManualCollectionNotice empresaId="e1" />);
    expect(container.innerHTML).toBe("");
    render(<ContractFinesManualCollectionNotice />);
    expect(state.inputs[1]).toMatchObject({ enabled: false });
  });
});
