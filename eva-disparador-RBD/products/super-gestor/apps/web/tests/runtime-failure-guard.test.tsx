// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { RequireModules } from "../src/auth/RequireModules";
import { TenantRuntimeProvider } from "../src/config/TenantRuntime";

describe("tenant runtime failure route guard", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.stubEnv("VITE_TENANT_PROFILE", "flow");
    vi.stubEnv("VITE_TENANT_RUNTIME_URL", "https://runtime.example.test/tenant");
    vi.stubGlobal("fetch", vi.fn().mockRejectedValue(new TypeError("runtime unavailable")));
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
    container.remove();
  });

  it("shows a blocking error and never renders an unentitled route after runtime fetch failure", async () => {
    await act(async () => {
      root.render(
        <TenantRuntimeProvider>
          <MemoryRouter initialEntries={["/telemedicine"]}>
            <Routes>
              <Route
                path="/telemedicine"
                element={
                  <RequireModules modules={["telemedicine"]}>
                    <main>Protected telemedicine content</main>
                  </RequireModules>
                }
              />
              <Route path="/" element={<main>Home</main>} />
            </Routes>
          </MemoryRouter>
        </TenantRuntimeProvider>,
      );
      await new Promise((resolve) => setTimeout(resolve, 0));
    });

    expect(container.querySelector('[role="alert"]')?.textContent).toContain(
      "O acesso foi bloqueado por segurança.",
    );
    expect(container.textContent).not.toContain("Protected telemedicine content");
  });
});
