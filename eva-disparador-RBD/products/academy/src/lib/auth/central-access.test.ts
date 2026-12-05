import { describe, expect, it } from "vitest";
import { getAcademyAccess, getAcademyGrant, mapGrantToAcademyAccess } from "@/lib/auth/central-access";
import type { CentralSession } from "@/lib/auth/central-types";

const session = {
  user: {
    id: "central-1",
    email: "lucas@yatta.academy",
    name: "Lucas Ferreira",
    role: "operator",
    status: "active",
  },
  products: [
    {
      id: "yatta_academy",
      name: "YATTA Academy",
      accessLevel: "write",
      modules: {
        academyRole: "manager",
        canManageUsers: false,
        canAccessAdmin: true,
        trainingTracks: ["mobimedical"],
      },
      constraints: {
        leadAccessPolicy: "score_based",
      },
    },
  ],
} satisfies CentralSession;

describe("central academy access", () => {
  it("finds the academy grant in the central session", () => {
    expect(getAcademyGrant(session)?.id).toBe("yatta_academy");
  });

  it("maps modules.academyRole before accessLevel fallback", () => {
    const access = getAcademyAccess(session);
    expect(access?.role).toBe("manager");
    expect(access?.canAccessAdmin).toBe(true);
    expect(access?.canManageUsers).toBe(false);
  });

  it("returns null when the user has no academy grant", () => {
    expect(getAcademyAccess({ ...session, products: [] })).toBeNull();
  });

  it("falls back from central access level to academy role", () => {
    expect(mapGrantToAcademyAccess({ id: "yatta_academy", name: "Academy", accessLevel: "admin" }).role).toBe("admin");
    expect(mapGrantToAcademyAccess({ id: "yatta_academy", name: "Academy", accessLevel: "read" }).role).toBe("seller");
  });
});

