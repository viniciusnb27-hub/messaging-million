import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/auth/central-auth", () => ({ getAcademySession: vi.fn() }));
vi.mock("@/lib/db/client", () => ({ query: vi.fn() }));
vi.mock("@/lib/repositories/academy-repository", () => ({ getSellerById: vi.fn() }));

import { getAcademySession } from "@/lib/auth/central-auth";
import { query } from "@/lib/db/client";
import { getSellerById } from "@/lib/repositories/academy-repository";
import { POST } from "./route";
import type { Seller } from "@/lib/types";
import type { AcademySession } from "@/lib/auth/central-types";

const mockedGetSession = vi.mocked(getAcademySession);
const mockedQuery = vi.mocked(query);
const mockedGetSellerById = vi.mocked(getSellerById);

const seller: Seller = {
  id: "11111111-1111-4111-8111-111111111111",
  name: "Seller",
  email: "seller@yatta.test",
  role: "seller",
  scoreTotal: 87,
  currentLevel: 3,
  complianceStatus: "safe",
  dailyLeadLimit: 10,
  leadsAssignedToday: 0,
  responseRate: 90,
  conversionRate: 20,
  simulationsPassed: 3,
  spinSimulationPassed: true,
  objectionSimulationPassed: true,
  crmCompletionRate: 100,
  complianceViolations: 0,
  recurringErrors: [],
};

function sessionWithRootAccess(isRootAdmin: boolean): AcademySession {
  const role = isRootAdmin ? "root_admin" : "admin";
  return {
    user: { id: `central-${role}`, email: `${role}@yatta.test`, name: role, role, status: "active" },
    access: {
      role,
      canAccessAdmin: true,
      canManageUsers: isRootAdmin,
      isRootAdmin,
      trainingTracks: [],
      leadAccessPolicy: "score_based",
      grant: { id: "yatta_academy", name: "YATTA Academy", accessLevel: isRootAdmin ? "root" : "admin" },
    },
    token: "token",
  };
}

describe("POST /api/seller/recalculate-score", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("rejects non-root users before reading score payloads", async () => {
    mockedGetSession.mockResolvedValue(sessionWithRootAccess(false));

    const response = await POST(new Request("https://academy.test/api/seller/recalculate-score", {
      method: "POST",
      body: JSON.stringify({ scoreTotal: 100, complianceFailed: false }),
    }));

    expect(response.status).toBe(403);
    expect(mockedQuery).not.toHaveBeenCalled();
  });

  it("does not accept client-provided score fields", async () => {
    mockedGetSession.mockResolvedValue(sessionWithRootAccess(true));

    const response = await POST(new Request("https://academy.test/api/seller/recalculate-score", {
      method: "POST",
      body: JSON.stringify({ scoreTotal: 100, complianceFailed: false }),
    }));

    expect(response.status).toBe(400);
    expect(mockedQuery).not.toHaveBeenCalled();
  });

  it("recalculates access from the persisted seller only", async () => {
    mockedGetSession.mockResolvedValue(sessionWithRootAccess(true));
    mockedGetSellerById.mockResolvedValue(seller);
    mockedQuery.mockResolvedValue({ rows: [], rowCount: 1, command: "UPDATE", oid: 0, fields: [] });

    const response = await POST(new Request("https://academy.test/api/seller/recalculate-score", {
      method: "POST",
      body: JSON.stringify({ sellerId: seller.id }),
    }));

    expect(response.status).toBe(200);
    expect(String(mockedQuery.mock.calls[0]?.[0])).not.toContain("score_total");
  });
});
