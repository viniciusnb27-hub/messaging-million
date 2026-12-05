import { beforeEach, describe, expect, it, vi } from "vitest";
import vector from "@/lib/auth/sso-test-vector.json";

vi.mock("server-only", () => ({}));
const { ensureEvaProfile } = vi.hoisted(() => ({ ensureEvaProfile: vi.fn() }));
vi.mock("@/lib/auth/eva-profile", () => ({ ensureEvaProfile }));
vi.mock("@/lib/repositories/academy-repository", () => ({
  getSellerForSession: vi.fn(),
  sellerFromSessionOnly: vi.fn(),
}));
vi.mock("next/headers", () => ({ cookies: vi.fn() }));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));

import { resetUsedJtiForTests } from "@/lib/auth/eva-sso";
import { GET, POST } from "./route";

function post(assertion?: string, origin?: string) {
  const form = new FormData();
  if (assertion !== undefined) form.set("assertion", assertion);
  return new Request("http://0.0.0.0:3000/auth/sso", {
    method: "POST",
    body: form,
    headers: origin ? { origin } : undefined,
  });
}

describe("POST /auth/sso", () => {
  beforeEach(() => {
    process.env.EVA_SSO_SIGNING_SECRET = vector.secret;
    process.env.ACADEMY_PUBLIC_URL = "https://academy.yattatecnologia.com";
    resetUsedJtiForTests();
    delete process.env.EVA_APP_ORIGIN;
    ensureEvaProfile.mockReset();
    ensureEvaProfile.mockResolvedValue({ profileId: "p1", sellerId: "s1", role: "seller" });
    vi.useFakeTimers();
    vi.setSystemTime(vector.nowSeconds * 1000 + 5000);
  });

  it("troca o assertion por cookie de sessao e redireciona pela URL publica", async () => {
    const response = await POST(post(vector.assertionParts.join(".")));
    expect(response.status).toBe(303);
    expect(response.headers.get("location")).toBe("https://academy.yattatecnologia.com/app");
    const cookie = response.headers.get("set-cookie") ?? "";
    expect(cookie).toContain("yatta_academy_session=eva.");
    expect(cookie.toLowerCase()).toContain("httponly");
    expect(cookie.toLowerCase()).toContain("samesite=lax");
    expect(ensureEvaProfile).toHaveBeenCalledWith({
      id: vector.claims.sub,
      email: vector.claims.email,
      name: vector.claims.name,
      role: vector.claims.role,
    });
  });

  it("segunda tentativa com o mesmo assertion e recusada", async () => {
    await POST(post(vector.assertionParts.join(".")));
    const second = await POST(post(vector.assertionParts.join(".")));
    expect(second.status).toBe(401);
    expect(second.headers.get("set-cookie")).toBeNull();
  });

  it("sem assertion: 400; assertion invalido: 401 sem cookie", async () => {
    expect((await POST(post())).status).toBe(400);
    const bad = await POST(post("a.b.c"));
    expect(bad.status).toBe(401);
    expect(bad.headers.get("set-cookie")).toBeNull();
  });

  it("falha do perfil nao cria sessao", async () => {
    ensureEvaProfile.mockRejectedValueOnce(new Error("sem vinculo"));
    const response = await POST(post(vector.assertionParts.join(".")));
    expect(response.status).toBe(503);
    expect(response.headers.get("set-cookie")).toBeNull();
  });

  it("42501 de eva_ensure_profile vira 403 com mensagem clara", async () => {
    ensureEvaProfile.mockRejectedValueOnce(Object.assign(new Error("Operacao nao autorizada"), { code: "42501" }));
    const response = await POST(post(vector.assertionParts.join(".")));
    expect(response.status).toBe(403);
    expect((await response.json()).error).toContain("nao tem acesso ao Academy");
    expect(response.headers.get("set-cookie")).toBeNull();
  });

  it("CSRF: Origin diferente de EVA_APP_ORIGIN e 403; igual ou ausente passa", async () => {
    const evil = await POST(post(vector.assertionParts.join("."), "https://evil.example"));
    expect(evil.status).toBe(403);
    expect(evil.headers.get("set-cookie")).toBeNull();
    expect(ensureEvaProfile).not.toHaveBeenCalled();

    expect((await POST(post(vector.assertionParts.join("."), "https://crm.yattatecnologia.com"))).status).toBe(303);

    process.env.EVA_APP_ORIGIN = "https://eva.staging.test";
    resetUsedJtiForTests();
    expect((await POST(post(vector.assertionParts.join("."), "https://crm.yattatecnologia.com"))).status).toBe(403);
    expect((await POST(post(vector.assertionParts.join("."), "https://eva.staging.test"))).status).toBe(303);
  });

  it("GET e recusado e volta para /login pela URL publica", async () => {
    const response = await GET();
    expect(response.headers.get("location")).toBe("https://academy.yattatecnologia.com/login?sso=legacy_get_disabled");
  });
});
