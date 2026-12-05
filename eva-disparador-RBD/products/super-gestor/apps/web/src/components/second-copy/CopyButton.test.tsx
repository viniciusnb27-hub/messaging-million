// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { CopyButton } from "./CopyButton";
import { PaymentStep } from "./PaymentStep";
import { buttonByText, click, mount, waitFor, type Mounted } from "./test-utils";
import type { IssuedPayment } from "./types";

const PIX_PAYLOAD = "00020101021226800014br.gov.bcb.pix2558pix.exemplo.invalid/qr/v2/TESTE6304ABCD";

function stubClipboard(writeText: (value: string) => Promise<void>) {
  Object.defineProperty(navigator, "clipboard", {
    configurable: true,
    value: { writeText },
  });
}

describe("CopyButton", () => {
  let mounted: Mounted | undefined;

  beforeEach(() => {
    vi.useRealTimers();
  });

  afterEach(async () => {
    await mounted?.unmount();
    mounted = undefined;
    Reflect.deleteProperty(navigator, "clipboard");
    vi.useRealTimers();
  });

  it("copia o código Pix e avisa que deu certo", async () => {
    const writeText = vi.fn(() => Promise.resolve());
    stubClipboard(writeText);
    mounted = await mount(
      <CopyButton
        value={PIX_PAYLOAD}
        label="Copiar código Pix"
        copiedLabel="Código Pix copiado!"
        copiedMessage="Código Pix copiado. Agora cole no app do seu banco."
      />,
    );

    const button = buttonByText(mounted.container, "Copiar código Pix");
    await click(button);

    expect(writeText).toHaveBeenCalledWith(PIX_PAYLOAD);
    await waitFor(() => expect(button.textContent).toBe("Código Pix copiado!"));
    expect(button.dataset.state).toBe("copied");
    const status = mounted.container.querySelector('[role="status"]');
    expect(status?.getAttribute("aria-live")).toBe("polite");
    expect(status?.textContent).toBe("Código Pix copiado. Agora cole no app do seu banco.");
  });

  it("volta ao texto original depois de alguns segundos", async () => {
    stubClipboard(() => Promise.resolve());
    mounted = await mount(<CopyButton value="abc" label="Copiar" resetAfterMs={50} />);
    const button = buttonByText(mounted.container, "Copiar");
    await click(button);
    await waitFor(() => expect(button.textContent).toBe("Copiado!"));
    await waitFor(() => expect(button.textContent).toBe("Copiar"));
  });

  it("usa o método alternativo quando a área de transferência moderna falha", async () => {
    stubClipboard(() => Promise.reject(new Error("bloqueado")));
    const execCommand = vi.fn(() => true);
    Object.defineProperty(document, "execCommand", { configurable: true, value: execCommand });
    mounted = await mount(<CopyButton value="abc" label="Copiar" />);
    const button = buttonByText(mounted.container, "Copiar");
    await click(button);
    await waitFor(() => expect(button.dataset.state).toBe("copied"));
    expect(execCommand).toHaveBeenCalledWith("copy");
    Reflect.deleteProperty(document, "execCommand");
  });

  it("explica como copiar à mão quando nada funciona", async () => {
    stubClipboard(() => Promise.reject(new Error("bloqueado")));
    Object.defineProperty(document, "execCommand", { configurable: true, value: () => false });
    mounted = await mount(<CopyButton value="abc" label="Copiar" />);
    const button = buttonByText(mounted.container, "Copiar");
    await click(button);
    await waitFor(() => expect(button.dataset.state).toBe("failed"));
    const status = mounted.container.querySelector('[role="status"]');
    expect(status?.textContent).toContain("copiar manualmente");
    expect(button.textContent).toBe("Copiar");
    Reflect.deleteProperty(document, "execCommand");
  });
});

describe("PaymentStep: cópia do Pix e do boleto", () => {
  let mounted: Mounted | undefined;

  afterEach(async () => {
    await mounted?.unmount();
    mounted = undefined;
    Reflect.deleteProperty(navigator, "clipboard");
  });

  const amounts = {
    originalCents: 128990n,
    discountCents: 0n,
    lateFeeCents: 2580n,
    lateInterestCents: 516n,
    totalCents: 132086n,
  };

  it("mostra o QR do Pix, copia o código e informa a validade", async () => {
    const writeText = vi.fn(() => Promise.resolve());
    stubClipboard(writeText);
    const payment: IssuedPayment = {
      method: "PIX",
      amounts,
      pix: {
        payload: PIX_PAYLOAD,
        imageSrc: "data:image/png;base64,iVBORw0KGgo=",
        expiresAt: "2099-12-31T23:59:00",
      },
    };
    mounted = await mount(<PaymentStep payment={payment} onBack={vi.fn()} />);

    const image = mounted.container.querySelector("img");
    expect(image?.getAttribute("src")).toBe("data:image/png;base64,iVBORw0KGgo=");
    expect(image?.getAttribute("alt")).toBe("QR code Pix para pagar R$ 1.320,86");
    expect(mounted.container.querySelector("h1")?.textContent).toBe("Pix disponível");
    expect(mounted.container.textContent).toContain("Este Pix vale até 31/12/2099 às 23:59.");
    expect(mounted.container.textContent).toContain("pode levar alguns minutos");

    await click(buttonByText(mounted.container, "Copiar código Pix"));
    expect(writeText).toHaveBeenCalledWith(PIX_PAYLOAD);
    await waitFor(() =>
      expect(buttonByText(mounted!.container, "Código Pix copiado!")).toBeTruthy(),
    );
  });

  it("copia a linha digitável só com números e oferece o PDF", async () => {
    const writeText = vi.fn(() => Promise.resolve());
    stubClipboard(writeText);
    const payment: IssuedPayment = {
      method: "BOLETO",
      amounts,
      boleto: {
        identificationField: "00190.00009 01234.567004 00000.000000 1 00000000000000",
        bankSlipUrl: "https://exemplo.test/boleto.pdf",
      },
    };
    mounted = await mount(<PaymentStep payment={payment} onBack={vi.fn()} />);

    expect(mounted.container.querySelector("code")?.textContent).toBe(
      "00190.00009 01234.567004 00000.000000 1 00000000000000",
    );
    await click(buttonByText(mounted.container, "Copiar linha digitável"));
    expect(writeText).toHaveBeenCalledWith("00190000090123456700400000000000100000000000000");

    const link = Array.from(mounted.container.querySelectorAll("a")).find((item) =>
      item.textContent?.includes("Abrir boleto em PDF"),
    );
    expect(link?.getAttribute("href")).toBe("https://exemplo.test/boleto.pdf");
    expect(link?.getAttribute("rel")).toContain("noopener");
  });

  it("avisa quando o Pix já venceu", async () => {
    const payment: IssuedPayment = {
      method: "PIX",
      amounts,
      pix: { payload: PIX_PAYLOAD, expiresAt: "2000-01-01T00:00:00Z" },
    };
    mounted = await mount(<PaymentStep payment={payment} onBack={vi.fn()} />);
    expect(mounted.container.textContent).toContain("Este Pix venceu");
    expect(mounted.container.querySelector("img")).toBeNull();
  });
});
