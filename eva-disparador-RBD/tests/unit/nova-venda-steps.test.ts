import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  checarNumero,
  criarVenda,
  customerKindFor,
  emptyDraft,
  isDraftDirty,
  isUnknownParamError,
  maskPhone,
  mobimedicalPlans,
  nextStep,
  origemParam,
  parseChecagem,
  phoneIsComplete,
  prefillFor,
  prevStep,
  stepErrors,
  stepIsValid,
  withPlan,
  withProduct,
} from "@/lib/eva/vender/nova-venda-steps";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (name: string, args: unknown) => mocks.rpc(name, args) },
}));

const EMPRESA = "11111111-1111-4111-8111-111111111111";
const LEAD = "22222222-2222-4222-8222-222222222222";

beforeEach(() => mocks.rpc.mockReset());

describe("máscara e validação", () => {
  it("mascara celular e fixo enquanto digita e tira o 55", () => {
    expect(maskPhone("4")).toBe("(4");
    expect(maskPhone("41999")).toBe("(41) 999");
    expect(maskPhone("4133334444")).toBe("(41) 3333-4444");
    expect(maskPhone("41999990000")).toBe("(41) 99999-0000");
    expect(maskPhone("+55 41 99999-0000")).toBe("(41) 99999-0000");
    expect(maskPhone("")).toBe("");
  });

  it("só considera completo com DDD e 8 ou 9 dígitos", () => {
    expect(phoneIsComplete("(41) 9999")).toBe(false);
    expect(phoneIsComplete("(41) 99999-0000")).toBe(true);
    expect(phoneIsComplete("(41) 3333-4444")).toBe(true);
  });

  it("valida cada passo", () => {
    const d = emptyDraft();
    expect(stepErrors("whatsapp", d).phone).toBe("Informe o WhatsApp do cliente.");
    expect(stepErrors("whatsapp", { ...d, phone: "(41) 99" }).phone).toMatch(/inválido/);
    expect(stepIsValid("whatsapp", { ...d, phone: "(41) 99999-0000" })).toBe(true);
    expect(stepErrors("produto", d).plan).toBe("Escolha o plano.");
    expect(stepIsValid("produto", { ...d, planCode: "INDIVIDUAL" })).toBe(true);
    expect(stepErrors("cliente", d).name).toBe("Informe o nome do cliente.");
    const ok = { ...d, customer: { ...d.customer, name: "Ana" } };
    expect(stepIsValid("cliente", ok)).toBe(true);
    expect(
      stepErrors("cliente", { ...ok, customer: { ...ok.customer, document: "123" } }).document,
    ).toBe("CPF ou CNPJ inválido.");
  });
});

describe("passos e rascunho", () => {
  it("avança e volta sem sair dos limites", () => {
    expect(nextStep("whatsapp")).toBe("produto");
    expect(nextStep("cliente")).toBe("cliente");
    expect(prevStep("cliente")).toBe("produto");
    expect(prevStep("whatsapp")).toBe("whatsapp");
  });

  it("rascunho vazio não é sujo; digitar suja", () => {
    expect(isDraftDirty(emptyDraft())).toBe(false);
    expect(isDraftDirty({ ...emptyDraft(), phone: "(4" })).toBe(true);
    expect(isDraftDirty({ ...emptyDraft(), planCode: "DUAL" })).toBe(true);
  });

  it("troca de produto zera plano; plano acerta vidas", () => {
    const d = { ...emptyDraft(), planCode: "FAMILY", lives: 5 };
    expect(withProduct(d, "MOBIMEDICAL")).toBe(d);
    expect(withProduct(d, "MOBIPEDIDOS")).toMatchObject({ planCode: null, lives: 1 });
    const plans = mobimedicalPlans();
    const by = (code: string) => plans.find((p) => p.planCode === code)!;
    expect(withPlan(d, by("DUAL")).lives).toBe(2);
    expect(withPlan(emptyDraft(), by("FAMILY")).lives).toBe(3);
    expect(withPlan(d, by("INDIVIDUAL")).lives).toBe(1);
  });

  it("tipo de cliente: plano só de empresa ou CNPJ", () => {
    const plans = mobimedicalPlans();
    const d = emptyDraft();
    expect(customerKindFor(d, plans.find((p) => p.planCode === "COMPANY_LIVES")!)).toBe("COMPANY");
    expect(customerKindFor(d, null)).toBe("PERSON");
    const cnpj = { ...d, customer: { ...d.customer, document: "12.345.678/0001-95" } };
    expect(customerKindFor(cnpj, null)).toBe("COMPANY");
  });

  it("prefill leva o documento limpo e a marca sem conversa", () => {
    const d = {
      ...emptyDraft(),
      planCode: "DUAL",
      lives: 2,
      customer: { ...emptyDraft().customer, name: " Ana ", document: "529.982.247-25" },
    };
    expect(prefillFor(d, "PERSON", true)).toEqual({
      kind: "PERSON",
      plan: "DUAL",
      lives: 2,
      document: "52998224725",
      name: "Ana",
      semConversa: true,
    });
  });
});

describe("checagem", () => {
  it("interpreta as respostas do servidor", () => {
    expect(parseChecagem({ status: "livre", whatsappValidado: true })).toEqual({
      status: "livre",
      whatsappValidado: true,
    });
    expect(parseChecagem({ status: "meu", leadId: LEAD })).toEqual({ status: "meu", leadId: LEAD });
    expect(parseChecagem({ status: "outro" })).toEqual({ status: "outro" });
    expect(parseChecagem({ status: "meu", leadId: "x" })).toBeNull();
  });

  it("chama eva_vendedor_venda_checar", async () => {
    mocks.rpc.mockResolvedValue({ data: { status: "bloqueado" }, error: null });
    await expect(checarNumero(EMPRESA, "(41) 99999-0000")).resolves.toEqual({
      status: "bloqueado",
    });
    expect(mocks.rpc).toHaveBeenCalledWith(
      "eva_vendedor_venda_checar",
      expect.objectContaining({ p_empresa_id: EMPRESA, p_telefone: "(41) 99999-0000" }),
    );
  });
});

describe("criar venda", () => {
  const draft = {
    ...emptyDraft("MOBIPEDIDOS"),
    phone: "(41) 99999-0000",
    customer: { ...emptyDraft().customer, name: "Loja", document: "" },
  };

  it("origem de campo grava pap; balcão não", () => {
    expect(origemParam("field")).toBe("pap");
    expect(origemParam("desk")).toBeNull();
  });

  it("manda produto e origem", async () => {
    mocks.rpc.mockResolvedValue({
      data: { status: "criado", leadId: LEAD, whatsappValidado: false },
      error: null,
    });
    await criarVenda(EMPRESA, draft, "field");
    expect(mocks.rpc).toHaveBeenCalledWith(
      "eva_vendedor_venda_criar",
      expect.objectContaining({ p_product_code: "MOBIPEDIDOS", p_origem: "pap" }),
    );
  });

  it("banco antigo: repete sem os parâmetros novos", async () => {
    mocks.rpc
      .mockResolvedValueOnce({
        data: null,
        error: { code: "PGRST202", message: "Could not find the function" },
      })
      .mockResolvedValueOnce({ data: { status: "outro" }, error: null });
    await expect(criarVenda(EMPRESA, draft, "desk")).resolves.toEqual({ status: "outro" });
    expect(mocks.rpc).toHaveBeenCalledTimes(2);
    expect(mocks.rpc.mock.calls[1][1]).not.toHaveProperty("p_product_code");
    expect(mocks.rpc.mock.calls[1][1]).not.toHaveProperty("p_origem");
  });

  it("outro erro não repete", async () => {
    mocks.rpc.mockResolvedValue({ data: null, error: { message: "documento_invalido" } });
    await expect(criarVenda(EMPRESA, draft, "desk")).rejects.toThrow("CPF ou CNPJ inválido.");
    expect(mocks.rpc).toHaveBeenCalledTimes(1);
    expect(isUnknownParamError({ message: "x" })).toBe(false);
  });
});
