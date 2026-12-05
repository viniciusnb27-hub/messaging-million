// @vitest-environment jsdom
import { beforeEach, describe, expect, it } from "vitest";
import {
  clearSelectedEmpresaId,
  ensureSelectedEmpresaId,
  getSelectedEmpresaId,
  rankEmpresasForDefault,
  setSelectedEmpresaId,
} from "@/lib/empresa-selection";
import { scoreEmpresaRuntimeContext } from "@/hooks/useEmpresaRuntimeContexts";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

const MOBI = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const FREE = "c6f8e25e-0000-4000-8000-000000000000";

function context(overrides: Partial<EvaV11RuntimeContext>): EvaV11RuntimeContext {
  return {
    userId: "owner",
    empresaId: "x",
    roles: [],
    positionKeys: [],
    capabilities: [],
    businessUnitIds: [],
    primaryBusinessUnitId: null,
    featureFlags: {},
    ...overrides,
  };
}

describe("default company choice", () => {
  beforeEach(() => {
    window.localStorage.clear();
    window.sessionStorage.clear();
  });

  it("scores the C-Level owner and executive flags above a plain membership", () => {
    const owner = scoreEmpresaRuntimeContext(
      context({
        ownerCLevel: true,
        roles: ["c_level"],
        capabilities: ["*"],
        featureFlags: { "eva.executive_bi": true, "eva.team_management": true },
      }),
    );
    const member = scoreEmpresaRuntimeContext(context({ capabilities: ["executive.read"] }));
    expect(owner).toBeGreaterThan(member ?? 0);
    expect(scoreEmpresaRuntimeContext(null)).toBeNull();
    expect(scoreEmpresaRuntimeContext(context({ degraded: true, ownerCLevel: true }))).toBeNull();
  });

  it("ranks by access, then the name", () => {
    const empresas = [
      { id: FREE, name: "Freemobi", score: 0 },
      { id: MOBI, name: "MobiMedical", score: 1540 },
      { id: "z", name: "Alfa", score: 0 },
    ];
    expect(rankEmpresasForDefault(empresas)).toEqual([MOBI, "z", FREE]);
    expect(
      rankEmpresasForDefault([
        { id: "b", name: "Beta", score: null },
        { id: "a", name: "Alfa", score: null },
      ]),
    ).toEqual(["a", "b"]);
    expect(rankEmpresasForDefault([...empresas].reverse())).toEqual(
      rankEmpresasForDefault(empresas),
    );
  });

  it("replaces an automatic alphabetical pick with the richest company", () => {
    // What the owner had: Freemobi stored by the old automatic choice, no marker.
    window.localStorage.setItem("eva:selected-empresa:owner", FREE);
    expect(ensureSelectedEmpresaId("owner", [FREE, MOBI], [MOBI, FREE])).toBe(MOBI);
    expect(getSelectedEmpresaId("owner")).toBe(MOBI);
  });

  it("ignores a company picked in the old switcher and clears its keys", () => {
    window.localStorage.setItem("eva:selected-empresa:owner", FREE);
    window.localStorage.setItem("eva:selected-empresa-source:owner", "manual");
    window.localStorage.setItem("eva:recent-empresas:owner", JSON.stringify([FREE]));
    expect(ensureSelectedEmpresaId("owner", [FREE, MOBI], [MOBI, FREE])).toBe(MOBI);
    expect(window.localStorage.getItem("eva:selected-empresa-source:owner")).toBeNull();
    expect(window.localStorage.getItem("eva:recent-empresas:owner")).toBeNull();
  });

  it("drops a stored company the user no longer has access to", () => {
    setSelectedEmpresaId("owner", "removed");
    expect(ensureSelectedEmpresaId("owner", [FREE, MOBI], [MOBI, FREE])).toBe(MOBI);
  });

  it("forgets the selection on sign-out", () => {
    setSelectedEmpresaId("owner", MOBI);
    clearSelectedEmpresaId("owner");
    expect(getSelectedEmpresaId("owner")).toBeNull();
  });
});
