import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/auth/central-auth", () => ({ requireAcademyUser: vi.fn() }));
vi.mock("@/features/mobimedical/gaming/access", () => ({ canAccessMobiMedicalGaming: vi.fn(() => true) }));
vi.mock("@/features/mobimedical/gaming/gaming-repository", () => ({ submitGamePracticeAnswer: vi.fn() }));
vi.mock("@/lib/security/request-guard", () => ({ validateRequestOrigin: vi.fn(() => null) }));
vi.mock("@/lib/security/rate-limit", () => ({
  checkRateLimit: vi.fn().mockResolvedValue({ allowed: true, resetAt: Date.now() + 60_000 }),
  getClientIp: vi.fn(() => "127.0.0.1"),
  rateLimitResponse: vi.fn(),
}));

import { POST } from "@/app/api/gaming/practice/route";
import { submitGamePracticeAnswer } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";

describe("POST /api/gaming/practice", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(requireAcademyUser).mockResolvedValue({
      user: { id: "seller", email: "seller@yatta.test", name: "Seller", role: "seller", status: "active" },
      access: { role: "seller", canManageUsers: false, canAccessAdmin: false, isRootAdmin: false, trainingTracks: [], leadAccessPolicy: "standard", grant: { id: "yatta_academy", name: "Academy" } },
      token: "token",
    });
  });

  it("rejeita payload que tenta enviar pontuação própria", async () => {
    const response = await POST(new Request("https://academy.test/api/gaming/practice", {
      method: "POST",
      body: JSON.stringify({ challengeId: "arena-nr1", choiceId: "safe", score: 1000 }),
    }));
    expect(response.status).toBe(400);
    expect(submitGamePracticeAnswer).not.toHaveBeenCalled();
  });

  it("delega apenas identificadores ao avaliador do servidor", async () => {
    vi.mocked(submitGamePracticeAnswer).mockResolvedValue({ challengeId: "arena-nr1", correct: true, score: 100, xpEarned: 20, feedback: "Boa", explanation: "Seguro", competency: "compliance" });
    const response = await POST(new Request("https://academy.test/api/gaming/practice", {
      method: "POST",
      body: JSON.stringify({ challengeId: "arena-nr1", choiceId: "safe" }),
    }));
    expect(response.status).toBe(200);
    expect(submitGamePracticeAnswer).toHaveBeenCalledWith(expect.objectContaining({ user: expect.objectContaining({ id: "seller" }) }), "arena-nr1", "safe");
  });
});
