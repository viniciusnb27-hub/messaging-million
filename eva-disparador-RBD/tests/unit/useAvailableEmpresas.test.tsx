import { describe, expect, it } from "vitest";
import { nextEmpresaAccessState } from "@/hooks/useAvailableEmpresas";

describe("useAvailableEmpresas", () => {
  it("stays loading when auth changes before memberships resolve", () => {
    expect(
      nextEmpresaAccessState(
        {
          userId: null,
          empresas: [],
          loading: false,
        },
        "user-1",
      ),
    ).toEqual({ userId: "user-1", empresas: [], loading: true });
  });

  it("clears stale memberships when the authenticated user changes", () => {
    expect(
      nextEmpresaAccessState(
        {
          userId: "user-1",
          empresas: [{ id: "empresa-1", name: "MobiMedical", slug: "mobimedical", role: "admin" }],
          loading: false,
        },
        "user-2",
      ),
    ).toEqual({ userId: "user-2", empresas: [], loading: true });
  });
});
