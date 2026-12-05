import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";
import type { AcademySession } from "@/lib/auth/central-types";

function session(userId: string, isRootAdmin = false): AcademySession {
  return {
    user: { id: userId, email: `${userId}@yatta.test`, name: userId, role: "seller", status: "active" },
    access: { role: isRootAdmin ? "root_admin" : "seller", canManageUsers: isRootAdmin, canAccessAdmin: isRootAdmin, isRootAdmin, trainingTracks: [], leadAccessPolicy: "standard", grant: { id: "yatta_academy", name: "Academy" } },
    token: "token",
  };
}

afterEach(() => vi.unstubAllEnvs());

describe("MobiMedical Gaming access", () => {
  it("permite desenvolvimento", () => {
    vi.stubEnv("NODE_ENV", "development");
    expect(canAccessMobiMedicalGaming(session("seller"))).toBe(true);
  });

  it("mantém produção fechada sem flag ou piloto", () => {
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("MOBIMEDICAL_GAMING_ENABLED", "false");
    vi.stubEnv("MOBIMEDICAL_GAMING_PILOT_USER_IDS", "");
    expect(canAccessMobiMedicalGaming(session("seller"))).toBe(false);
  });

  it("permite root admin e usuários piloto em produção", () => {
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("MOBIMEDICAL_GAMING_ENABLED", "false");
    vi.stubEnv("MOBIMEDICAL_GAMING_PILOT_USER_IDS", "pilot-1,pilot-2");
    expect(canAccessMobiMedicalGaming(session("root", true))).toBe(true);
    expect(canAccessMobiMedicalGaming(session("pilot-2"))).toBe(true);
  });
});
