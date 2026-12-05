import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));
vi.mock("@/lib/auth/central-auth", () => ({ requireAcademyRootAdmin: vi.fn() }));
vi.mock("@/lib/repositories/academy-repository", () => ({ runRootStudentAction: vi.fn() }));
vi.mock("@/lib/security/rate-limit", () => ({
  checkRateLimit: vi.fn(),
  getClientIp: vi.fn(() => "127.0.0.1"),
  rateLimitResponse: vi.fn(() => Response.json({ error: "rate_limited" }, { status: 429 })),
}));
vi.mock("@/lib/security/request-guard", () => ({ validateRequestOrigin: vi.fn(() => null) }));

import { requireAcademyRootAdmin } from "@/lib/auth/central-auth";
import { runRootStudentAction } from "@/lib/repositories/academy-repository";
import { checkRateLimit } from "@/lib/security/rate-limit";
import { POST } from "./route";

const session = {
  user: { id: "central-root", name: "Root", email: "root@yatta.test", role: "admin", status: "active" },
  access: {
    role: "root_admin" as const,
    canAccessAdmin: true,
    canManageUsers: true,
    isRootAdmin: true,
    trainingTracks: [],
    leadAccessPolicy: "score_based",
    grant: { id: "yatta_academy", name: "YATTA Academy", accessLevel: "root" },
  },
  token: "root-token",
};

const context = {
  params: Promise.resolve({
    sellerId: "11111111-1111-4111-8111-111111111111",
    action: "reset-score",
  }),
};

describe("root admin score reset", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(requireAcademyRootAdmin).mockResolvedValue(session);
    vi.mocked(checkRateLimit).mockResolvedValue({ allowed: true, remaining: 10, resetAt: Date.now() + 60_000, degraded: false });
  });

  it("requires an audit reason before resetting a seller score", async () => {
    const response = await POST(new Request("https://academy.test/api/admin/root/students/111/reset-score", {
      method: "POST",
      body: JSON.stringify({ reason: "short" }),
    }), context);

    expect(response.status).toBe(400);
    expect(runRootStudentAction).not.toHaveBeenCalled();
  });

  it("delegates a justified reset to the audited root action", async () => {
    const response = await POST(new Request("https://academy.test/api/admin/root/students/111/reset-score", {
      method: "POST",
      body: JSON.stringify({ reason: "Reinicio solicitado após revisão de desempenho." }),
    }), context);

    expect(response.status).toBe(200);
    expect(runRootStudentAction).toHaveBeenCalledWith(
      "central-root",
      "11111111-1111-4111-8111-111111111111",
      "reset-score",
      expect.objectContaining({ reason: "Reinicio solicitado após revisão de desempenho." })
    );
  });
});
