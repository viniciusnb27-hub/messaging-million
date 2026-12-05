import { readFileSync } from "node:fs";
import { isValidElement, type ReactNode } from "react";
import { Navigate } from "react-router-dom";
import { describe, expect, it } from "vitest";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";
import { getVisibleSpaceDestinations } from "@/lib/eva/c-level-navigation";
import { DEMO_SCREEN_REDIRECTS } from "@/lib/eva/demo-screens";
import { isHiddenWorkspaceHref } from "@/lib/eva/v11/hidden-workspaces";
import {
  EVA_OPERATING_DOMAIN_ROUTES,
  EVA_V11_FINANCE_BALANCE_ROUTES,
  EVA_V11_FINANCE_OPERATION_ROUTES,
  EVA_V11_PLANNED_ROUTES,
} from "@/lib/eva/v11/planned-routes";

const read = (path: string) => readFileSync(path, "utf8");
const appSource = read("src/App.tsx").replace(/\s+/g, " ");

function containsRedirect(node: ReactNode): boolean {
  if (!isValidElement(node)) return false;
  if (node.type === Navigate) return true;
  const children = (node.props as { children?: ReactNode }).children;
  if (Array.isArray(children)) return children.some(containsRedirect);
  return containsRedirect(children);
}

const registeredRoutes = [
  ...EVA_V11_PLANNED_ROUTES,
  ...EVA_OPERATING_DOMAIN_ROUTES,
  ...EVA_V11_FINANCE_OPERATION_ROUTES,
  ...EVA_V11_FINANCE_BALANCE_ROUTES,
] as ReadonlyArray<{ path: string; element: ReactNode }>;

/** A real screen: registered somewhere, and not a redirect to another place. */
function rendersRealScreen(href: string) {
  const planned = registeredRoutes.find(
    (route) =>
      route.path === href || new RegExp(`^${route.path.replace(/:[^/]+/g, "[^/]+")}$`).test(href),
  );
  if (planned) return !containsRedirect(planned.element);
  const registered = [`path="${href}"`, `path="${href}/*"`].find((needle) =>
    appSource.includes(needle),
  );
  if (!registered) return false;
  return !appSource.includes(`${registered} element={<Navigate`);
}

const allDestinations = C_LEVEL_SPACES.flatMap((space) =>
  space.items.map((item) => ({ space: space.id, ...item })),
);

describe("C-Level space navigation", () => {
  it("never points a C-Level destination at a hidden placeholder or a demo screen", () => {
    for (const item of allDestinations) {
      expect(isHiddenWorkspaceHref(item.href), `${item.space} → ${item.href}`).toBe(false);
      expect(item.href in DEMO_SCREEN_REDIRECTS, `${item.space} → ${item.href}`).toBe(false);
    }
  });

  it("registers every C-Level destination as a real screen, not a redirect", () => {
    for (const item of allDestinations) {
      expect(rendersRealScreen(item.href), `${item.space} → ${item.href}`).toBe(true);
    }
  });

  it("keeps hrefs unique inside each space", () => {
    for (const space of C_LEVEL_SPACES) {
      const hrefs = space.items.map((item) => item.href);
      expect(new Set(hrefs).size).toBe(hrefs.length);
    }
  });

  it("keeps link-only hubs, thin screens and unfinished screens off the menu", () => {
    // The routes stay registered; they just do not compete for a place in the menu.
    for (const href of [
      "/financeiro/controle",
      "/canais-venda",
      "/ajuste-ia",
      "/integracoes/mcp",
      "/agentes/orquestra",
    ]) {
      expect(
        allDestinations.some((item) => item.href === href),
        href,
      ).toBe(false);
    }
    expect(allDestinations.some((item) => item.availability === "preparation")).toBe(false);
    const page = read("src/pages/v11/CLevelSpacesPage.tsx");
    expect(page).not.toContain("Próximas fases");
  });

  it("hides Live Map and Notion from navigation while preserving guarded routes", () => {
    expect(allDestinations.some((item) => item.href === "/sistema/live-map")).toBe(false);
    expect(allDestinations.some((item) => item.href === "/integracoes/notion")).toBe(false);
    expect(read("src/lib/eva/v11/planned-routes.tsx")).toContain('path: "/sistema/live-map"');
  });

  it("builds the hub pages from the single navigation source", () => {
    const page = read("src/pages/v11/CLevelSpacesPage.tsx");
    expect(page).toContain('getVisibleSpaceDestinations("company"');
    expect(page).toContain('getVisibleSpaceDestinations("eva_system"');
    // The only literal href left is the demo-only infrastructure screen.
    expect(page.match(/href: "\//g) ?? []).toHaveLength(1);
  });

  it("shows owner-only screens only to the server-confirmed owner", () => {
    const base = {
      userId: "u",
      empresaId: "e",
      roles: ["c_level"],
      positionKeys: [],
      capabilities: ["*"],
      businessUnitIds: [],
      primaryBusinessUnitId: null,
      featureFlags: {},
      ownerCLevel: false,
    };
    const operator = getVisibleSpaceDestinations("eva_system", base).map((item) => item.href);
    const owner = getVisibleSpaceDestinations("eva_system", { ...base, ownerCLevel: true }).map(
      (item) => item.href,
    );
    expect(operator).not.toContain("/integracoes");
    expect(owner).toContain("/integracoes");
    expect(owner).toContain("/sistema/saude");
    // Dados públicos foi escondida pelo dono (26/10).
    expect(owner).not.toContain("/integracoes/dados-publicos");
    expect(owner).not.toContain("/sistema");
  });

  it("hides destinations the runtime capabilities cannot open", () => {
    const context = {
      userId: "u",
      empresaId: "e",
      roles: ["c_level"],
      positionKeys: [],
      capabilities: ["executive.read"],
      businessUnitIds: [],
      primaryBusinessUnitId: null,
      featureFlags: {},
      ownerCLevel: true,
    };
    const hrefs = getVisibleSpaceDestinations("company", context).map((item) => item.href);
    expect(hrefs).not.toContain("/admin/users");
    expect(hrefs).not.toContain("/gestao/equipe");
  });
});
