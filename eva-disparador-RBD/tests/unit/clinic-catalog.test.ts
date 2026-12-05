import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  HttpError: class HttpError extends Error {
    constructor(
      public status: number,
      public code: string,
      message: string,
    ) {
      super(message);
    }
  },
}));

import { HttpError } from "../../supabase/functions/_shared/request-security.ts";
import {
  createBusinessDaysCache,
  readClinicCatalog,
} from "../../supabase/functions/_shared/clinic-catalog-handler.ts";
import {
  consultationPriceRule,
  isMentalHealthSpecialty,
  isPsychologySpecialty,
  sessionPackageSpecialtyName,
} from "../../supabase/functions/_shared/clinic-catalog.ts";

const ids = {
  empresa_id: "11111111-1111-4111-8111-111111111111",
  product_id: "22222222-2222-4222-8222-222222222222",
  beneficiary_client_id: "33333333-3333-4333-8333-333333333333",
};
const ready = () => ({
  snapshot: vi.fn(async () => ({
    empresaId: ids.empresa_id,
    productId: ids.product_id,
    beneficiaryClientId: ids.beneficiary_client_id,
  })),
  provider: vi.fn(async () => ({
    provider_key: "MOBIMEDICAL",
    enabled: true,
    default_agent_id: "agent",
    base_url: "https://portal.mobimedical.com.br",
  })),
  agentAllowed: vi.fn(async () => true),
  catalog: {
    listSpecialties: vi.fn(async () => [{ id: 1, name: "Clínica", secret: "no" }]),
    listBusinessDays: vi.fn(async () => ["2026-10-01"]),
    listAvailableTimes: vi.fn(async () => ["10:00"]),
    listDoctors: vi.fn(async () => [{ id: 7, name: "Dra.", is_real: true, cpf: "no" }]),
  },
});

beforeEach(() => {
  vi.stubGlobal("Deno", {
    env: { get: (name: string) => (name === "MEDICAL_API_TOKEN" ? "synthetic" : undefined) },
  });
});
afterEach(() => vi.unstubAllGlobals());

describe("clinic catalog handler", () => {
  it("returns a minimum operational specialty DTO with no effect", async () => {
    const dependencies = ready();
    await expect(
      readClinicCatalog({ ...ids, action: "specialties" }, dependencies),
    ).resolves.toEqual({
      action: "specialties",
      result: [
        {
          id: 1,
          name: "Clínica",
          priceRule: "ESPECIALISTA",
          nonSubscriberCents: 14990,
          subscriberCents: 9990,
        },
      ],
      externalEffects: false,
    });
  });
  it("uses canonical beneficiary scope without caller CPF", async () => {
    const dependencies = ready();
    await expect(
      readClinicCatalog(
        { ...ids, action: "doctors", specialty: "1", date: "2026-10-01", time: "10:00" },
        dependencies,
      ),
    ).resolves.toMatchObject({
      action: "doctors",
      result: [{ id: 7, name: "Dra.", is_real: true }],
    });
    expect(dependencies.catalog.listDoctors).toHaveBeenCalledWith(
      { specialty: "1", date: "2026-10-01", time: "10:00" },
      expect.anything(),
    );
  });
  it("denies a snapshot that does not prove the requested beneficiary", async () => {
    const dependencies = ready();
    dependencies.snapshot.mockResolvedValueOnce({
      empresaId: ids.empresa_id,
      productId: ids.product_id,
      beneficiaryClientId: "44444444-4444-4444-8444-444444444444",
    });
    await expect(
      readClinicCatalog({ ...ids, action: "specialties" }, dependencies),
    ).rejects.toMatchObject({
      status: 403,
      code: "clinic_catalog_forbidden",
    } satisfies Partial<HttpError>);
    expect(dependencies.provider).not.toHaveBeenCalled();
  });
  it("fails closed when the authorized provider is unavailable", async () => {
    const dependencies = ready();
    dependencies.provider.mockResolvedValueOnce(null);
    await expect(
      readClinicCatalog({ ...ids, action: "specialties" }, dependencies),
    ).rejects.toMatchObject({
      status: 409,
      code: "clinic_provider_not_ready",
    } satisfies Partial<HttpError>);
  });
  it("fails closed when the configured agent is outside the authorized company", async () => {
    const dependencies = ready();
    dependencies.agentAllowed.mockResolvedValueOnce(false);
    await expect(
      readClinicCatalog({ ...ids, action: "specialties" }, dependencies),
    ).rejects.toMatchObject({
      status: 409,
      code: "clinic_provider_not_ready",
    } satisfies Partial<HttpError>);
    expect(dependencies.catalog.listSpecialties).not.toHaveBeenCalled();
  });
  it("sanitizes an adapter failure", async () => {
    const dependencies = ready();
    dependencies.catalog.listSpecialties.mockRejectedValueOnce(new Error("token=secret"));
    await expect(
      readClinicCatalog({ ...ids, action: "specialties" }, dependencies),
    ).rejects.toMatchObject({
      status: 503,
      code: "clinic_catalog_unavailable",
    } satisfies Partial<HttpError>);
  });
  it("devolve a lista inteira da LSX, sem o antigo corte em 100", async () => {
    const dependencies = ready();
    dependencies.catalog.listSpecialties.mockResolvedValueOnce(
      Array.from({ length: 120 }, (_, index) => ({ id: index + 1, name: "Esp " + (index + 1) })),
    );
    const output = await readClinicCatalog({ ...ids, action: "specialties" }, dependencies);
    expect(output.result).toHaveLength(120);
  });
});

describe("área Saúde mental", () => {
  it.each(["Psicologia", "Psicologia Infantil", "PSICOLOGIA", "Psicoterapia"])(
    "treats %s as psychology",
    (name) => {
      expect(isPsychologySpecialty(name)).toBe(true);
      expect(isMentalHealthSpecialty(name)).toBe(true);
    },
  );

  it.each(["Psiquiatria", "Psiquiatria Infantil", "Saúde Mental"])(
    "keeps %s in the area without the psychology flow",
    (name) => {
      expect(isMentalHealthSpecialty(name)).toBe(true);
      expect(isPsychologySpecialty(name)).toBe(false);
    },
  );

  it.each([
    ["Psicopedagogia", "PSICOLOGIA_NUTRICAO"],
    ["Psicanálise", "ESPECIALISTA"],
  ] as const)("%s fica na área, sem o fluxo de Psicologia e sem mudar o preço", (name, rule) => {
    expect(isMentalHealthSpecialty(name)).toBe(true);
    expect(isPsychologySpecialty(name)).toBe(false);
    expect(consultationPriceRule(name)).toBe(rule);
  });

  it("todo preço de Psicologia que não é Nutrição fica em Saúde mental", () => {
    for (const name of ["Psicologia", "Psicoterapia", "Psicopedagogia", "Psicomotricidade"]) {
      expect(consultationPriceRule(name)).toBe("PSICOLOGIA_NUTRICAO");
      expect(isMentalHealthSpecialty(name)).toBe(true);
    }
  });

  it.each(["Cardiologia", "Nutrição", "Pediatria"])("leaves %s out", (name) => {
    expect(isMentalHealthSpecialty(name)).toBe(false);
  });

  it("does not change the price rule", () => {
    expect(consultationPriceRule("Psiquiatria Infantil")).toBe("ESPECIALISTA");
    expect(consultationPriceRule("Psicologia Infantil")).toBe("PSICOLOGIA_NUTRICAO");
  });
});

describe("carrinho de sessões: especialidade dos horários conferida na LSX", () => {
  const lsx = [
    { id: 8, name: "Psicologia" },
    { id: "9", name: "Psiquiatria" },
  ];
  it("devolve o nome da LSX quando o id dos horários é o da especialidade do pacote", () => {
    expect(
      sessionPackageSpecialtyName(lsx, [{ specialty: "8" }, { specialty: " 8 " }], "psicología"),
    ).toBe("Psicologia");
  });
  it("recusa horário de outra especialidade (Psiquiatria num pacote de Psicologia)", () => {
    expect(sessionPackageSpecialtyName(lsx, [{ specialty: "9" }], "Psicologia")).toBeNull();
  });
  it("recusa horários com ids misturados", () => {
    expect(
      sessionPackageSpecialtyName(lsx, [{ specialty: "8" }, { specialty: "9" }], "Psicologia"),
    ).toBeNull();
  });
  it("recusa id fora do catálogo, carrinho vazio e catálogo vazio", () => {
    expect(sessionPackageSpecialtyName(lsx, [{ specialty: "77" }], "Psicologia")).toBeNull();
    expect(sessionPackageSpecialtyName(lsx, [], "Psicologia")).toBeNull();
    expect(sessionPackageSpecialtyName([], [{ specialty: "8" }], "Psicologia")).toBeNull();
    expect(sessionPackageSpecialtyName(lsx, [{ specialty: "" }], "Psicologia")).toBeNull();
  });
});

describe("cache curto dos dias com agenda (Solicitar consulta)", () => {
  it("reaproveita por 60 s, junta pedidos paralelos e não guarda lista vazia", async () => {
    let clock = 0;
    const cache = createBusinessDaysCache(60_000, () => clock);
    const load = vi.fn(async () => ["2026-11-17", "2026-11-18"]);
    const [a, b] = await Promise.all([cache.get("lsx|nutri", load), cache.get("lsx|nutri", load)]);
    expect(a).toEqual(["2026-11-17", "2026-11-18"]);
    expect(b).toEqual(a);
    expect(load).toHaveBeenCalledTimes(1);
    clock = 59_000;
    await cache.get("lsx|nutri", load);
    expect(load).toHaveBeenCalledTimes(1);
    clock = 61_000;
    await cache.get("lsx|nutri", load);
    expect(load).toHaveBeenCalledTimes(2);
    const empty = vi.fn(async () => []);
    await cache.get("lsx|psico", empty);
    await cache.get("lsx|psico", empty);
    expect(empty).toHaveBeenCalledTimes(2);
  });
  it("erro da LSX não fica em cache", async () => {
    const cache = createBusinessDaysCache();
    const load = vi
      .fn<() => Promise<unknown>>()
      .mockRejectedValueOnce(new Error("lsx down"))
      .mockResolvedValueOnce(["2026-11-17"]);
    await expect(cache.get("k", load)).rejects.toThrow("lsx down");
    await expect(cache.get("k", load)).resolves.toEqual(["2026-11-17"]);
  });
});
