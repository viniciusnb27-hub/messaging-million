import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/auth/central-auth", () => ({ requireAcademyUser: vi.fn() }));
vi.mock("@/lib/security/request-guard", () => ({ validateRequestOrigin: vi.fn(() => null) }));
vi.mock("@/lib/security/rate-limit", () => ({
  checkRateLimit: vi.fn().mockResolvedValue({ allowed: true, resetAt: Date.now() + 60_000 }),
  getClientIp: vi.fn(() => "127.0.0.1"),
  rateLimitResponse: vi.fn(() => Response.json({ error: "rate limited" }, { status: 429 })),
}));
vi.mock("@/lib/repositories/academy-repository", () => ({
  createSimulationSession: vi.fn(),
  listSimulationSessionsForSession: vi.fn(),
}));

import { requireAcademyUser } from "@/lib/auth/central-auth";
import { createSimulationSession, listSimulationSessionsForSession } from "@/lib/repositories/academy-repository";
import { GET, POST } from "./route";
import type { AcademySession } from "@/lib/auth/central-types";

const session: AcademySession = {
  user: { id: "central-seller", email: "seller@yatta.test", name: "Seller", role: "seller", status: "active" },
  access: {
    role: "seller",
    canAccessAdmin: false,
    canManageUsers: false,
    isRootAdmin: false,
    trainingTracks: [],
    leadAccessPolicy: "score_based",
    grant: { id: "yatta_academy", name: "YATTA Academy", accessLevel: "read" },
  },
  token: "token",
};

describe("simulation session history API", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(requireAcademyUser).mockResolvedValue(session);
  });

  it("returns only the authenticated seller's sessions for the requested scenario", async () => {
    vi.mocked(listSimulationSessionsForSession).mockResolvedValue([]);

    const response = await GET(new Request("https://academy.test/api/simulations/sessions?simulationId=restaurante"));

    expect(response.status).toBe(200);
    expect(listSimulationSessionsForSession).toHaveBeenCalledWith(session, "restaurante");
  });

  it("creates a fresh persisted session without accepting extra client fields", async () => {
    vi.mocked(createSimulationSession).mockResolvedValue({
      id: "11111111-1111-4111-8111-111111111111",
      simulationId: "restaurante",
      simulationTitle: "Dono de restaurante",
      status: "in_progress",
      startedAt: "2026-07-10T12:00:00.000Z",
      messages: [],
    });

    const response = await POST(new Request("https://academy.test/api/simulations/sessions", {
      method: "POST",
      body: JSON.stringify({ simulationId: "restaurante" }),
    }));

    expect(response.status).toBe(201);
    expect(createSimulationSession).toHaveBeenCalledWith(session, "restaurante");
  });

  it("rejects untrusted payload fields", async () => {
    const response = await POST(new Request("https://academy.test/api/simulations/sessions", {
      method: "POST",
      body: JSON.stringify({ simulationId: "restaurante", sellerId: "other-seller" }),
    }));

    expect(response.status).toBe(400);
    expect(createSimulationSession).not.toHaveBeenCalled();
  });
});
