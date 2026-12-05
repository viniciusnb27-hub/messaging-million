import { createHmac } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import vector from "./sso-test-vector.json";
import {
  RECHECK_INTERVAL_SECONDS,
  SsoError,
  academyRoleFromEva,
  createSessionToken,
  ensureSessionStillActive,
  markSessionChecked,
  resetSessionChecksForTests,
  resetUsedJtiForTests,
  verifyAssertion,
  verifySessionToken,
} from "./eva-sso";

// Vetor compartilhado com a Edge academy-sso-handoff (mesmo arquivo, conferido no teste Deno).
const now = vector.nowSeconds;

function forge(claims: Record<string, unknown>, secret = vector.secret, alg = "HS256") {
  const b = (o: unknown) => Buffer.from(JSON.stringify(o)).toString("base64url");
  const head = b({ alg, typ: "JWT" });
  const body = b(claims);
  return `${head}.${body}.${createHmac("sha256", secret).update(`${head}.${body}`).digest("base64url")}`;
}

describe("assertion SSO da EVA", () => {
  beforeEach(() => {
    process.env.EVA_SSO_SIGNING_SECRET = vector.secret;
    resetUsedJtiForTests();
  });
  afterEach(() => {
    delete process.env.EVA_SSO_SIGNING_SECRET;
  });

  it("aceita o assertion do vetor da Edge", () => {
    expect(verifyAssertion(vector.assertionParts.join("."), now + 5)).toEqual(vector.claims);
  });

  it("recusa reuso do mesmo jti", () => {
    verifyAssertion(vector.assertionParts.join("."), now);
    expect(() => verifyAssertion(vector.assertionParts.join("."), now + 1)).toThrow("ja utilizada");
  });

  it("recusa expirado e iat no futuro", () => {
    expect(() => verifyAssertion(vector.assertionParts.join("."), now + 60)).toThrow("expirada");
    expect(() => verifyAssertion(vector.assertionParts.join("."), now - 31)).toThrow("expirada");
  });

  it("recusa assinatura com outro segredo", () => {
    const bad = forge(vector.claims, "outro-segredo-com-mais-de-trinta-e-dois-bytes");
    expect(() => verifyAssertion(bad, now)).toThrow(SsoError);
  });

  it("recusa aud errada, alg errado e papel desconhecido", () => {
    expect(() => verifyAssertion(forge({ ...vector.claims, aud: "academy-session" }), now)).toThrow(SsoError);
    expect(() => verifyAssertion(forge(vector.claims, vector.secret, "none"), now)).toThrow(SsoError);
    expect(() => verifyAssertion(forge({ ...vector.claims, role: "root_admin" }), now)).toThrow(SsoError);
  });

  it("recusa assertion com validade acima do limite", () => {
    expect(() => verifyAssertion(forge({ ...vector.claims, exp: now + 3600 }), now)).toThrow(SsoError);
  });

  it("recusa segredo ausente ou curto", () => {
    process.env.EVA_SSO_SIGNING_SECRET = "curto";
    expect(() => verifyAssertion(vector.assertionParts.join("."), now)).toThrow("indisponivel");
  });

  it("sessao: cria, valida e expira em 12 h; assertion nao vale como sessao", () => {
    const claims = verifyAssertion(vector.assertionParts.join("."), now);
    const token = createSessionToken(claims, now);
    expect(token.startsWith("eva.")).toBe(true);
    expect(verifySessionToken(token, now + 10)?.sub).toBe(vector.claims.sub);
    expect(verifySessionToken(token, now + 12 * 60 * 60 + 1)).toBeNull();
    expect(verifySessionToken(`eva.${vector.assertionParts.join(".")}`, now)).toBeNull();
    expect(verifySessionToken(token.slice(0, -2), now)).toBeNull();
  });

  it("papel: supervisor+ gestor, c_level/admin admin", () => {
    expect(academyRoleFromEva("seller")).toBe("seller");
    expect(academyRoleFromEva("supervisor")).toBe("manager");
    expect(academyRoleFromEva("sales_manager")).toBe("manager");
    expect(academyRoleFromEva("franchise_manager")).toBe("manager");
    expect(academyRoleFromEva("c_level")).toBe("admin");
    expect(academyRoleFromEva("admin")).toBe("admin");
  });
});

describe("reconferencia do perfil ativo", () => {
  beforeEach(() => {
    process.env.EVA_SSO_SIGNING_SECRET = vector.secret;
    resetUsedJtiForTests();
    resetSessionChecksForTests();
  });

  it("confere a cada 15 min e derruba a sessao se recusar", async () => {
    const claims = verifyAssertion(vector.assertionParts.join("."), now);
    const session = verifySessionToken(createSessionToken(claims, now), now)!;
    markSessionChecked(session.jti, now);
    const check = vi.fn().mockResolvedValue(undefined);

    expect(await ensureSessionStillActive(session, check, now + 60)).toBe(true);
    expect(check).not.toHaveBeenCalled();

    expect(await ensureSessionStillActive(session, check, now + RECHECK_INTERVAL_SECONDS)).toBe(true);
    expect(check).toHaveBeenCalledTimes(1);

    check.mockRejectedValueOnce(new Error("inativo"));
    expect(await ensureSessionStillActive(session, check, now + 2 * RECHECK_INTERVAL_SECONDS)).toBe(false);
    // recusou: nao fica em cache, a proxima tentativa confere de novo
    expect(await ensureSessionStillActive(session, check, now + 2 * RECHECK_INTERVAL_SECONDS + 1)).toBe(true);
    expect(check).toHaveBeenCalledTimes(3);
  });
});
