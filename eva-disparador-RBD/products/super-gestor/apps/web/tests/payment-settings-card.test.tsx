// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "celomar", payments: { gateway: "ASAAS" } },
    modules: ["integrations"],
    loading: false,
    hasModule: () => true,
  }),
}));

const { PaymentSettingsCard } = await import("../src/components/payments");
const { resetMockPaymentSettings } = await import("../src/lib/payment-settings");

// Valor falso, só para teste.
const FAKE_KEY = "fake-asaas-key-for-component-test-0000";
const WEBHOOK_URL = "https://projeto.supabase.co/functions/v1/gestor-asaas-webhook";

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

async function waitFor(assertion: () => void, timeout = 3000) {
  const started = Date.now();
  for (;;) {
    try {
      assertion();
      return;
    } catch (error) {
      if (Date.now() - started > timeout) throw error;
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 25));
      });
    }
  }
}

function typeInto(input: HTMLInputElement, value: string) {
  // React só percebe a mudança se o valor passar pelo setter nativo do elemento.
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set;
  setter?.call(input, value);
  input.dispatchEvent(new Event("input", { bubbles: true }));
}

function buttonByText(container: HTMLElement, text: string): HTMLButtonElement {
  const button = Array.from(container.querySelectorAll("button")).find((item) =>
    item.textContent?.includes(text),
  );
  if (!button) throw new Error(`Botão "${text}" não encontrado`);
  return button;
}

describe("PaymentSettingsCard", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    resetMockPaymentSettings();
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  async function renderCard() {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <PaymentSettingsCard webhookUrl={WEBHOOK_URL} />
        </QueryClientProvider>,
      );
    });
    await waitFor(() => expect(container.textContent).toContain("Gateway ativo"));
  }

  it("guides the Asaas setup and stores the key without ever showing it back", async () => {
    await renderCard();

    expect(container.textContent).toContain("Recebimentos");
    expect(container.textContent).toContain("Chave pendente");
    expect(container.textContent).toContain("Webhook pendente");
    const webhookInput = container.querySelector<HTMLInputElement>(
      'input[aria-label="URL do webhook"]',
    );
    expect(webhookInput?.value).toBe(WEBHOOK_URL);

    const keyInput = container.querySelector<HTMLInputElement>('input[name="asaas-api-key"]');
    expect(keyInput?.type).toBe("password");

    await act(async () => buttonByText(container, "Gerar token do webhook").click());
    const tokenInput = container.querySelector<HTMLInputElement>(
      'input[aria-label="Token do webhook"]',
    );
    expect(tokenInput?.value).toMatch(/^[0-9a-f]{64}$/);
    const token = tokenInput?.value ?? "";

    await act(async () => typeInto(keyInput!, FAKE_KEY));
    await act(async () => buttonByText(container, "Salvar chave e token").click());

    await waitFor(() => expect(container.textContent).toContain("Chave configurada"));
    await waitFor(() => expect(container.textContent).toContain("Webhook configurado"));
    const keyAfterSave = container.querySelector<HTMLInputElement>('input[name="asaas-api-key"]');
    expect(keyAfterSave?.value).toBe("");
    expect(keyAfterSave?.placeholder).toContain("Chave configurada");
    expect(container.querySelector('input[aria-label="Token do webhook"]')).toBeNull();
    expect(container.innerHTML).not.toContain(FAKE_KEY);
    expect(container.innerHTML).not.toContain(token);
  });

  it("lets the administrator switch the partner to Manual", async () => {
    await renderCard();
    const saveGateway = buttonByText(container, "Salvar gateway");
    expect(saveGateway.disabled).toBe(true);

    const manual = container.querySelector<HTMLInputElement>(
      'input[name="payment-gateway"][value="MANUAL"]',
    );
    await act(async () => manual?.click());
    expect(container.querySelector('input[name="asaas-environment"]')).toBeNull();
    expect(buttonByText(container, "Salvar gateway").disabled).toBe(false);

    await act(async () => buttonByText(container, "Salvar gateway").click());
    await waitFor(() => expect(container.textContent).toContain("Não usada"));
    expect(container.querySelector('input[name="asaas-api-key"]')).toBeNull();
  });

  it("warns before moving Asaas to production", async () => {
    await renderCard();
    const production = container.querySelector<HTMLInputElement>(
      'input[name="asaas-environment"][value="PRODUCTION"]',
    );
    await act(async () => production?.click());
    expect(container.textContent).toContain("Em Produção as cobranças são reais.");
  });
});
