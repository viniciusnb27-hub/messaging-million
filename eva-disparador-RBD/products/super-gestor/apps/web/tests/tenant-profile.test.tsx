// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { TenantRuntimeProvider, useTenantRuntime } from "../src/config/TenantRuntime";

function TenantSlug() {
  const { tenant, hasModule } = useTenantRuntime();
  return (
    <main>
      <span data-testid="slug">{tenant.slug}</span>
      <span data-testid="vehicles">{hasModule("vehicle_sales") ? "sim" : "não"}</span>
    </main>
  );
}

describe("perfil local do tenant (VITE_TENANT_PROFILE)", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.stubEnv("VITE_TENANT_RUNTIME_URL", "");
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    vi.unstubAllEnvs();
    container.remove();
  });

  async function renderSlug(profile: string) {
    vi.stubEnv("VITE_TENANT_PROFILE", profile);
    await act(async () => {
      root.render(
        <TenantRuntimeProvider>
          <TenantSlug />
        </TenantRuntimeProvider>,
      );
    });
    return {
      slug: container.querySelector('[data-testid="slug"]')?.textContent,
      vehicles: container.querySelector('[data-testid="vehicles"]')?.textContent,
    };
  }

  it("celomar carrega o tenant celomar-patrimonio com venda de veículos", async () => {
    expect(await renderSlug("celomar")).toEqual({ slug: "celomar-patrimonio", vehicles: "sim" });
  });

  it("flow carrega o tenant do EVA Flow", async () => {
    const { slug } = await renderSlug("flow");
    expect(slug).not.toBe("celomar-patrimonio");
  });
});
