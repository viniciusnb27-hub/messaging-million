import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import {
  evaluateSalvyDeviceDispatchReadiness,
  readinessFromRpc,
  salvyPhonesMatch,
  type SalvyReadinessClient,
} from "../../supabase/functions/_shared/salvyDispatchReadiness";

type Result = { data: unknown; error: { code?: string } | null };

// Minimal chainable PostgREST double: every builder method returns itself and
// awaiting it (or maybeSingle()) yields the configured result for the table.
function client(options: {
  rpc: Result;
  tables?: Record<string, Result>;
  calls?: string[];
}): SalvyReadinessClient {
  const builder = (table: string) => {
    const result = options.tables?.[table] ?? { data: null, error: null };
    const chain: any = {
      select: () => chain,
      eq: () => chain,
      in: () => chain,
      order: () => chain,
      limit: () => chain,
      maybeSingle: () => Promise.resolve(result),
      then: (resolve: (value: Result) => unknown) => resolve(result),
    };
    return chain;
  };
  return {
    rpc: (fn: string, args: Record<string, unknown>) => {
      options.calls?.push(`${fn}:${String(args.p_device_id)}`);
      return Promise.resolve(options.rpc);
    },
    from: (table: string) => {
      options.calls?.push(`from:${table}`);
      return builder(table);
    },
  };
}

const DEVICE = "8c0f3a4e-1d2b-4c5d-9e6f-7a8b9c0d1e2f";

describe("Salvy dispatch readiness", () => {
  it("lets a device without a Salvy link send (the pilot chip path)", async () => {
    const calls: string[] = [];
    const readiness = await evaluateSalvyDeviceDispatchReadiness(
      client({ rpc: { data: { ready: true, salvyLinked: false }, error: null }, calls }),
      DEVICE,
    );
    expect(readiness).toEqual({ ready: true, salvyLinked: false });
    expect(calls).toEqual([`eva_salvy_device_dispatch_readiness:${DEVICE}`]);
  });

  it("blocks a Salvy-backed device until its activation is confirmed", async () => {
    const readiness = await evaluateSalvyDeviceDispatchReadiness(
      client({
        rpc: {
          data: { ready: false, salvyLinked: true, code: "salvy_activation_incomplete" },
          error: null,
        },
      }),
      DEVICE,
    );
    expect(readiness).toEqual({ ready: false, status: 409, code: "salvy_activation_incomplete" });
  });

  it("fails closed when the readiness RPC errors for another reason", async () => {
    const readiness = await evaluateSalvyDeviceDispatchReadiness(
      client({ rpc: { data: null, error: { code: "57014" } } }),
      DEVICE,
    );
    expect(readiness).toEqual({
      ready: false,
      status: 503,
      code: "salvy_dispatch_guard_unavailable",
    });
  });

  it("fails closed on an empty or malformed RPC answer", () => {
    expect(readinessFromRpc(null)).toMatchObject({ ready: false, status: 503 });
    expect(readinessFromRpc([])).toMatchObject({ ready: false, status: 503 });
    expect(readinessFromRpc({ ready: false, code: "something_new" })).toEqual({
      ready: false,
      status: 409,
      code: "salvy_activation_incomplete",
    });
    expect(readinessFromRpc({ ready: false, code: "salvy_number_not_active" })).toEqual({
      ready: false,
      status: 409,
      code: "salvy_number_not_active",
    });
  });

  describe("before the migration is applied", () => {
    const missingRpc = { data: null, error: { code: "PGRST202" } };

    it("treats a schema without the legacy salvy_numbers table as no link", async () => {
      const readiness = await evaluateSalvyDeviceDispatchReadiness(
        client({
          rpc: missingRpc,
          tables: { salvy_numbers: { data: null, error: { code: "PGRST205" } } },
        }),
        DEVICE,
      );
      expect(readiness).toEqual({ ready: true, salvyLinked: false });
    });

    it("keeps the original legacy guard for a linked legacy number", async () => {
      const linked = { data: { id: "legacy-1", lifecycle_status: "active" }, error: null };
      const blocked = await evaluateSalvyDeviceDispatchReadiness(
        client({
          rpc: missingRpc,
          tables: {
            salvy_numbers: linked,
            channel_activation_sessions: {
              data: [{ status: "completed", whatsapp_device_id: DEVICE }, { status: "pending" }],
              error: null,
            },
          },
        }),
        DEVICE,
      );
      expect(blocked).toEqual({ ready: false, status: 409, code: "salvy_activation_incomplete" });

      const ready = await evaluateSalvyDeviceDispatchReadiness(
        client({
          rpc: missingRpc,
          tables: {
            salvy_numbers: linked,
            channel_activation_sessions: {
              data: [{ status: "completed", whatsapp_device_id: DEVICE }],
              error: null,
            },
          },
        }),
        DEVICE,
      );
      expect(ready).toEqual({ ready: true, salvyLinked: true });
    });

    it("fails closed when the legacy lookup itself is unavailable", async () => {
      const readiness = await evaluateSalvyDeviceDispatchReadiness(
        client({
          rpc: missingRpc,
          tables: { salvy_numbers: { data: null, error: { code: "08006" } } },
        }),
        DEVICE,
      );
      expect(readiness).toMatchObject({ ready: false, status: 503 });
    });
  });
});

describe("Salvy connected-phone evidence", () => {
  it("matches the Salvy E.164 number with the WhatsApp JID with or without the ninth digit", () => {
    expect(salvyPhonesMatch("+5541999994160", "5541999994160")).toBe(true);
    expect(salvyPhonesMatch("+5541999994160", "554199994160@s.whatsapp.net")).toBe(true);
    expect(salvyPhonesMatch("+55 (41) 99999-4160", "554199994160")).toBe(true);
  });

  it("never matches a different, empty or truncated number", () => {
    expect(salvyPhonesMatch("+5541999994160", "5541999994161")).toBe(false);
    expect(salvyPhonesMatch("+5541999994160", "5511999994160")).toBe(false);
    expect(salvyPhonesMatch("+5541999994160", null)).toBe(false);
    expect(salvyPhonesMatch("", "")).toBe(false);
    expect(salvyPhonesMatch("4160", "4160")).toBe(false);
  });
});

describe("Salvy readiness wiring", () => {
  const root = path.resolve(__dirname, "../..");
  const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

  it("guards every governed WhatsApp send path and the blast rotation", () => {
    expect(read("supabase/functions/_shared/messageDelivery.ts")).toMatch(
      /assertReactiveReplyDeliveryAllowed\(context, destination\);\s+await assertSalvyDeliveryReady\(context\.service, context\.device\.id\);/,
    );
    const blast = read("supabase/functions/blast-processor/index.ts");
    expect(blast).toContain("evaluateSalvyDeviceDispatchReadiness(");
    expect(blast.indexOf("evaluateSalvyDeviceDispatchReadiness(")).toBeLessThan(
      blast.indexOf("return activeDevice;"),
    );
  });

  it("confirms activation only from the provider-reported phone", () => {
    const connect = read("supabase/functions/device-connect/index.ts");
    expect(connect).toContain("confirmSalvyActivation(supabase, device_id, current.phone_number)");
    expect(connect).toContain(
      "confirmSalvyActivation(supabase, device_id, connected.phone_number)",
    );
    expect(connect).not.toMatch(/confirmSalvyActivation\([^)]*device\.phone_number/);
    const reconnect = read("supabase/functions/salvy-reconnect/index.ts");
    expect(reconnect).toContain("confirmActivation(service, device.id, current.phone_number)");
    expect(reconnect).not.toMatch(/confirmActivation\([^)]*inventory\.e164/);
  });

  it("assigns a newly created instance to the selected operation", () => {
    expect(read("supabase/functions/device-create-instance/index.ts")).toContain(
      'from("device_empresa_assignments").insert(',
    );
    expect(read("src/pages/DevicesPage.tsx")).toMatch(
      /"device-create-instance"[\s\S]{0,200}empresa_id: empresaId/,
    );
  });

  it("repairs the allocation ledger insert in the confirmation migration", () => {
    const migration = read(
      "supabase/migrations/20261018000000_eva_salvy_activation_connected_confirmation.sql",
    );
    expect(migration).toContain("'SALVY_NUMBER_ALLOCATED', 'SALVY_NUMBER_ALLOCATION',");
    expect(migration).not.toMatch(/verification_code\s*=|sms_code|otp/i);
  });
});
