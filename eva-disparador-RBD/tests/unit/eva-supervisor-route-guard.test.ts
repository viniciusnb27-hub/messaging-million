import { describe, expect, it } from "vitest";
import {
  resolveSupervisorActiveContext,
  resolveSupervisorRouteAccess,
  supervisorRouteFallback,
} from "@/lib/eva/supervisor-route-access";
import { getEvaRoleSurface } from "@/lib/eva/role-surface-registry";
import { SUPERVISOR_ROUTE_DEFINITIONS } from "@/lib/eva/supervisor-routes";

const runtime = (roles: string[] = ["supervisor"], capabilities: string[] = []) => ({
  userId: "user-1",
  empresaId: "empresa-1",
  roles,
  positionKeys: [],
  capabilities,
  businessUnitIds: [],
  primaryBusinessUnitId: null,
  featureFlags: {},
});

describe("supervisor route materialization", () => {
  it("materializes all approved supervisor routes, including the two frozen aliases", () => {
    expect(SUPERVISOR_ROUTE_DEFINITIONS.map(({ surfaceKey, path }) => [surfaceKey, path])).toEqual([
      ["supervisor.home", "/supervisao"],
      ["supervisor.work", "/supervisao/trabalho"],
      ["supervisor.team", "/supervisao/equipe"],
      ["supervisor.customers", "/supervisao/clientes"],
      ["supervisor.sales", "/supervisao/vendas"],
      ["supervisor.academy", "/supervisao/academy"],
      ["supervisor.results", "/supervisao/resultados"],
    ]);
  });

  it("denies a seller direct link even when the runtime has a wildcard capability", () => {
    const access = resolveSupervisorRouteAccess({
      pathname: "/supervisao/clientes",
      surfaceKey: "supervisor.customers",
      role: "seller",
      roles: ["seller"],
      activeContext: "seller",
      runtime: runtime(["seller"], ["*"]),
    });

    expect(access.allowed).toBe(false);
    expect(access.reason).toBe("role_denied");
    expect(
      supervisorRouteFallback({
        role: "seller",
        roles: ["seller"],
        activeContext: "seller",
        reason: access.reason,
      }),
    ).toBe("/crm/meu-dia");
  });

  it("requires the explicit supervisor context for a dual-role user", () => {
    expect(resolveSupervisorActiveContext(["seller", "supervisor"], "supervisor", "seller")).toBe(
      "seller",
    );
    expect(
      resolveSupervisorActiveContext(["seller", "supervisor"], "supervisor", "supervisor"),
    ).toBe("supervisor");

    const access = resolveSupervisorRouteAccess({
      pathname: "/supervisao/vendas",
      surfaceKey: "supervisor.sales",
      role: "supervisor",
      roles: ["seller", "supervisor"],
      activeContext: "seller",
      runtime: runtime(["seller", "supervisor"], ["supervision.team.read"]),
    });

    expect(access.allowed).toBe(false);
    expect(access.reason).toBe("context_denied");
  });

  it("keeps supervisor navigation on its scoped routes", () => {
    expect(getEvaRoleSurface("supervisor.work")?.route).toBe("/supervisao/trabalho");
    expect(getEvaRoleSurface("supervisor.team")?.route).toBe("/supervisao/equipe");
    expect(SUPERVISOR_ROUTE_DEFINITIONS.map(({ path }) => path)).not.toContain("/trabalho");
    expect(SUPERVISOR_ROUTE_DEFINITIONS.map(({ path }) => path)).not.toContain("/equipe");

    const workAccess = resolveSupervisorRouteAccess({
      pathname: "/supervisao/trabalho",
      routePath: "/supervisao/trabalho",
      surfaceKey: "supervisor.work",
      role: "supervisor",
      roles: ["supervisor"],
      activeContext: "supervisor",
      runtime: runtime(["supervisor"], ["supervision.workspace.read"]),
    });
    const teamAccess = resolveSupervisorRouteAccess({
      pathname: "/supervisao/equipe",
      routePath: "/supervisao/equipe",
      surfaceKey: "supervisor.team",
      role: "supervisor",
      roles: ["supervisor"],
      activeContext: "supervisor",
      runtime: runtime(["supervisor"], ["supervision.team.read"]),
    });

    expect(workAccess.allowed).toBe(true);
    expect(teamAccess.allowed).toBe(true);
  });

  it("allows a supervisor route only with its existing registry capability", () => {
    const access = resolveSupervisorRouteAccess({
      pathname: "/supervisao/resultados",
      surfaceKey: "supervisor.results",
      role: "supervisor",
      roles: ["supervisor"],
      activeContext: "supervisor",
      runtime: runtime(["supervisor"], ["supervision.results.read"]),
    });

    expect(access.allowed).toBe(true);
    expect(access.reason).toBe("allowed");
  });

  it("preserves the existing C-Level/Admin destination on denied supervisor links", () => {
    expect(
      supervisorRouteFallback({
        role: "admin",
        roles: ["admin"],
        activeContext: null,
        reason: "role_denied",
      }),
    ).toBe("/dashboard");
    expect(
      supervisorRouteFallback({
        role: "c_level",
        roles: ["c_level"],
        activeContext: null,
        reason: "role_denied",
      }),
    ).toBe("/dashboard");
  });

  it("falls back to seller when a saved supervisor context loses its capability", () => {
    const activeContext = resolveSupervisorActiveContext(
      ["seller", "supervisor"],
      "supervisor",
      "supervisor",
    );
    const access = resolveSupervisorRouteAccess({
      pathname: "/supervisao",
      surfaceKey: "supervisor.home",
      role: "supervisor",
      roles: ["seller", "supervisor"],
      activeContext,
      runtime: runtime(["seller", "supervisor"], ["sales.workspace.read"]),
    });

    expect(access).toMatchObject({ allowed: false, reason: "capability_denied" });
    expect(
      supervisorRouteFallback({
        role: "supervisor",
        roles: ["seller", "supervisor"],
        activeContext,
        reason: access.reason,
      }),
    ).toBe("/crm/meu-dia");
  });
});
