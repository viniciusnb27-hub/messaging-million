import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  chipContinuityIdempotencyKey,
  routeReplyChip,
} from "../../supabase/functions/_shared/chip-router";

const A = "c4300000-0000-4000-8000-00000000000a";
const B = "c4300000-0000-4000-8000-00000000000b";
const read = (path: string) => readFileSync(path, "utf8").replace(/\r\n/g, "\n");

function rpcClient(result: { data: unknown; error: unknown } | Error) {
  const calls: Array<[string, Record<string, unknown>]> = [];
  return {
    calls,
    client: {
      rpc: (fn: string, args: Record<string, unknown>) => {
        calls.push([fn, args]);
        return result instanceof Error ? Promise.reject(result) : Promise.resolve(result);
      },
    },
  };
}

describe("roteador de chips: chip da resposta", () => {
  it("troca para o chip saudável e traz a mensagem de continuidade", async () => {
    const fake = rpcClient({
      data: {
        routerEnabled: true,
        deviceId: B,
        switched: true,
        reason: "switched_to_healthy_chip",
        continuityMessage:
          " Oi, aqui é a Eva da MobiMedical, continuando seu atendimento por este número. ",
      },
      error: null,
    });
    await expect(
      routeReplyChip(fake.client, {
        conversationId: "c1",
        currentDeviceId: A,
        currentFailed: true,
      }),
    ).resolves.toEqual({
      routerEnabled: true,
      deviceId: B,
      switched: true,
      reason: "switched_to_healthy_chip",
      continuityMessage:
        "Oi, aqui é a Eva da MobiMedical, continuando seu atendimento por este número.",
    });
    expect(fake.calls).toEqual([
      [
        "eva_chip_router_reply_device",
        { p_conversation_id: "c1", p_current_device_id: A, p_current_failed: true },
      ],
    ]);
  });

  it("nunca troca quando a flag está desligada, a RPC falta ou devolve lixo", async () => {
    const off = rpcClient({
      data: { routerEnabled: false, deviceId: A, switched: false, reason: "router_disabled" },
      error: null,
    });
    expect(
      (
        await routeReplyChip(off.client, {
          conversationId: "c",
          currentDeviceId: A,
          currentFailed: true,
        })
      )?.switched,
    ).toBe(false);
    const missing = rpcClient({ data: null, error: { code: "PGRST202" } });
    await expect(
      routeReplyChip(missing.client, {
        conversationId: "c",
        currentDeviceId: A,
        currentFailed: false,
      }),
    ).resolves.toBeNull();
    const broken = rpcClient(new Error("network"));
    await expect(
      routeReplyChip(broken.client, {
        conversationId: "c",
        currentDeviceId: A,
        currentFailed: false,
      }),
    ).resolves.toBeNull();
    const garbage = rpcClient({ data: { switched: true, deviceId: "not-a-uuid" }, error: null });
    expect(
      (
        await routeReplyChip(garbage.client, {
          conversationId: "c",
          currentDeviceId: A,
          currentFailed: true,
        })
      )?.switched,
    ).toBe(false);
  });

  it("a continuidade tem chave própria, fora do prefixo do job", () => {
    expect(chipContinuityIdempotencyKey({ jobId: "job-1", conversationId: "c", deviceId: B })).toBe(
      `chip-switch:job-1:${B}`,
    );
    expect(chipContinuityIdempotencyKey({ jobId: null, conversationId: "c", deviceId: B })).toBe(
      `chip-switch:c:${B}`,
    );
  });

  it("a process-message tenta outro chip uma vez e manda a continuidade antes da resposta", () => {
    const source = read("supabase/functions/process-message/index.ts");
    expect(source).toContain("await switchReplyChip(false);");
    expect(source).toContain("if (chipAttempt >= 1 || !(await switchReplyChip(true))) {");
    expect(source.match(/await sendPendingChipContinuity\(number\);/g)?.length).toBe(3);
    for (const error of [
      "device_circuit_open",
      "device_unavailable",
      "device_health_check_failed",
    ]) {
      expect(source).toContain(`chipFailure = "${error}"`);
    }
  });
});
