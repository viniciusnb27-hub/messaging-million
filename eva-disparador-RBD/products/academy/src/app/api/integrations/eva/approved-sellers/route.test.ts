import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/security/rate-limit", () => ({
  checkRateLimit: vi.fn().mockResolvedValue({ allowed: true, resetAt: new Date() }),
  getClientIp: vi.fn(() => "203.0.113.10"),
  rateLimitResponse: vi.fn(() => Response.json({ error: "rate limited" }, { status: 429 })),
}));

vi.mock("@/lib/repositories/academy-repository", () => ({
  listApprovedActiveSellersForEva: vi.fn(),
}));

import { listApprovedActiveSellersForEva } from "@/lib/repositories/academy-repository";
import { GET } from "./route";

const mockedListSellers = vi.mocked(listApprovedActiveSellersForEva);

function request(token?: string, ip = "203.0.113.10") {
  const headers = new Headers();
  if (token) headers.set("x-eva-api-key", token);
  headers.set("x-real-ip", ip);
  return new Request("https://academy.test/api/integrations/eva/approved-sellers", { headers });
}

describe("GET /api/integrations/eva/approved-sellers", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.stubEnv("EVA_API_TOKEN", "eva-secret");
    vi.stubEnv("EVA_ALLOWED_IPS", "");
    mockedListSellers.mockResolvedValue([]);
  });

  it("rejects requests without token", async () => {
    const response = await GET(request());

    expect(response.status).toBe(401);
    expect(mockedListSellers).not.toHaveBeenCalled();
  });

  it("rejects requests with invalid token", async () => {
    const response = await GET(request("wrong"));

    expect(response.status).toBe(401);
    expect(mockedListSellers).not.toHaveBeenCalled();
  });

  it("rejects requests outside the IP allowlist when configured", async () => {
    vi.stubEnv("EVA_ALLOWED_IPS", "198.51.100.10");

    const response = await GET(request("eva-secret", "203.0.113.10"));

    expect(response.status).toBe(403);
    expect(mockedListSellers).not.toHaveBeenCalled();
  });

  it("returns only the repository-approved active sellers for a valid token", async () => {
    mockedListSellers.mockResolvedValue([
      {
        id: "seller-1",
        name: "Vendedora",
        email: "seller@yatta.test",
        scoreTotal: 91,
        currentLevel: 4,
        dailyLeadLimit: 15,
        approvedAt: "2026-07-07T10:00:00.000Z",
      },
    ]);

    const response = await GET(request("eva-secret"));
    const payload = await response.json();

    expect(response.status).toBe(200);
    expect(payload.sellers).toEqual([
      {
        id: "seller-1",
        name: "Vendedora",
        email: "seller@yatta.test",
        scoreTotal: 91,
        currentLevel: 4,
        dailyLeadLimit: 15,
        approvedAt: "2026-07-07T10:00:00.000Z",
      },
    ]);
  });
});
