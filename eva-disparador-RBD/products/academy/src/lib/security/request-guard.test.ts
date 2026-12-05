import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import { validateRequestOrigin } from "@/lib/security/request-guard";

describe("request origin guard", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("allows mutating requests outside production", () => {
    vi.stubEnv("NODE_ENV", "test");
    const request = new Request("https://academy.yattatecnologia.com/api/quiz/attempts", { method: "POST" });
    expect(validateRequestOrigin(request)).toBeNull();
  });

  it("allows same-origin mutating requests in production", () => {
    vi.stubEnv("NODE_ENV", "production");
    const request = new Request("https://academy.yattatecnologia.com/api/quiz/attempts", {
      method: "POST",
      headers: { origin: "https://academy.yattatecnologia.com" },
    });
    expect(validateRequestOrigin(request)).toBeNull();
  });

  it("accepts the public origin forwarded by a trusted reverse proxy", () => {
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("ACADEMY_TRUST_PROXY", "true");
    const request = new Request("http://yatta-academy:3000/api/auth/login", {
      method: "POST",
      headers: {
        origin: "https://academy.yattatecnologia.com",
        "x-forwarded-host": "academy.yattatecnologia.com",
        "x-forwarded-proto": "https",
      },
    });

    expect(validateRequestOrigin(request)).toBeNull();
  });

  it("does not trust forwarded hosts unless the proxy is explicitly trusted", () => {
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("ACADEMY_TRUST_PROXY", "false");
    const request = new Request("http://yatta-academy:3000/api/auth/login", {
      method: "POST",
      headers: {
        origin: "https://spoofed.example",
        "x-forwarded-host": "spoofed.example",
        "x-forwarded-proto": "https",
      },
    });

    expect(validateRequestOrigin(request)?.status).toBe(403);
  });

  it("blocks mutating requests without origin in production", () => {
    vi.stubEnv("NODE_ENV", "production");
    const request = new Request("https://academy.yattatecnologia.com/api/quiz/attempts", { method: "POST" });
    const response = validateRequestOrigin(request);
    expect(response?.status).toBe(403);
  });

  it("blocks cross-origin mutating requests in production", () => {
    vi.stubEnv("NODE_ENV", "production");
    const request = new Request("https://academy.yattatecnologia.com/api/quiz/attempts", {
      method: "POST",
      headers: { origin: "https://evil.example" },
    });
    const response = validateRequestOrigin(request);
    expect(response?.status).toBe(403);
  });
});
