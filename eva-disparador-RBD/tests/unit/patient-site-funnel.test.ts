/**
 * Funil anônimo do site (20261101500000): o site manda uma etapa por chamada para
 * /site/funnel; o BFF repassa à EVA com a chave de serviço, sem cookie e sem dado pessoal.
 */
import fs from "node:fs";
import { describe, expect, it } from "vitest";
import { createPatientAuthResponse, PATIENT_SITE_SIGNUP_ORIGIN } from "@/lib/patient-auth-server";
import { EVA_PATIENT_HOST } from "@/lib/patient-host";

const env = (): NodeJS.ProcessEnv =>
  ({
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: Buffer.alloc(32, 17).toString("base64"),
    EVA_PATIENT_AUTH_PEPPER: Buffer.alloc(32, 29).toString("base64url"),
    SUPABASE_URL: "https://synthetic-project.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "synthetic-publishable-key",
    SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role-key",
  }) as NodeJS.ProcessEnv;

const EVENT = {
  visit: "0f8b6f1e-2a4c-4d3b-9e7f-1a2b3c4d5e6f",
  event: "form_step",
  path: "/pre-cadastro",
  step: "cpf",
  audience: "pessoa",
  device: "mobile",
  utmSource: "meta",
  utmCampaign: "mobimedical-350",
  fromAdClick: true,
};

function post(body: unknown, init: { origin?: string; site?: string; cookie?: string } = {}) {
  return new Request(`https://${EVA_PATIENT_HOST}/api/patient-auth/site/funnel`, {
    method: "POST",
    headers: {
      host: EVA_PATIENT_HOST,
      origin: init.origin ?? PATIENT_SITE_SIGNUP_ORIGIN,
      "sec-fetch-site": init.site ?? "same-site",
      "content-type": "application/json",
      ...(init.cookie ? { cookie: init.cookie } : {}),
    },
    body: JSON.stringify(body),
  });
}

function upstream(status = 200) {
  const calls: { url: string; init: RequestInit }[] = [];
  const fetchImpl = (async (url: RequestInfo | URL, init: RequestInit = {}) => {
    calls.push({ url: String(url), init });
    return new Response(JSON.stringify({ recorded: status === 200 }), { status });
  }) as typeof fetch;
  return { calls, fetchImpl };
}

describe("site funnel on the patient BFF", () => {
  it("forwards one site event to eva_site_funnel_record with the service key, with CORS", async () => {
    const { calls, fetchImpl } = upstream();
    const response = await createPatientAuthResponse(post(EVENT), { env: env(), fetchImpl });
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true });
    expect(response.headers.get("access-control-allow-origin")).toBe(PATIENT_SITE_SIGNUP_ORIGIN);
    expect(response.headers.get("set-cookie")).toBeNull();
    expect(calls).toHaveLength(1);
    expect(calls[0]!.url).toBe(
      "https://synthetic-project.supabase.co/rest/v1/rpc/eva_site_funnel_record",
    );
    expect((calls[0]!.init.headers as Record<string, string>).apikey).toBe(
      "synthetic-service-role-key",
    );
    expect(JSON.parse(String(calls[0]!.init.body))).toEqual({ p_event: EVENT });
  });

  it("answers the site's preflight", async () => {
    const response = await createPatientAuthResponse(
      new Request(`https://${EVA_PATIENT_HOST}/api/patient-auth/site/funnel`, {
        method: "OPTIONS",
        headers: {
          host: EVA_PATIENT_HOST,
          origin: PATIENT_SITE_SIGNUP_ORIGIN,
          "sec-fetch-site": "same-site",
          "access-control-request-method": "POST",
        },
      }),
      { env: env() },
    );
    expect(response.status).toBe(204);
  });

  it("refuses unknown keys (no room for name, CPF, phone or e-mail) before calling the EVA", async () => {
    for (const extra of [{ name: "Fulano" }, { cpf: "52998224725" }, { phone: "41999998888" }]) {
      const { calls, fetchImpl } = upstream();
      const response = await createPatientAuthResponse(post({ ...EVENT, ...extra }), {
        env: env(),
        fetchImpl,
      });
      expect(response.status).toBe(400);
      expect(calls).toHaveLength(0);
    }
  });

  it("stays closed to the portal origin, other sites and cross-site requests", async () => {
    for (const init of [
      { origin: `https://${EVA_PATIENT_HOST}`, site: "same-origin" },
      { origin: "https://www.mobimedical.com.br.evil.example" },
      { site: "cross-site" },
    ]) {
      const { calls, fetchImpl } = upstream();
      const response = await createPatientAuthResponse(post(EVENT, init), {
        env: env(),
        fetchImpl,
      });
      expect(response.status, JSON.stringify(init)).not.toBe(200);
      expect(calls).toHaveLength(0);
    }
  });

  it("maps an EVA refusal to 400 and an outage to 503", async () => {
    const refused = upstream(400);
    expect(
      (await createPatientAuthResponse(post(EVENT), { env: env(), fetchImpl: refused.fetchImpl }))
        .status,
    ).toBe(400);
    const down = upstream(500);
    expect(
      (await createPatientAuthResponse(post(EVENT), { env: env(), fetchImpl: down.fetchImpl }))
        .status,
    ).toBe(503);
  });
});

describe("site funnel migration", () => {
  const sql = fs.readFileSync(
    "supabase/migrations/20261101500000_eva_site_funnel_events.sql",
    "utf8",
  );

  it("keeps the table private and the RPC service_role only", () => {
    expect(sql).toContain("create table private.eva_site_funnel_events");
    expect(sql).toContain(
      "revoke all on private.eva_site_funnel_events from public, anon, authenticated, service_role;",
    );
    expect(sql).toContain(
      "revoke all on function public.eva_site_funnel_record(jsonb) from public, anon, authenticated;",
    );
    expect(sql).toContain(
      "grant execute on function public.eva_site_funnel_record(jsonb) to service_role;",
    );
    expect(sql).toMatch(/auth\.jwt\(\)->>'role', ''\) is distinct from 'service_role'/);
  });

  it("stores no personal data column and caps the volume", () => {
    const table = sql.slice(
      sql.indexOf("create table private.eva_site_funnel_events"),
      sql.indexOf("create index"),
    );
    for (const column of ["name", "cpf", "phone", "email", "ip", "user_agent", "fbclid", "fbp"])
      expect(table).not.toMatch(new RegExp(`^\\s+${column}\\s`, "m"));
    expect(sql).toContain(">= 300");
    expect(sql).toContain(">= 100000");
    expect(sql).toContain("interval '180 days'");
  });
});
