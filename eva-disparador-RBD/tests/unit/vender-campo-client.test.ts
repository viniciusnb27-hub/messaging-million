// @vitest-environment jsdom
import { beforeEach, describe, expect, it, vi } from "vitest";

const rawRpc = vi.hoisted(() => vi.fn());
vi.mock("@/integrations/supabase/rpc", () => ({ rawRpc }));

import { MOCK_FIELD_SALES, MOCK_FIELD_TODAY } from "@/components/eva/vender/mock";
import {
  CampoOfflineError,
  EMPTY_FIELD_MISSION,
  EMPTY_FIELD_SALES,
  clearFieldLeadDraft,
  deriveSaleStage,
  inviteText,
  shouldHighlightQr,
  fetchFieldMissionToday,
  fetchFieldSalesToday,
  fetchFieldSellerCode,
  fieldChipDigits,
  fieldCheckin,
  fieldQrLink,
  loadFieldLeadDraft,
  loadFieldLeadPhoneHint,
  missionProducts,
  noteFieldLead,
  saveFieldLeadDraft,
  setFieldVisitStatus,
  visitCallHref,
  visitRouteHref,
  visitWhatsappHref,
} from "@/lib/eva/vender/campo-client";
import { FIELD_SELLER_CODE_PATTERN, RPC } from "@/lib/eva/vender/contract";

beforeEach(() => {
  rawRpc.mockReset();
  window.localStorage.clear();
  vi.spyOn(navigator, "onLine", "get").mockReturnValue(true);
});

describe("missão e vendas de hoje", () => {
  it("lê a missão com o schema do contrato", async () => {
    rawRpc.mockResolvedValue({ data: MOCK_FIELD_TODAY, error: null });
    const result = await fetchFieldMissionToday("emp");
    expect(rawRpc).toHaveBeenCalledWith(RPC.fieldMissionToday, { p_empresa_id: "emp" });
    expect(result.mission?.city).toBe("Araucária");
    expect(result.visits).toHaveLength(1);
  });

  it.each([
    ["enabled=false", { data: { ...MOCK_FIELD_TODAY, enabled: false }, error: null }],
    ["sem missão", { data: { enabled: true, mission: null, visits: [] }, error: null }],
    ["formato inválido", { data: { foo: 1 }, error: null }],
    ["RPC ainda inexistente", { data: null, error: { message: "Could not find the function" } }],
  ])("devolve vazio (sem erro) quando %s", async (_name, response) => {
    rawRpc.mockResolvedValue(response);
    expect(await fetchFieldMissionToday("emp")).toEqual(EMPTY_FIELD_MISSION);
  });

  it("falha de rede vira CampoOfflineError", async () => {
    rawRpc.mockResolvedValue({ data: null, error: { message: "TypeError: Failed to fetch" } });
    await expect(fetchFieldMissionToday("emp")).rejects.toBeInstanceOf(CampoOfflineError);
  });

  it("sem conexão no aparelho também", async () => {
    vi.spyOn(navigator, "onLine", "get").mockReturnValue(false);
    rawRpc.mockResolvedValue({ data: null, error: { message: "x" } });
    await expect(fetchFieldSalesToday("emp")).rejects.toBeInstanceOf(CampoOfflineError);
  });

  it("lê as vendas e a comissão prevista", async () => {
    rawRpc.mockResolvedValue({ data: MOCK_FIELD_SALES, error: null });
    const result = await fetchFieldSalesToday("emp");
    expect(result.commissionForecastCents).toBe(9990);
    rawRpc.mockResolvedValue({ data: { enabled: false }, error: null });
    expect(await fetchFieldSalesToday("emp")).toEqual(EMPTY_FIELD_SALES);
  });
});

describe("ações", () => {
  it("manda status da visita e check-in sem posição quando o vendedor não quis", async () => {
    rawRpc.mockResolvedValue({ data: null, error: null });
    await setFieldVisitStatus("emp", "v1", "sold");
    expect(rawRpc).toHaveBeenLastCalledWith(RPC.fieldVisitSetStatus, {
      p_empresa_id: "emp",
      p_visit_id: "v1",
      p_status: "sold",
    });
    await fieldCheckin("emp", "m1", null);
    expect(rawRpc).toHaveBeenLastCalledWith(RPC.fieldCheckin, {
      p_empresa_id: "emp",
      p_mission_id: "m1",
      p_lat: null,
      p_lng: null,
    });
    await fieldCheckin("emp", "m1", { lat: -25.5, lng: -49.4 });
    expect(rawRpc).toHaveBeenLastCalledWith(
      RPC.fieldCheckin,
      expect.objectContaining({ p_lat: -25.5, p_lng: -49.4 }),
    );
  });

  it("erro do servidor vira mensagem em português; rede vira offline", async () => {
    rawRpc.mockResolvedValue({ data: null, error: { message: "boom" } });
    await expect(setFieldVisitStatus("emp", "v1", "done")).rejects.toThrow(/Não foi possível/);
    rawRpc.mockResolvedValue({ data: null, error: { message: "Failed to fetch" } });
    await expect(setFieldVisitStatus("emp", "v1", "done")).rejects.toBeInstanceOf(
      CampoOfflineError,
    );
  });

  it("anota lead com origem pap", async () => {
    rawRpc.mockResolvedValue({ data: { status: "criado", leadId: "x" }, error: null });
    expect(await noteFieldLead("emp", { name: " Ana ", phone: "41999990000" })).toBe("criado");
    expect(rawRpc).toHaveBeenCalledWith(
      RPC.vendedorVendaCriar,
      expect.objectContaining({ p_origem: "pap", p_nome: "Ana", p_documento: null }),
    );
    rawRpc.mockResolvedValue({ data: { status: "outro" }, error: null });
    expect(await noteFieldLead("emp", { name: "Ana", phone: "41999990000" })).toBe("ja_existe");
    rawRpc.mockResolvedValue({ data: { status: "bloqueado" }, error: null });
    expect(await noteFieldLead("emp", { name: "Ana", phone: "41999990000" })).toBe("bloqueado");
  });
});

describe("código do vendedor e link do QR", () => {
  it("aceita texto puro ou objeto e valida o formato", async () => {
    rawRpc.mockResolvedValue({ data: "abc123", error: null });
    expect(await fetchFieldSellerCode()).toEqual({ code: "ABC123", chipDigits: null });
    rawRpc.mockResolvedValue({ data: { code: "ZZ9900", chip: "+55 41 99999-1111" }, error: null });
    expect(await fetchFieldSellerCode()).toEqual({ code: "ZZ9900", chipDigits: "5541999991111" });
    rawRpc.mockResolvedValue({ data: "curto", error: null });
    expect(await fetchFieldSellerCode()).toBeNull();
    rawRpc.mockResolvedValue({ data: null, error: { message: "não existe" } });
    expect(await fetchFieldSellerCode()).toBeNull();
  });

  it("monta o link wa.me com o código que o inbound reconhece", () => {
    const link = fieldQrLink("MOBIMEDICAL", { code: "ABC123", chipDigits: null });
    expect(link).toMatch(/^https:\/\/wa\.me\/5541997264473\?text=/);
    const text = decodeURIComponent(link?.split("text=")[1] ?? "");
    expect(FIELD_SELLER_CODE_PATTERN.exec(text)?.[1]).toBe("ABC123");
    expect(text).toContain("MobiMedical");
  });

  it("outros produtos só têm QR quando o servidor informa o chip", () => {
    expect(fieldQrLink("MOBIPEDIDOS", { code: "ABC123", chipDigits: null })).toBeNull();
    expect(fieldChipDigits("MOBIPEDIDOS", "5541988887777")).toBe("5541988887777");
    expect(fieldQrLink("MOBIPEDIDOS", { code: "ABC123", chipDigits: "5541988887777" })).toContain(
      "5541988887777",
    );
    expect(fieldQrLink("MOBIMEDICAL", null)).toBeNull();
  });

  it("filtra os produtos da missão", () => {
    expect(missionProducts(["MOBIMEDICAL", "OUTRO", "MOBIPEDIDOS"])).toEqual([
      "MOBIMEDICAL",
      "MOBIPEDIDOS",
    ]);
  });
});

describe("atalhos de um toque", () => {
  it("rota, ligação e WhatsApp", () => {
    expect(visitRouteHref("Rua A, 1 - Centro")).toBe(
      "https://www.google.com/maps/dir/?api=1&destination=Rua%20A%2C%201%20-%20Centro",
    );
    expect(visitCallHref("(41) 99999-0000")).toBe("tel:+5541999990000");
    expect(visitWhatsappHref("(41) 99999-0000")).toBe("https://wa.me/5541999990000");
    expect(visitCallHref("123")).toBeNull();
    expect(visitWhatsappHref(null)).toBeNull();
  });
});

describe("rascunho local", () => {
  it("guarda, lê e limpa; sem localStorage não quebra", () => {
    saveFieldLeadDraft({ name: "Ana", phone: "(41) 99999-1234" });
    expect(loadFieldLeadDraft()).toEqual({ name: "Ana", phone: "" });
    expect(loadFieldLeadPhoneHint()).toBe("1234");
    const stored = window.sessionStorage.getItem("eva.campo.lead-rascunho") ?? "";
    expect(stored).not.toContain("99999");
    expect(window.localStorage.getItem("eva.campo.lead-rascunho")).toBeNull();
    clearFieldLeadDraft();
    expect(loadFieldLeadDraft()).toEqual({ name: "", phone: "" });
    window.sessionStorage.setItem("eva.campo.lead-rascunho", "{lixo");
    expect(loadFieldLeadDraft()).toEqual({ name: "", phone: "" });
    vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => {
      throw new Error("cheio");
    });
    expect(() => saveFieldLeadDraft({ name: "A", phone: "" })).not.toThrow();
  });
});

describe("status ao vivo da venda", () => {
  const base = {
    leadId: "l",
    contactName: "Ana",
    conversationId: null,
    transferredAt: "2026-11-09T10:00:00Z",
    captured: {
      vidas: null,
      tipoCliente: null,
      nome: null,
      email: null,
      cpfMasked: null,
      cnpjMasked: null,
      empresa: null,
    },
    lastMessages: [],
    lastCustomerMessage: null,
    proposal: null,
    payment: null,
  } as const;
  const proposal = (status: "SENT" | "ACCEPTED" | "CONFIRMED") => ({
    proposalId: "p",
    status,
    validUntil: null,
    monthlyAmountCents: 100,
    billingMode: "PREPAID" as const,
    lives: 1,
  });

  it("avança da oportunidade criada até o pagamento", () => {
    expect(deriveSaleStage(null)).toBe(0);
    expect(deriveSaleStage({ ...base })).toBe(0);
    expect(deriveSaleStage({ ...base, proposal: proposal("SENT") })).toBe(1);
    expect(deriveSaleStage({ ...base, proposal: proposal("ACCEPTED") })).toBe(2);
    expect(
      deriveSaleStage({
        ...base,
        proposal: proposal("CONFIRMED"),
        payment: {
          contractStatus: "active",
          firstInstallmentStatus: "paid",
          firstInstallmentDueDate: null,
          paidInstallments: 1,
        },
      }),
    ).toBe(3);
  });

  it("QR em destaque só em disabled ou opted_out", () => {
    expect(shouldHighlightQr("disabled")).toBe(true);
    expect(shouldHighlightQr("opted_out")).toBe(true);
    for (const s of [
      "queued",
      "already_sent",
      "has_conversation",
      "no_open_proposal",
      "not_allowed",
      null,
    ] as const)
      expect(shouldHighlightQr(s)).toBe(false);
  });

  it("convite carrega o link", () => {
    expect(inviteText("https://wa.me/1")).toContain("https://wa.me/1");
  });
});
