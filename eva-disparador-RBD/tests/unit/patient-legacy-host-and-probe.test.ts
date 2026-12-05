// Trem 47 (F3): parte do #712 que faltava depois da virada para app.mobimedical.com.br
// (host antigo redireciona, origem antiga aceita só na produção da marca) e a sonda do
// portal com cache curto e limite (E4).
import { afterEach, describe, expect, it, vi } from "vitest";
import server, {
  createPortalProbeResponse,
  PORTAL_PROBE_CACHE_MS,
  PORTAL_PROBE_FAILURE_CACHE_MS,
} from "@/server";
import {
  EVA_PATIENT_HOST,
  EVA_PATIENT_HOST_ENV,
  EVA_PATIENT_LEGACY_HOST,
  patientHostRedirect,
} from "@/lib/patient-host";
import {
  LEGACY_PATIENT_ORIGIN,
  patientBrowserOrigins,
} from "../../supabase/functions/_shared/patient-browser-origins";

const HOMOLOG_HOST = "paciente-homolog.yattatecnologia.com";

afterEach(() => {
  vi.unstubAllEnvs();
});

describe("host antigo do portal (PR #712)", () => {
  it("redireciona o host antigo para o da marca, com caminho e query", () => {
    expect(EVA_PATIENT_HOST).toBe("app.mobimedical.com.br");
    const search = "?challenge=abc%2Fdef";
    expect(patientHostRedirect(EVA_PATIENT_LEGACY_HOST, "GET", "/entrada-clinica", search)).toEqual(
      {
        location: `https://${EVA_PATIENT_HOST}/entrada-clinica${search}`,
        status: 301,
      },
    );
    expect(
      patientHostRedirect("PACIENTE.YattaTecnologia.com.", "POST", "/api/patient-auth/session", ""),
    ).toEqual({ location: `https://${EVA_PATIENT_HOST}/api/patient-auth/session`, status: 308 });
  });

  it("não faz nada para o host atual, o CRM, imitações ou a homologação", () => {
    for (const host of [
      EVA_PATIENT_HOST,
      "crm.yattatecnologia.com",
      "paciente.yattatecnologia.com.attacker.example",
      `${EVA_PATIENT_LEGACY_HOST}:8443`,
      null,
      "",
    ])
      expect(patientHostRedirect(host, "GET", "/login", ""), String(host)).toBeNull();
    expect(
      patientHostRedirect(EVA_PATIENT_LEGACY_HOST, "GET", "/login", "", HOMOLOG_HOST),
    ).toBeNull();
  });

  it("o servidor responde 301 ao host antigo antes de qualquer outra rota", async () => {
    const moved = await server.fetch(
      new Request("https://runtime.invalid/crm?x=1", {
        headers: { host: EVA_PATIENT_LEGACY_HOST },
      }),
      {},
      {},
    );
    expect(moved.status).toBe(301);
    expect(moved.headers.get("location")).toBe(`https://${EVA_PATIENT_HOST}/crm?x=1`);
    expect(moved.headers.get("x-frame-options")).toBe("DENY");
  });

  it("homologação nunca redireciona o host antigo", async () => {
    vi.stubEnv(EVA_PATIENT_HOST_ENV, HOMOLOG_HOST);
    expect(patientHostRedirect(EVA_PATIENT_LEGACY_HOST, "GET", "/login", "")).toBeNull();
  });

  it("Edge: origem antiga aceita só quando a produção é a origem da marca", () => {
    expect(patientBrowserOrigins(undefined)).toEqual([
      "https://app.mobimedical.com.br",
      LEGACY_PATIENT_ORIGIN,
    ]);
    expect(patientBrowserOrigins(`https://${HOMOLOG_HOST}`)).toEqual([`https://${HOMOLOG_HOST}`]);
  });
});

describe("sonda do portal com cache e limite (E4)", () => {
  const release = "b".repeat(40);
  const env = { EVA_PATIENT_HOST: HOMOLOG_HOST } as NodeJS.ProcessEnv;

  it("uma chamada ao portal por janela, mesmo com várias telas perguntando", async () => {
    let clock = 1_000;
    const fetcher = vi.fn(async () => Response.json({}, { headers: { "x-eva-release": release } }));
    const asFetch = fetcher as unknown as typeof fetch;
    const answers = await Promise.all(
      Array.from({ length: 5 }, () => createPortalProbeResponse(asFetch, env, 3_500, () => clock)),
    );
    expect(fetcher).toHaveBeenCalledTimes(1);
    for (const answer of answers) {
      expect(answer.status).toBe(200);
      expect(answer.headers.get("x-eva-release")).toBe(release);
    }
    clock += PORTAL_PROBE_CACHE_MS - 1;
    const cached = await createPortalProbeResponse(asFetch, env, 3_500, () => clock);
    expect(cached.headers.get("x-eva-probe-cache")).toBe("hit");
    expect(fetcher).toHaveBeenCalledTimes(1);
    clock += 2;
    await createPortalProbeResponse(asFetch, env, 3_500, () => clock);
    expect(fetcher).toHaveBeenCalledTimes(2);
  });

  it("falha fica em cache por menos tempo", async () => {
    let clock = 0;
    const fetcher = vi.fn(async () => {
      throw new Error("down");
    });
    const asFetch = fetcher as unknown as typeof fetch;
    expect((await createPortalProbeResponse(asFetch, env, 3_500, () => clock)).status).toBe(502);
    clock += PORTAL_PROBE_FAILURE_CACHE_MS - 1;
    expect((await createPortalProbeResponse(asFetch, env, 3_500, () => clock)).status).toBe(502);
    expect(fetcher).toHaveBeenCalledTimes(1);
    clock += 2;
    await createPortalProbeResponse(asFetch, env, 3_500, () => clock);
    expect(fetcher).toHaveBeenCalledTimes(2);
  });
});
