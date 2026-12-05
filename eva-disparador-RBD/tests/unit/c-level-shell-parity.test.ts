import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { getDesktopEvaNavItems } from "@/components/eva/nav";
import { C_LEVEL_SPACES, hasExecutiveShellAccess } from "@/lib/eva/c-level-spaces";
import { EVA_OPERATING_DOMAIN_ROUTES, EVA_V11_PLANNED_ROUTES } from "@/lib/eva/v11/planned-routes";
import { resolveEvaPostLoginPath } from "@/lib/eva/v11/workspace-routing";

const source = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

describe("C-Level shell parity", () => {
  it("keeps the seven executive spaces in the executive shell", () => {
    expect(C_LEVEL_SPACES).toHaveLength(7);
    expect(getDesktopEvaNavItems("c_level", true).map((item) => item.href)).toEqual([
      ...C_LEVEL_SPACES.map((space) => space.href),
      "/academy",
    ]);
    expect(getDesktopEvaNavItems("admin").map((item) => item.href)).not.toEqual(
      C_LEVEL_SPACES.map((space) => space.href),
    );
  });

  it("registers Empresa and Sistema EVA as real C-Level routes", () => {
    const routes = [...EVA_V11_PLANNED_ROUTES, ...EVA_OPERATING_DOMAIN_ROUTES];
    expect(routes.find((route) => route.path === "/empresa")).toEqual(
      expect.objectContaining({ moduleKey: "company" }),
    );
    expect(routes.find((route) => route.path === "/sistema")).toEqual(
      expect.objectContaining({ moduleKey: "eva-system" }),
    );
    expect(routes.find((route) => route.path === "/trabalho")).toEqual(
      expect.objectContaining({ moduleKey: "work.actions" }),
    );
  });

  it("does not put Sistema EVA inside the company-management shell", () => {
    const routes = source("src/lib/eva/v11/planned-routes.tsx");
    const systemRoute = routes.slice(routes.indexOf('moduleKey: "eva-system"'));
    expect(systemRoute.slice(0, systemRoute.indexOf("moduleKey:", 1))).not.toContain(
      "managementShell(<EvaSystemCLevelSpacePage />)",
    );
  });

  it("keeps mobile navigation free of hardcoded legacy routes", () => {
    const layout = source("src/components/AppLayout.tsx");
    const mobileStart = layout.indexOf('aria-label="Navegação principal mobile"');
    expect(mobileStart).toBeGreaterThan(-1);
    const mobileBlock = layout.slice(mobileStart, layout.indexOf("</nav>", mobileStart));

    expect(mobileBlock).toContain("mobileItems.map");
    expect(mobileBlock).not.toMatch(/\/(?:dashboard|reports|crm|financeiro|settings|admin\/users)/);
    expect(mobileBlock).not.toContain("legacy");
  });

  it("gives a C-Level operator the same shell without changing owner authority", () => {
    const operatorContext = {
      userId: "operator",
      empresaId: "empresa",
      roles: ["c_level"],
      positionKeys: [],
      capabilities: [],
      businessUnitIds: [],
      primaryBusinessUnitId: null,
      featureFlags: {},
      ownerCLevel: false,
    };

    expect(hasExecutiveShellAccess("c_level", operatorContext)).toBe(true);
    expect(hasExecutiveShellAccess("c_level", { ...operatorContext, capabilities: ["*"] })).toBe(
      true,
    );
    expect(hasExecutiveShellAccess("seller", { ...operatorContext, capabilities: ["*"] })).toBe(
      false,
    );
    expect(
      getDesktopEvaNavItems("c_level", hasExecutiveShellAccess("c_level", operatorContext)),
    ).toEqual([...C_LEVEL_SPACES, expect.objectContaining({ title: "Academy", href: "/academy" })]);
    expect(
      resolveEvaPostLoginPath({
        role: "c_level",
        isCLevel: true,
        context: operatorContext,
      }),
    ).toBe("/dashboard");
  });

  it("sends the server-confirmed C-Level owner to the material dashboard", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "c_level",
        isCLevel: true,
        context: {
          userId: "owner",
          empresaId: "empresa",
          roles: ["c_level"],
          positionKeys: ["ceo"],
          capabilities: ["*"],
          businessUnitIds: [],
          primaryBusinessUnitId: null,
          featureFlags: {},
          ownerCLevel: true,
        },
      }),
    ).toBe("/dashboard");
    expect(resolveEvaPostLoginPath({ role: "admin", isCLevel: true, context: null })).toBe("/crm");
  });
});
