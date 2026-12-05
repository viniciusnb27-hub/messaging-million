import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { useState } from "react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ rpc: vi.fn(), invoke: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    rpc: (name: string, args: unknown) => mocks.rpc(name, args),
    functions: { invoke: (name: string, args: unknown) => mocks.invoke(name, args) },
  },
}));

import { CustomerForm } from "@/components/eva/vender/CustomerForm";
import { ProposalPanel } from "@/components/eva/vender/ProposalPanel";
import type { CustomerDraft } from "@/lib/eva/vender/contract";

const EMPRESA = "11111111-1111-4111-8111-111111111111";
const LEAD = "22222222-2222-4222-8222-222222222222";

const EMPTY: CustomerDraft = {
  name: "",
  phone: "",
  document: "",
  companyLegalName: "",
  email: "",
  postalCode: "",
  city: "",
  state: "",
};

function Harness({
  kind,
  initial = EMPTY,
  aiFilled,
}: {
  kind: "PERSON" | "COMPANY";
  initial?: CustomerDraft;
  aiFilled?: (keyof CustomerDraft)[];
}) {
  const [value, setValue] = useState(initial);
  return <CustomerForm value={value} onChange={setValue} kind={kind} aiFilled={aiFilled} />;
}

beforeEach(() => {
  mocks.rpc.mockReset();
  mocks.invoke.mockReset();
  window.localStorage.clear();
  window.sessionStorage.clear();
  vi.stubGlobal(
    "fetch",
    vi.fn(async () => ({ ok: false, json: async () => ({}) })),
  );
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

describe("CustomerForm", () => {
  it("aplica máscara de CPF e telefone, e avisa CPF inválido", () => {
    render(<Harness kind="PERSON" />);
    fireEvent.change(screen.getByLabelText(/^WhatsApp/), { target: { value: "41999990000" } });
    expect((screen.getByLabelText(/^WhatsApp/) as HTMLInputElement).value).toBe("(41) 99999-0000");
    fireEvent.change(screen.getByLabelText(/^CPF/), { target: { value: "11111111111" } });
    expect((screen.getByLabelText(/^CPF/) as HTMLInputElement).value).toBe("111.111.111-11");
    expect(screen.getByRole("alert").textContent).toContain("CPF inválido");
    fireEvent.change(screen.getByLabelText(/^CPF/), { target: { value: "52998224725" } });
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("marca os campos que a IA preencheu", () => {
    render(<Harness kind="PERSON" initial={{ ...EMPTY, name: "Ana" }} aiFilled={["name"]} />);
    expect(screen.getByText("da IA, confirme")).toBeTruthy();
  });

  it("CNPJ válido preenche razão social, e CEP preenche cidade e UF", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string) => ({
        ok: true,
        json: async () =>
          url.includes("/cnpj/")
            ? { razao_social: "Padaria Pão Quente LTDA", municipio: "", uf: "", cep: "" }
            : { city: "Curitiba", state: "PR", street: "Rua XV" },
      })),
    );
    render(<Harness kind="COMPANY" />);
    fireEvent.change(screen.getByLabelText(/^CNPJ/), { target: { value: "11222333000181" } });
    await waitFor(() =>
      expect((screen.getByLabelText(/^Razão social/) as HTMLInputElement).value).toBe(
        "Padaria Pão Quente LTDA",
      ),
    );
    fireEvent.change(screen.getByLabelText(/^CEP/), { target: { value: "80010000" } });
    await waitFor(() =>
      expect((screen.getByLabelText(/^Cidade/) as HTMLInputElement).value).toBe("Curitiba"),
    );
    expect((screen.getByLabelText(/^UF/) as HTMLInputElement).value).toBe("PR");
  });

  it("segue à mão quando a consulta falha", async () => {
    render(<Harness kind="COMPANY" />);
    fireEvent.change(screen.getByLabelText(/^CNPJ/), { target: { value: "11222333000181" } });
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect((screen.getByLabelText(/^Razão social/) as HTMLInputElement).value).toBe("");
    expect(screen.queryByRole("alert")).toBeNull();
  });
});

describe("ProposalPanel", () => {
  const quote = {
    lives: 1,
    monthlyAmountCents: 3990,
    unitAmountCents: 3990,
    extraPersonAmountCents: null,
    extraPersonMaxLives: null,
  };
  const saved = {
    proposalId: "55555555-5555-4555-8555-555555555555",
    leadId: LEAD,
    customerKind: "PERSON",
    planCode: "INDIVIDUAL",
    lives: 1,
    unitAmountCents: 3990,
    monthlyAmountCents: 3990,
    billingMode: "PREPAID",
    status: "SENT",
    validUntil: "2026-11-16",
  };

  function wireRpc(proposals: unknown[]) {
    mocks.rpc.mockImplementation(async (name: string) => {
      if (name === "eva_seller_proposal_quote") return { data: quote, error: null };
      if (name === "eva_seller_proposals_for_lead") return { data: proposals, error: null };
      if (name === "eva_seller_proposal_save") return { data: saved, error: null };
      if (name === "eva_sales_proposal_send") return { data: { enabled: false }, error: null };
      return { data: null, error: { message: "function not found" } };
    });
    mocks.invoke.mockResolvedValue({ data: {}, error: null });
  }

  const props = {
    empresaId: EMPRESA,
    leadId: LEAD,
    contactName: "Ana Souza",
    productCode: "MOBIMEDICAL" as const,
    conversationId: "44444444-4444-4444-8444-444444444444",
  };

  it("cota pelo servidor, valida o CPF e envia a proposta avisando o cliente", async () => {
    wireRpc([]);
    render(
      <MemoryRouter>
        <ProposalPanel {...props} />
      </MemoryRouter>,
    );
    await waitFor(() => expect(screen.getByText("R$ 39,90")).toBeTruthy());
    const send = screen.getByRole("button", { name: "Enviar proposta" }) as HTMLButtonElement;
    expect(send.disabled).toBe(true);

    fireEvent.change(screen.getByLabelText(/^CPF/), { target: { value: "52998224725" } });
    await waitFor(() => expect(send.disabled).toBe(false));
    fireEvent.click(send);

    await waitFor(() => expect(mocks.invoke).toHaveBeenCalled());
    const save = mocks.rpc.mock.calls.find(([name]) => name === "eva_seller_proposal_save");
    expect(save?.[1]).toMatchObject({
      p_input: {
        holderCpf: "52998224725",
        planCode: "INDIVIDUAL",
        send: true,
        billingMode: "PREPAID",
      },
    });
    const [, body] = mocks.invoke.mock.calls[0] ?? [];
    expect((body as { body: { text: string } }).body.text).toContain("Sua proposta da MobiMedical");
  });

  async function sendWithoutConversation(firstContact: unknown) {
    wireRpc([]);
    const base = mocks.rpc.getMockImplementation();
    mocks.rpc.mockImplementation(async (name: string, args: unknown) =>
      name === "eva_vendedor_primeiro_contato_enfileirar" ? firstContact : base?.(name, args),
    );
    render(
      <MemoryRouter>
        <ProposalPanel {...props} conversationId={null} />
      </MemoryRouter>,
    );
    await waitFor(() => expect(screen.getByText("R$ 39,90")).toBeTruthy());
    fireEvent.change(screen.getByLabelText(/^CPF/), { target: { value: "52998224725" } });
    const send = screen.getByRole("button", { name: "Enviar proposta" }) as HTMLButtonElement;
    await waitFor(() => expect(send.disabled).toBe(false));
    fireEvent.click(send);
  }

  it("lead sem conversa: a Eva confirma a venda sozinha", async () => {
    await sendWithoutConversation({
      data: { status: "queued", message: "ok", scheduledFor: null },
      error: null,
    });
    await waitFor(() =>
      expect(screen.getByText(/A Eva vai confirmar a compra com o cliente/)).toBeTruthy(),
    );
    expect(mocks.invoke).not.toHaveBeenCalled();
  });

  it("sem a RPC no banco vale como desligada e mostra o plano B", async () => {
    await sendWithoutConversation({ data: null, error: { message: "function not found" } });
    await waitFor(() => expect(screen.getByText(/Plano B/)).toBeTruthy());
    expect(screen.getByText(/confirmação automática está desligada/)).toBeTruthy();
  });

  it("mostra a proposta aberta com o próximo passo e a linha do tempo", async () => {
    wireRpc([saved]);
    render(
      <MemoryRouter>
        <ProposalPanel {...props} />
      </MemoryRouter>,
    );
    await waitFor(() =>
      expect(screen.getByText(/Proposta enviada\. O cliente aceita/)).toBeTruthy(),
    );
    expect(screen.getByLabelText("Andamento da proposta").textContent).toContain(
      "Rascunho (feito)",
    );
    expect(screen.getByText("Aguardando o aceite do cliente")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Cancelar proposta" })).toBeTruthy();
  });

  it("rascunho vai para o sessionStorage sem telefone completo nem CPF", async () => {
    wireRpc([]);
    render(
      <MemoryRouter>
        <ProposalPanel {...props} />
      </MemoryRouter>,
    );
    await waitFor(() => expect(screen.getByText("R$ 39,90")).toBeTruthy());
    fireEvent.change(screen.getByLabelText(/^Nome do cliente/), { target: { value: "Ana Souza" } });
    fireEvent.change(screen.getByLabelText(/^WhatsApp/), { target: { value: "41999991234" } });
    fireEvent.change(screen.getByLabelText(/^CPF/), { target: { value: "52998224725" } });
    const key = `eva.vender.draft.v1:${LEAD}`;
    await waitFor(() => expect(window.sessionStorage.getItem(key)).toBeTruthy(), { timeout: 2000 });
    const raw = window.sessionStorage.getItem(key) ?? "";
    expect(JSON.parse(raw).customer).toEqual({
      name: "Ana Souza",
      companyLegalName: "",
      phoneLast4: "1234",
    });
    expect(raw).not.toContain("99999");
    expect(raw).not.toContain("52998224725");
    expect(window.localStorage.getItem(key)).toBeNull();
  });

  it("produto desligado aparece desabilitado com o motivo", async () => {
    wireRpc([]);
    render(
      <MemoryRouter>
        <ProposalPanel {...props} />
      </MemoryRouter>,
    );
    await waitFor(() => expect(screen.getByRole("radio", { name: /MobiPedidos/ })).toBeTruthy());
    const pedidos = screen.getByRole("radio", { name: /MobiPedidos/ }) as HTMLButtonElement;
    expect(pedidos.disabled).toBe(true);
    expect(pedidos.textContent).toContain("desligada");
  });
});
