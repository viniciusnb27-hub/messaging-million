import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  cadastroFromLsxRow,
  type CadastroRecord,
  type LsxCadastroApi,
  pullOne,
  runClinicLsxCadastroPullTick,
} from "../../supabase/functions/_shared/clinic-lsx-cadastro-pull";
import { parseLsxConfirmedPhone, formatLsxPhone } from "../../src/lib/eva/clinic-lsx-cadastro";

const read = (path: string) => readFileSync(path, "utf8");
const CLIENT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const JOB = "33333333-3333-4333-8333-333333333333";
const LEASE = "44444444-4444-4444-8444-444444444444";
const CPF = "11144477735";

const record = (overrides: Partial<CadastroRecord> = {}): CadastroRecord => ({
  jobId: JOB,
  leaseId: LEASE,
  clientId: CLIENT,
  cpf: CPF,
  ...overrides,
});

class FakeHttpError extends Error {
  constructor(public status: number) {
    super(`failed (${status})`);
  }
}

/** LSX mock: only GET filter-patients by CPF exists; any other call fails the test. */
function fakeLsx(rows: Array<Record<string, unknown>>, failWith?: Error) {
  const calls: string[] = [];
  const lsx: LsxCadastroApi & Record<string, unknown> = {
    async filterByCpf(cpf: string) {
      calls.push(cpf);
      if (failWith) throw failWith;
      const results = rows.filter((row) => String(row.cpf).replace(/\D/g, "") === cpf);
      return { count: results.length, next: null, previous: null, results };
    },
  };
  return { lsx, calls };
}

const lsxRow = (overrides: Record<string, unknown> = {}) => ({
  id: 101,
  cpf: "111.444.777-35",
  name: "Paciente  Confirmada da Silva",
  email: "Paciente@Exemplo.com.br",
  phone: "(41) 98888-7777",
  birth_date: "1990-05-17",
  gender: "F",
  address: {
    street: "Rua das Flores",
    number: "10",
    city: "Curitiba",
    state: "PR",
    zip_code: "80000-000",
  },
  medical_record: "nunca sai da LSX",
  notes: "anotação clínica",
  plan_id: 203,
  extra_fields: {},
  ...overrides,
});

describe("LSX -> EVA: cadastro depois da consulta de degustação", () => {
  it("takes only name, phone, e-mail, birth date and address, normalized by the import", () => {
    const data = cadastroFromLsxRow(lsxRow());
    expect(data).toEqual({
      name: "Paciente Confirmada da Silva",
      phone: "41988887777",
      email: "paciente@exemplo.com.br",
      birthDate: "1990-05-17",
      address: {
        street: "Rua das Flores",
        number: "10",
        city: "Curitiba",
        state: "PR",
        zipCode: "80000000",
      },
    });
    // LGPD: nothing clinical, no plan, no gender.
    expect(JSON.stringify(data)).not.toMatch(/medical|clínica|203|gender/);
  });

  it("reads the single LSX patient with the CPF and never writes to LSX", async () => {
    const { lsx, calls } = fakeLsx([lsxRow()]);
    const result = await pullOne(lsx, record());
    expect(result.outcome).toBe("SUCCEEDED");
    expect(result.providerPatientId).toBe("101");
    expect(result.data?.email).toBe("paciente@exemplo.com.br");
    expect(calls).toEqual([CPF]);
    expect(Object.keys(lsx)).toEqual(["filterByCpf"]);
  });

  it("skips a missing, ambiguous, drifted, other-client or other-binding patient", async () => {
    expect((await pullOne(fakeLsx([]).lsx, record())).code).toBe("lsx_patient_not_found");
    expect((await pullOne(fakeLsx([lsxRow(), lsxRow({ id: 102 })]).lsx, record())).code).toBe(
      "lsx_patient_ambiguous",
    );
    const drift: LsxCadastroApi = {
      async filterByCpf() {
        return { count: 1, next: null, results: [lsxRow({ cpf: "52998224725" })] };
      },
    };
    expect((await pullOne(drift, record())).code).toBe("lsx_patient_identity_drift");
    expect(
      (await pullOne(fakeLsx([lsxRow({ extra_fields: { eva_client_id: OTHER } })]).lsx, record()))
        .code,
    ).toBe("lsx_patient_marked_other_client");
    expect(
      (await pullOne(fakeLsx([lsxRow()]).lsx, record({ providerPatientId: "999" }))).code,
    ).toBe("lsx_patient_binding_mismatch");
  });

  it("classifies LSX failures: auth fails, outage retries", async () => {
    expect(await pullOne(fakeLsx([], new FakeHttpError(401)).lsx, record())).toEqual({
      outcome: "FAILED",
      code: "lsx_unauthorized",
    });
    expect(await pullOne(fakeLsx([], new FakeHttpError(503)).lsx, record())).toEqual({
      outcome: "RETRY",
      code: "lsx_unavailable",
    });
  });

  it("runs a tick: claim, read, finish with data; the report carries no personal data", async () => {
    const calls: Array<{ name: string; args?: Record<string, unknown> }> = [];
    const service = {
      async rpc(name: string, args?: Record<string, unknown>) {
        calls.push({ name, args });
        if (name === "eva_clinic_lsx_cadastro_claim")
          return {
            data: {
              enabled: true,
              providerBaseUrl: "https://portal.mobimedical.com.br",
              records: [{ jobId: JOB, leaseId: LEASE, clientId: CLIENT, cpf: CPF }],
              skipped: 0,
            },
            error: null,
          };
        return {
          data: { status: "SUCCEEDED", code: "applied", fields: ["email", "birth_date"] },
          error: null,
        };
      },
    };
    const { lsx } = fakeLsx([lsxRow()]);
    const report = await runClinicLsxCadastroPullTick({ service, lsxFor: () => lsx });
    expect(report).toMatchObject({
      enabled: true,
      claimed: 1,
      outcomes: { SUCCEEDED: 1 },
      codes: { applied: 1 },
      fields: { email: 1, birth_date: 1 },
    });
    const finish = calls.find((call) => call.name === "eva_clinic_lsx_cadastro_finish");
    expect(finish?.args).toMatchObject({ p_outcome: "SUCCEEDED", p_provider_patient_id: "101" });
    expect(Object.keys(finish?.args?.p_data as object).sort()).toEqual(
      ["address", "birthDate", "email", "name", "phone"].sort(),
    );
    expect(JSON.stringify(report)).not.toMatch(/11144477735|paciente@|98888|Curitiba|Silva/);
  });

  it("flag off: the claim says disabled and LSX is never called", async () => {
    const { lsx, calls } = fakeLsx([lsxRow()]);
    const report = await runClinicLsxCadastroPullTick({
      service: { rpc: async () => ({ data: { enabled: false, records: [] }, error: null }) },
      lsxFor: () => lsx,
    });
    expect(report.enabled).toBe(false);
    expect(calls).toEqual([]);
  });

  it("a failed finish never reports success", async () => {
    const service = {
      async rpc(name: string) {
        if (name === "eva_clinic_lsx_cadastro_claim")
          return {
            data: {
              enabled: true,
              providerBaseUrl: "https://portal.mobimedical.com.br",
              records: [{ jobId: JOB, leaseId: LEASE, clientId: CLIENT, cpf: CPF }],
            },
            error: null,
          };
        return { data: null, error: { code: "55000" } };
      },
    };
    await expect(
      runClinicLsxCadastroPullTick({ service, lsxFor: () => fakeLsx([lsxRow()]).lsx }),
    ).rejects.toThrow("lsx_cadastro_finish_failed");
  });

  it("the worker reuses the LSX adapter, reads only, and logs no personal data", () => {
    const edge = read("supabase/functions/eva-clinic-lsx-cadastro-pull-worker/index.ts");
    expect(edge).toContain("requireInternalOrServiceRoleRequest");
    expect(edge).toContain("mobmedical.filterPatients");
    expect(edge).not.toMatch(/updatePatient|createPatient|togglePatient|fetch\(/);
    const lib = read("supabase/functions/_shared/clinic-lsx-cadastro-pull.ts");
    expect(lib).toContain('from "./clinic-lsx-patient-import.ts"');
    expect(lib).not.toMatch(/\bfetch\(|Deno\./);
  });

  it("the screen reads the confirmed LSX phone and formats it", () => {
    expect(
      parseLsxConfirmedPhone({ lsxPhone: "5541988887777", differsFromWhatsapp: true }),
    ).toEqual({ phone: "5541988887777", differsFromWhatsapp: true, confirmedAt: null });
    expect(parseLsxConfirmedPhone({ lsxPhone: "abc" })).toBeNull();
    expect(parseLsxConfirmedPhone(null)).toBeNull();
    expect(formatLsxPhone("5541988887777")).toBe("(41) 98888-7777");
    expect(formatLsxPhone("41988887777")).toBe("(41) 98888-7777");
  });
});
