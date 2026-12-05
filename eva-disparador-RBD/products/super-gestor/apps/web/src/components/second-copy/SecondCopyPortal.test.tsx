// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { contrastRatio, brandStyle } from "./brand";
import { describeVehicle, maskPlate } from "./format";
import { buildMockVehicleReceivables } from "./mock";
import { classifyPortalError, callPortal, type PortalInvoke } from "./portal-client";
import { SecondCopyPortal } from "./SecondCopyPortal";
import {
  buttonByText,
  click,
  inputByLabel,
  mount,
  typeInto,
  waitFor,
  type Mounted,
} from "./test-utils";
import type { SecondCopyFlowOptions } from "./use-second-copy-flow";

const branding = {
  shortName: "Celomar",
  productName: "Celomar — Patrimônio e Recebíveis",
  primaryColor: "#101A2E",
  secondaryColor: "#3156D3",
  accentColor: "#B89245",
  backgroundColor: "#F4F6FA",
  supportPhone: "A_DEFINIR",
};

function flowOptions(overrides: Partial<SecondCopyFlowOptions> = {}): SecondCopyFlowOptions {
  return {
    mode: "mock",
    invoke: vi.fn<PortalInvoke>(),
    tenantSlug: "celomar-patrimonio",
    gateway: "ASAAS",
    tokenMinutes: 15,
    mockReceivables: () => buildMockVehicleReceivables(new Date(2026, 9, 17)),
    ...overrides,
  };
}

async function reachList(container: HTMLElement) {
  await typeInto(inputByLabel(container, "CPF ou CNPJ"), "52998224725");
  await click(buttonByText(container, "Receber código"));
  await waitFor(() => expect(container.querySelector("h1")?.textContent).toBe("Digite o código"));
  await typeInto(inputByLabel(container, "Código de segurança"), "123456");
  await click(buttonByText(container, "Acessar parcelas"));
  await waitFor(() =>
    expect(container.querySelector("h1")?.textContent).toBe("Escolha uma parcela"),
  );
}

describe("SecondCopyPortal em modo demonstração", () => {
  let mounted: Mounted | undefined;

  afterEach(async () => {
    await mounted?.unmount();
    mounted = undefined;
  });

  it("vai do CPF ao Pix com QR fictício e discriminação do valor", async () => {
    mounted = await mount(
      <SecondCopyPortal
        branding={branding}
        allowedMethods={["PIX", "BOLETO"]}
        flow={flowOptions()}
      />,
    );
    const { container } = mounted;
    expect(container.textContent).toContain("Ambiente de demonstração");
    // Contato "A_DEFINIR" não aparece para o cliente.
    expect(container.textContent).not.toContain("A_DEFINIR");

    await reachList(container);
    expect(document.activeElement?.tagName).toBe("H1");

    const first = container.querySelector<HTMLButtonElement>(
      'button[aria-label^="Selecionar parcela 3"]',
    );
    expect(first?.getAttribute("aria-label")).toContain("Fiat Argo Drive 1.0, placa RTA-**21");
    expect(first?.textContent).not.toContain("RTA4F21");
    expect(first?.textContent).toContain("Vencida há 12 dias");
    await click(first!);
    expect(first?.getAttribute("aria-pressed")).toBe("true");

    await click(buttonByText(container, "Emitir Pix"));
    await waitFor(() => expect(container.querySelector("h1")?.textContent).toBe("Pix disponível"));
    expect(container.querySelector("img")?.getAttribute("src")).toMatch(
      /^data:image\/png;base64,iVBOR/,
    );
    expect(container.querySelectorAll("code")).toHaveLength(1);
    expect(container.textContent).toContain("Juros de mora");
    expect(container.textContent).toContain("Este Pix vale até");

    await click(buttonByText(container, "Voltar às parcelas"));
    expect(container.querySelector("h1")?.textContent).toBe("Escolha uma parcela");
  });

  it("emite boleto com linha digitável e link do PDF", async () => {
    mounted = await mount(
      <SecondCopyPortal
        branding={branding}
        allowedMethods={["PIX", "BOLETO"]}
        flow={flowOptions()}
      />,
    );
    await reachList(mounted.container);
    await click(mounted.container.querySelector('button[aria-label^="Selecionar parcela 1"]')!);
    await click(buttonByText(mounted.container, "Emitir boleto"));
    await waitFor(() =>
      expect(mounted!.container.querySelector("h1")?.textContent).toBe("Boleto disponível"),
    );
    expect(mounted.container.textContent).toContain("Linha digitável");
    expect(mounted.container.textContent).toContain("Abrir boleto em PDF");
  });

  it("só oferece as formas de pagamento liberadas pelo parceiro", async () => {
    mounted = await mount(
      <SecondCopyPortal branding={branding} allowedMethods={["PIX"]} flow={flowOptions()} />,
    );
    await reachList(mounted.container);
    await click(mounted.container.querySelector('button[aria-label^="Selecionar parcela 1"]')!);
    expect(() => buttonByText(mounted!.container, "Emitir boleto")).toThrow();
    expect(buttonByText(mounted.container, "Emitir Pix")).toBeTruthy();
  });
});

describe("SecondCopyPortal com o portal real", () => {
  let mounted: Mounted | undefined;

  afterEach(async () => {
    await mounted?.unmount();
    mounted = undefined;
  });

  it("mostra a tela de sessão expirada quando o servidor recusa o token", async () => {
    const receivables = buildMockVehicleReceivables(new Date(2026, 9, 17));
    const sessionError = Object.assign(new Error("Edge Function returned a non-2xx status code"), {
      context: {
        status: 422,
        json: () => Promise.resolve({ error: { message: "Sessão expirada ou inválida." } }),
      },
    });
    const invoke = vi.fn<PortalInvoke>((_name, { body }) => {
      if (body.action === "request") {
        return Promise.resolve({
          data: { accepted: true, challengeId: "c1", destinationMasked: "(11) *****-0182" },
          error: null,
        });
      }
      if (body.action === "verify") {
        return Promise.resolve({
          data: { token: "t1", expiresAt: "2099-01-01T00:00:00Z", receivables },
          error: null,
        });
      }
      return Promise.resolve({ data: null, error: sessionError });
    });

    mounted = await mount(
      <SecondCopyPortal
        branding={branding}
        allowedMethods={["PIX", "BOLETO"]}
        flow={flowOptions({ mode: "live", invoke })}
      />,
    );
    const { container } = mounted;
    await typeInto(inputByLabel(container, "CPF ou CNPJ"), "52998224725");
    await click(buttonByText(container, "Receber código"));
    await waitFor(() => expect(container.textContent).toContain("(11) *****-0182"));
    expect(invoke).toHaveBeenCalledWith("gestor-public-payment-portal", {
      body: { action: "request", tenantSlug: "celomar-patrimonio", identifier: "52998224725" },
    });
    await typeInto(inputByLabel(container, "Código de segurança"), "654321");
    await click(buttonByText(container, "Acessar parcelas"));
    await waitFor(() =>
      expect(container.querySelector("h1")?.textContent).toBe("Escolha uma parcela"),
    );

    await click(container.querySelector('button[aria-label^="Selecionar parcela 3"]')!);
    await click(buttonByText(container, "Emitir Pix"));
    await waitFor(() =>
      expect(container.querySelector("h1")?.textContent).toBe("Sua sessão expirou"),
    );
    await click(buttonByText(container, "Começar de novo"));
    expect(container.querySelector("h1")?.textContent).toBe("Consulte suas parcelas");
  });

  it("não revela se o CPF existe quando o portal não devolve desafio", async () => {
    const invoke = vi.fn<PortalInvoke>(() =>
      Promise.resolve({ data: { accepted: true }, error: null }),
    );
    mounted = await mount(
      <SecondCopyPortal
        branding={branding}
        allowedMethods={["PIX"]}
        flow={flowOptions({ mode: "live", invoke })}
      />,
    );
    await typeInto(inputByLabel(mounted.container, "CPF ou CNPJ"), "52998224725");
    await click(buttonByText(mounted.container, "Receber código"));
    await waitFor(() =>
      expect(mounted!.container.textContent).toContain("Se este CPF ou CNPJ estiver cadastrado"),
    );
    expect(mounted.container.querySelector("h1")?.textContent).toBe("Consulte suas parcelas");
  });
});

describe("apoio: placa, marca e erros", () => {
  it("mascara a placa e separa o modelo", () => {
    expect(maskPlate("RTA4F21")).toBe("RTA-**21");
    expect(maskPlate("abc-1234")).toBe("ABC-**34");
    expect(describeVehicle({ assetName: "Chevrolet Onix LT · SFD2B47" })).toEqual({
      model: "Chevrolet Onix LT",
      plate: "SFD-**47",
    });
    expect(
      describeVehicle({ assetName: "Onix", vehicleModel: "Onix LT", vehiclePlate: "SFD2B47" }),
    ).toEqual({
      model: "Onix LT",
      plate: "SFD-**47",
    });
    expect(describeVehicle({ assetName: "Plano Familiar" })).toEqual({ model: "Plano Familiar" });
  });

  it("garante contraste mínimo com as cores do parceiro", () => {
    const style = brandStyle({
      primaryColor: "#FFE066",
      secondaryColor: "#9AD1FF",
      accentColor: "#B89245",
      backgroundColor: "#FFFFFF",
    }) as Record<string, string>;
    expect(style["--sc-brand-text"]).toBe("#101A2E");
    expect(style["--sc-action"]).toBe("#101A2E");
    expect(contrastRatio(style["--sc-action"] ?? "", "#FFFFFF")).toBeGreaterThanOrEqual(4.5);
    const dark = brandStyle({
      primaryColor: "#101A2E",
      secondaryColor: "#3156D3",
      accentColor: "#B89245",
      backgroundColor: "#F4F6FA",
    }) as Record<string, string>;
    expect(dark["--sc-brand-text"]).toBe("#FFFFFF");
    expect(dark["--sc-action"]).toBe("#3156D3");
  });

  it("traduz erros do portal", async () => {
    expect(classifyPortalError("Sessão expirada ou inválida.").kind).toBe("SESSION_EXPIRED");
    expect(classifyPortalError("Código inválido.", 422).kind).toBe("INVALID_CODE");
    expect(classifyPortalError("Failed to fetch").kind).toBe("NETWORK");
    expect(classifyPortalError("Recebível não encontrado.", 422).message).toBe(
      "Recebível não encontrado.",
    );
    const internal = classifyPortalError("Não foi possível processar a solicitação.", 500);
    expect(internal.message).toContain("Tente de novo");
    await expect(
      callPortal(() => Promise.reject(new TypeError("Failed to fetch")), {}),
    ).rejects.toMatchObject({ kind: "NETWORK" });
  });
});
