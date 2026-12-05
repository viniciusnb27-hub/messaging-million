import { beforeEach, describe, expect, it, vi } from "vitest";
import vector from "@/lib/auth/sso-test-vector.json";

vi.mock("server-only", () => ({}));
vi.mock("next/headers", () => ({ cookies: vi.fn() }));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));

// Banco falso: eva_ensure_profile idempotente por user_id; qualquer INSERT em profiles por
// central_user_id (o sync antigo) conta como profile extra.
const db = vi.hoisted(() => ({
  profiles: new Map<string, { id: string; role: string }>(),
  sellers: new Map<string, string>(),
  roleInDb: "seller" as string,
  centralInserts: 0,
}));

vi.mock("@/lib/db/client", () => ({
  isAcademyDatabaseConfigured: () => true,
  transaction: vi.fn(async () => {
    db.centralInserts += 1;
    throw new Error("sync por central_user_id nao deve rodar");
  }),
  query: vi.fn(async (sql: string, values: unknown[] = []) => {
    if (sql.includes("eva_ensure_profile")) {
      const userId = String(values[0]);
      let profile = db.profiles.get(userId);
      if (!profile) {
        profile = { id: `profile-${db.profiles.size + 1}`, role: db.roleInDb };
        db.profiles.set(userId, profile);
      }
      profile.role = db.roleInDb;
      if (!db.sellers.has(profile.id)) db.sellers.set(profile.id, `seller-${db.sellers.size + 1}`);
      return {
        rows: [{ eva_ensure_profile: { profile_id: profile.id, seller_id: db.sellers.get(profile.id), role: db.roleInDb } }],
      };
    }
    if (sql.includes("p.user_id::text = $1")) {
      const profile = db.profiles.get(String(values[0]));
      if (!profile) return { rows: [] };
      return {
        rows: [{ id: db.sellers.get(profile.id), profile_id: profile.id, name: "Ana", email: "ana@yatta.test", role: profile.role }],
      };
    }
    return { rows: [] };
  }),
}));

import { loginWithEvaSso, sellerFromAcademySession, validateCentralToken } from "@/lib/auth/central-auth";
import { RECHECK_INTERVAL_SECONDS, resetSessionChecksForTests, resetUsedJtiForTests } from "@/lib/auth/eva-sso";

describe("sessao Academy pela EVA", () => {
  beforeEach(() => {
    process.env.EVA_SSO_SIGNING_SECRET = vector.secret;
    resetUsedJtiForTests();
    resetSessionChecksForTests();
    db.profiles.clear();
    db.sellers.clear();
    db.roleInDb = "seller";
    db.centralInserts = 0;
    vi.useFakeTimers();
    vi.setSystemTime(vector.nowSeconds * 1000 + 5000);
  });

  it("login seguido de navegacao deixa 1 profile e 1 seller por usuario", async () => {
    const { token, session } = await loginWithEvaSso(vector.assertionParts.join("."));
    for (let i = 0; i < 3; i += 1) {
      const current = await validateCentralToken(token);
      expect(current).not.toBeNull();
      const seller = await sellerFromAcademySession(current!);
      expect(seller.id).toBe("seller-1");
    }
    await sellerFromAcademySession(session);
    expect(db.profiles.size).toBe(1);
    expect(db.sellers.size).toBe(1);
    expect(db.centralInserts).toBe(0);
  });

  it("o papel vem do banco, nao do claim do cookie", async () => {
    // claim do vector pode ser qualquer um; o banco diz seller
    db.roleInDb = "seller";
    const { token, session } = await loginWithEvaSso(vector.assertionParts.join("."));
    expect(session.access.role).toBe("seller");
    expect(session.access.canAccessAdmin).toBe(false);
    expect((await validateCentralToken(token))!.access.role).toBe("seller");
  });

  it("rebaixado no banco perde o acesso de gestor na proxima reconferencia", async () => {
    db.roleInDb = "manager";
    const { token, session } = await loginWithEvaSso(vector.assertionParts.join("."));
    expect(session.access.canAccessAdmin).toBe(true);

    db.roleInDb = "seller";
    // dentro dos 15 min vale o papel conferido
    expect((await validateCentralToken(token))!.access.canAccessAdmin).toBe(true);

    vi.setSystemTime(vector.nowSeconds * 1000 + 5000 + (RECHECK_INTERVAL_SECONDS + 1) * 1000);
    const after = await validateCentralToken(token);
    expect(after!.access.role).toBe("seller");
    expect(after!.access.canAccessAdmin).toBe(false);
  });
});
