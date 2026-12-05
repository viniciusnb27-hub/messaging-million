import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  getMedicalConfig,
  listSpecialties,
  MobMedicalError,
} from "../../supabase/functions/_shared/mobmedical.ts";

const token = "unit-test-token";
const defaultOrigin = "https://portal.mobimedical.com.br";

describe("MobiMedical credential destination boundary", () => {
  const fetchMock = vi.fn();

  beforeEach(() => {
    fetchMock.mockClear();
    fetchMock.mockResolvedValue(new Response("[]", { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);
  });

  afterEach(() => vi.unstubAllGlobals());

  it("accepts the documented origin and API-clinic path, then rejects redirects", async () => {
    expect(getMedicalConfig(`${defaultOrigin}/api/clinic/`, token).base).toBe(defaultOrigin);

    await listSpecialties({ base: defaultOrigin, token });

    expect(fetchMock).toHaveBeenCalledWith(
      `${defaultOrigin}/api/clinic/scheduling/specialties/`,
      expect.objectContaining({ redirect: "error" }),
    );
  });

  it.each([
    "http://portal.mobimedical.com.br",
    "https://attacker.invalid",
    "https://portal.mobimedical.com.br@attacker.invalid",
    "https://portal.mobimedical.com.br%40attacker.invalid",
    "https://127.0.0.1",
    "https://[::1]",
    "https://localhost",
    "https://clinic",
    "https://portal.mobimedical.com.br/unexpected",
    "https://portal.mobimedical.com.br?redirect=https://attacker.invalid",
    "https://portal.mobimedical.com.br#fragment",
  ])("rejects untrusted configured destination %s before fetch", async (base) => {
    expect(() => getMedicalConfig(base, token)).toThrow(MobMedicalError);

    await expect(listSpecialties({ base, token })).rejects.toBeInstanceOf(MobMedicalError);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("accepts only explicit valid HTTPS environment origins", () => {
    vi.stubGlobal("Deno", {
      env: {
        get: (name: string) =>
          name === "EVA_MOBIMEDICAL_ALLOWED_ORIGINS" ? "https://clinic.example.com" : undefined,
      },
    });
    expect(getMedicalConfig("https://clinic.example.com/api/clinic", token).base).toBe(
      "https://clinic.example.com",
    );
  });

  it.each([
    "http://clinic.example.com",
    "https://localhost",
    "https://127.0.0.1",
    "https://clinic.example.com/api/clinic",
    "https://clinic.example.com?next=https://attacker.invalid",
    "https://user@clinic.example.com",
  ])("fails closed for invalid environment origin %s", (extraOrigin) => {
    vi.stubGlobal("Deno", {
      env: {
        get: (name: string) =>
          name === "EVA_MOBIMEDICAL_ALLOWED_ORIGINS" ? extraOrigin : undefined,
      },
    });

    expect(() => getMedicalConfig(defaultOrigin, token)).toThrow(MobMedicalError);
  });
});
