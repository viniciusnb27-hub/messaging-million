import { describe, expect, it } from "vitest";
import {
  resolveVoiceDevice,
  type VoiceDeviceClient,
} from "../../supabase/functions/_shared/voice-device";

const EMPRESA = "11111111-1111-4111-8111-111111111111";
const CHIP = "22222222-2222-4222-8222-222222222222";

function fake(rpcData: unknown, rpcError: unknown = null, chip06Empresa = "empresa-chip06") {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const chain = (table: string) => {
    const final = (data: unknown) => ({ maybeSingle: async () => ({ data, error: null }) });
    const row = table === "devices" ? { id: "chip06-id" } : { empresa_id: chip06Empresa };
    return {
      select: () => ({
        eq: () => ({ ilike: () => final(row), is: () => final(row) }),
      }),
    };
  };
  const client = {
    rpc: async (fn: string, args: Record<string, unknown>) => {
      calls.push({ fn, args });
      return { data: rpcData, error: rpcError };
    },
    from: chain,
  } as unknown as VoiceDeviceClient;
  return { client, calls };
}

describe("resolveVoiceDevice", () => {
  it("sem empresa_id usa o canário antigo do Chip06", async () => {
    const { client, calls } = fake(null);
    expect(await resolveVoiceDevice(client, {})).toEqual({
      ok: true,
      deviceId: "chip06-id",
      empresaId: "empresa-chip06",
      mode: "legacy_chip06",
    });
    expect(calls).toHaveLength(0);
  });

  it("flag desligada volta ao canário antigo", async () => {
    const { client } = fake({ ok: false, reason: "flag_off" }, null, EMPRESA);
    const result = await resolveVoiceDevice(client, { empresaId: EMPRESA });
    expect(result).toMatchObject({ ok: true, mode: "legacy_chip06" });
  });

  it("flag ligada usa o chip escolhido pela EVA e repassa hash e chip pedido", async () => {
    const { client, calls } = fake({ ok: true, device_id: CHIP });
    const result = await resolveVoiceDevice(client, {
      empresaId: EMPRESA,
      deviceId: CHIP,
      phoneHash: "a".repeat(64),
    });
    expect(result).toEqual({ ok: true, deviceId: CHIP, empresaId: EMPRESA, mode: "all_chips" });
    expect(calls[0]).toEqual({
      fn: "eva_voice_test_device_resolve",
      args: { p_empresa_id: EMPRESA, p_phone_hash: "a".repeat(64), p_device_id: CHIP },
    });
  });

  it("recusa chip fora da empresa, ambíguo ou sem chip conectado, sem cair no Chip06", async () => {
    for (const reason of ["device_not_eligible", "device_ambiguous", "no_connected_device"]) {
      const { client } = fake({ ok: false, reason });
      expect(await resolveVoiceDevice(client, { empresaId: EMPRESA })).toEqual({
        ok: false,
        reason,
      });
    }
  });

  it("flag desligada recusa quando o Chip06 é de outra empresa", async () => {
    const { client } = fake({ ok: false, reason: "flag_off" }, null, "outra-empresa");
    expect(await resolveVoiceDevice(client, { empresaId: EMPRESA })).toEqual({
      ok: false,
      reason: "chip06_other_empresa",
    });
  });

  it("falha fechada quando o resolvedor está indisponível", async () => {
    const { client } = fake(null, { code: "XX000" });
    expect(await resolveVoiceDevice(client, { empresaId: EMPRESA })).toEqual({
      ok: false,
      reason: "resolver_unavailable",
    });
  });
});

describe("migration eva.voz_todos_chips", () => {
  it("nasce desligada, só service_role e sem tocar tetos", async () => {
    const { readFile } = await import("node:fs/promises");
    const sql = await readFile(
      "supabase/migrations/20261115600000_eva_voz_todos_chips.sql",
      "utf8",
    );
    expect(sql).toContain("values ('eva.voz_todos_chips', false");
    expect(sql).toMatch(
      /grant execute on function public\.eva_voice_test_device_resolve\(uuid, text, uuid\)\s+to service_role/,
    );
    expect(sql).toContain("device.status = 'connected'");
    expect(sql).not.toMatch(/eva_voice_economy|eva_feature_flag_overrides\s*\(/);
  });
});
