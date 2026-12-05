import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  buildConnectionProbe,
  runConnectionCheck,
  safeHttpsOrigin,
  type ConnectionCheckProvider,
} from "../../supabase/functions/_shared/integration-connection-check.ts";

const SECRET = "fixture-secret-value-never-returned";
const fullEnv: Record<string, string> = {
  UAZAPI_URL: "https://fixture.uazapi.com",
  UAZAPI_ADMIN_TOKEN: SECRET,
  SALVY_API_TOKEN: SECRET,
  MEDICAL_API_TOKEN: SECRET,
  RESEND_API_KEY: SECRET,
};
const clinicBaseUrl = "https://portal.mobimedical.com.br";

type Call = { url: string; init: RequestInit };
function fakeFetch(status: number, body = '{"secret":"provider-payload-fixture"}') {
  const calls: Call[] = [];
  return {
    calls,
    fetch: async (url: string, init: RequestInit) => {
      calls.push({ url, init });
      return new Response(body, { status });
    },
  };
}

async function check(
  provider: ConnectionCheckProvider,
  status: number,
  options: { env?: Record<string, string>; body?: string; base?: string | null } = {},
) {
  const fake = fakeFetch(status, options.body);
  const result = await runConnectionCheck(provider, {
    env: (name) => (options.env ?? fullEnv)[name],
    fetch: fake.fetch,
    clinicBaseUrl: options.base === undefined ? clinicBaseUrl : options.base,
    now: () => new Date("2026-10-18T12:00:00Z"),
  });
  return { result, calls: fake.calls };
}

const expected: Record<ConnectionCheckProvider, { url: string; header: string; value: string }> = {
  uazapi: { url: "https://fixture.uazapi.com/instance/all", header: "admintoken", value: SECRET },
  salvy: {
    url: "https://api.salvy.com.br/api/v2/virtual-phone-accounts",
    header: "Authorization",
    value: `Bearer ${SECRET}`,
  },
  lsx: {
    url: "https://portal.mobimedical.com.br/api/clinic/scheduling/specialties/",
    header: "Authorization",
    value: `Bearer ${SECRET}`,
  },
  resend: {
    url: "https://api.resend.com/domains",
    header: "Authorization",
    value: `Bearer ${SECRET}`,
  },
};

describe.each(Object.keys(expected) as ConnectionCheckProvider[])("verificador %s", (provider) => {
  it("faz um único GET só-leitura no endpoint de listagem, sem seguir redirect", async () => {
    const { result, calls } = await check(provider, 200);
    expect(calls).toHaveLength(1);
    expect(calls[0].url).toBe(expected[provider].url);
    expect(calls[0].init.method).toBe("GET");
    expect(calls[0].init.redirect).toBe("error");
    expect(calls[0].init.body).toBeUndefined();
    expect((calls[0].init.headers as Record<string, string>)[expected[provider].header]).toBe(
      expected[provider].value,
    );
    expect(result).toEqual({
      ok: true,
      provider,
      state: "verified",
      status: 200,
      reason: "authenticated",
      checkedAt: "2026-10-18T12:00:00.000Z",
      externalEffects: false,
    });
  });

  it("credencial recusada vira erro sem devolver o corpo do provedor nem o segredo", async () => {
    const { result } = await check(provider, 403);
    expect(result).toMatchObject({ ok: false, state: "error", status: 403 });
    expect(result.reason).toBe("credential_rejected");
    const text = JSON.stringify(result);
    expect(text).not.toContain(SECRET);
    expect(text).not.toContain("provider-payload-fixture");
  });

  it("sem credencial não chama o provedor", async () => {
    const { result, calls } = await check(provider, 200, { env: {} });
    expect(calls).toHaveLength(0);
    expect(result).toMatchObject({ ok: false, state: "not_configured", status: null });
  });

  it("falha de rede e 5xx viram erro com motivo fixo", async () => {
    const down = await runConnectionCheck(provider, {
      env: (name) => fullEnv[name],
      fetch: async () => {
        throw new Error("network fixture");
      },
      clinicBaseUrl,
    });
    expect(down).toMatchObject({ ok: false, state: "error", reason: "provider_unreachable" });
    const { result } = await check(provider, 503);
    expect(result.reason).toBe("provider_unavailable");
  });
});

describe("regras específicas", () => {
  it("Resend: chave só de envio (401 restricted_api_key) conta como válida", async () => {
    const { result } = await check("resend", 401, {
      body: '{"name":"restricted_api_key","message":"fixture"}',
    });
    expect(result).toMatchObject({ ok: true, reason: "authenticated_send_only_key" });
    const other = await check("resend", 401, { body: '{"name":"validation_error"}' });
    expect(other.result).toMatchObject({ ok: false, reason: "credential_rejected" });
  });

  it("LSX: só aceita a origem oficial configurada no banco", () => {
    const env = (name: string) => fullEnv[name];
    expect(buildConnectionProbe("lsx", { env, clinicBaseUrl: "https://evil.example.com" })).toEqual(
      { notConfigured: "lsx_not_configured" },
    );
    expect(buildConnectionProbe("lsx", { env, clinicBaseUrl: null })).toEqual({
      notConfigured: "lsx_not_configured",
    });
    expect(
      buildConnectionProbe("lsx", {
        env,
        clinicBaseUrl: "https://mobimedicaltelemedicina.lsxmedical.com/api/clinic/",
      }),
    ).toMatchObject({
      url: "https://mobimedicaltelemedicina.lsxmedical.com/api/clinic/scheduling/specialties/",
    });
  });

  it("UAZAPI: URL insegura não é usada", () => {
    for (const value of [
      "http://fixture.uazapi.com",
      "https://user:pass@fixture.uazapi.com",
      "https://10.0.0.1",
      "https://fixture.uazapi.com/path",
      "https://fixture.uazapi.com?x=1",
    ])
      expect(safeHttpsOrigin(value)).toBeNull();
  });
});

describe("função integration-connection-check", () => {
  const source = readFileSync(
    resolve(process.cwd(), "supabase/functions/integration-connection-check/index.ts"),
    "utf8",
  );
  const config = readFileSync(resolve(process.cwd(), "supabase/config.toml"), "utf8");

  it("exige login, C-Level/admin, integrations.read e a flag da central", () => {
    expect(config).toMatch(/\[functions\.integration-connection-check\]\s*\nverify_jwt = true/);
    expect(source).toContain("requireUser(request)");
    expect(source).toContain('"eva_my_runtime_context"');
    expect(source).toContain('roles.includes("c_level")');
    expect(source).toContain('"integrations.read"');
    expect(source).toContain('"eva.integrations_center"');
  });

  it("limita 6 verificações por provedor por hora e só devolve horários nos últimos eventos", () => {
    expect(source).toContain("p_limit: 6");
    expect(source).toContain("p_window_seconds: 3600");
    const selected = [...source.matchAll(/\.select\("([^"]*)"\)/g)].map((match) => match[1]);
    // instance_name: Phone Number ID do número oficial (Integrações → Anúncios); não volta na resposta.
    expect(new Set(selected)).toEqual(
      new Set(["received_at", "last_message_at", "base_url", "instance_name"]),
    );
  });
});
