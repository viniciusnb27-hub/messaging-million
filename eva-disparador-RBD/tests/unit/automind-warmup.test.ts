import fs from "node:fs";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  AutomindOperationError,
  automindReadiness,
  automindWarmupGate,
  classifyAutomindFailure,
  enrollInAutomind,
  removeFromAutomind,
  stillInAutomind,
  sweepAutomind,
  warmingDecision,
  type AutomindDeps,
  type AutomindDeviceState,
  type RpcClient,
} from "../../supabase/functions/_shared/automindWarmup";
import {
  provisionRaulInstance,
  RaulMaturadorError,
  removeRaulInstance,
} from "../../supabase/functions/_shared/raulMaturador";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const EMPRESA = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const DEVICE = "33333333-3333-4333-8333-333333333333";
const KEY = "44444444-4444-4444-8444-444444444444";
const CHIP_TOKEN = "chip-instance-secret";
const OPEN = { AUTOMIND_WARMUP_ENABLED: "true", AUTOMIND_WARMUP_EMPRESA_ID: EMPRESA };

type Call = { fn: string; args: Record<string, unknown> };

/** Fake Supabase client: answers each RPC from a table and records every call. */
function fakeRpc(answers: Record<string, unknown | ((args: Record<string, unknown>) => unknown)>) {
  const calls: Call[] = [];
  const client: RpcClient = {
    rpc: (fn, args) => {
      calls.push({ fn, args });
      const answer = answers[fn];
      const value =
        typeof answer === "function" ? (answer as (a: typeof args) => unknown)(args) : answer;
      if (value && typeof value === "object" && "error" in (value as object))
        return Promise.resolve(value as { data: unknown; error: { code?: string } });
      return Promise.resolve({ data: value ?? null, error: null });
    },
  };
  return { client, calls };
}

const allowedBegin = (args: Record<string, unknown>) => ({
  allowed: true,
  attemptKey: args.p_attempt_key,
  instanceName: "chip-41-a",
  runtimeProvider: "uazapi",
  status: "enrolling",
});

function deps(service: RpcClient, overrides: Partial<AutomindDeps> = {}): AutomindDeps {
  return {
    service,
    loadInstanceToken: vi.fn().mockResolvedValue(CHIP_TOKEN),
    provision: vi.fn().mockResolvedValue({ ok: true }),
    remove: vi.fn().mockResolvedValue({ ok: true }),
    newAttemptKey: () => KEY,
    ...overrides,
  };
}

describe("Automind gate: flag + fixed tenant", () => {
  it("is closed unless AUTOMIND_WARMUP_ENABLED=true", () => {
    expect(automindWarmupGate({}, EMPRESA)).toEqual({
      enabled: false,
      code: "automind_warmup_disabled",
    });
    expect(automindWarmupGate({ ...OPEN, AUTOMIND_WARMUP_ENABLED: "1" }, EMPRESA).enabled).toBe(
      false,
    );
  });

  it("is closed for any company other than AUTOMIND_WARMUP_EMPRESA_ID", () => {
    expect(automindWarmupGate(OPEN, OTHER).code).toBe("automind_tenant_not_allowed");
    expect(automindWarmupGate({ AUTOMIND_WARMUP_ENABLED: "true" }, EMPRESA).code).toBe(
      "automind_tenant_not_allowed",
    );
    expect(automindWarmupGate(OPEN, EMPRESA.toUpperCase())).toEqual({ enabled: true, code: null });
  });
});

describe("Automind answers", () => {
  it("treats a timeout, a 5xx and a broken transport as unknown (never retried)", () => {
    for (const category of ["timeout", "unavailable", "unknown"] as const) {
      expect(
        classifyAutomindFailure(new RaulMaturadorError(504, `x_${category}`, category, "m")),
      ).toEqual({ outcome: "unknown", code: `x_${category}` });
    }
    expect(classifyAutomindFailure(new Error("boom"))).toEqual({
      outcome: "unknown",
      code: "automind_unexpected_failure",
    });
  });

  it("treats a definite refusal as error (nothing happened outside)", () => {
    for (const category of [
      "configuration",
      "validation",
      "authentication",
      "rate_limit",
      "rejected",
    ] as const) {
      expect(classifyAutomindFailure(new RaulMaturadorError(400, "c", category, "m")).outcome).toBe(
        "error",
      );
    }
  });
});

describe("readiness", () => {
  const base = {
    daysInWarmup: 0,
    requiredDays: 7,
    connected: true,
    healthScore: 1,
    failureStreak: 0,
    released: false,
  };

  it("is ready only after the required days, unless the owner released it", () => {
    expect(automindReadiness({ ...base, daysInWarmup: 6 }).ready).toBe(false);
    expect(automindReadiness({ ...base, daysInWarmup: 7 })).toMatchObject({
      ready: true,
      score: 100,
    });
    expect(automindReadiness({ ...base, released: true }).ready).toBe(true);
    expect(automindReadiness({ ...base, daysInWarmup: 3, requiredDays: 3 }).ready).toBe(true);
  });

  it("uses the chip health from UAZAPI in the score", () => {
    expect(automindReadiness({ ...base, daysInWarmup: 7, connected: false }).score).toBe(40);
    expect(automindReadiness({ ...base, daysInWarmup: 7, failureStreak: 2 }).score).toBe(80);
    expect(automindReadiness({ ...base, daysInWarmup: 0 }).reasons).toContain(
      "faltam 7 dia(s) no Automind",
    );
  });
});

describe("enroll in Automind", () => {
  it("begins in the database, reads the chip's own token on the server and records the receipt", async () => {
    const service = fakeRpc({ eva_automind_finish: { status: "enrolled" } });
    const owner = fakeRpc({ eva_automind_enroll_begin: allowedBegin });
    const d = deps(service.client);

    const result = await enrollInAutomind(d, owner.client, {
      empresaId: EMPRESA,
      deviceId: DEVICE,
    });

    expect(result).toEqual({
      operation: "enroll",
      deviceId: DEVICE,
      called: true,
      status: "enrolled",
      code: null,
      externalEffects: true,
    });
    expect(owner.calls).toEqual([
      {
        fn: "eva_automind_enroll_begin",
        args: { p_empresa_id: EMPRESA, p_device_id: DEVICE, p_attempt_key: KEY },
      },
    ]);
    expect(d.loadInstanceToken).toHaveBeenCalledWith(DEVICE);
    expect(d.provision).toHaveBeenCalledWith(
      { provider: "uazapi", instanceName: "chip-41-a", token: CHIP_TOKEN },
      { timeoutMs: undefined },
    );
    expect(service.calls).toEqual([
      {
        fn: "eva_automind_finish",
        args: {
          p_device_id: DEVICE,
          p_attempt_key: KEY,
          p_outcome: "enrolled",
          p_error_code: null,
        },
      },
    ]);
    // The chip token never leaves towards the database or the caller.
    expect(JSON.stringify([result, service.calls, owner.calls])).not.toContain(CHIP_TOKEN);
  });

  it("is idempotent: an enrolled, in-flight or unknown chip is not sent to Automind again", async () => {
    for (const status of ["enrolled", "enrolling", "unknown"]) {
      const service = fakeRpc({});
      const owner = fakeRpc({ eva_automind_enroll_begin: { allowed: false, status } });
      const d = deps(service.client);
      const result = await enrollInAutomind(d, owner.client, {
        empresaId: EMPRESA,
        deviceId: DEVICE,
      });
      expect(result).toMatchObject({ called: false, status, externalEffects: false });
      expect(d.provision).not.toHaveBeenCalled();
      expect(d.loadInstanceToken).not.toHaveBeenCalled();
      expect(service.calls).toEqual([]);
    }
  });

  it("does not trust an allowed receipt for another attempt", async () => {
    const owner = fakeRpc({
      eva_automind_enroll_begin: { allowed: true, attemptKey: "someone-else", status: "enrolling" },
    });
    const d = deps(fakeRpc({}).client);
    const result = await enrollInAutomind(d, owner.client, {
      empresaId: EMPRESA,
      deviceId: DEVICE,
    });
    expect(result.called).toBe(false);
    expect(d.provision).not.toHaveBeenCalled();
  });

  it("a timeout leaves the chip unknown and is not retried", async () => {
    const service = fakeRpc({ eva_automind_finish: {} });
    const owner = fakeRpc({ eva_automind_enroll_begin: allowedBegin });
    const provision = vi
      .fn()
      .mockRejectedValue(
        new RaulMaturadorError(504, "raul_upstream_timeout", "timeout", "t", "provision", "uazapi"),
      );
    const d = deps(service.client, { provision });

    const result = await enrollInAutomind(d, owner.client, {
      empresaId: EMPRESA,
      deviceId: DEVICE,
    });

    expect(result).toMatchObject({
      called: true,
      status: "unknown",
      code: "raul_upstream_timeout",
      externalEffects: "unknown",
    });
    expect(provision).toHaveBeenCalledTimes(1);
    expect(service.calls[0].args).toMatchObject({
      p_outcome: "unknown",
      p_error_code: "raul_upstream_timeout",
    });
  });

  it("a missing chip token finishes as error without calling Automind", async () => {
    const service = fakeRpc({ eva_automind_finish: {} });
    const owner = fakeRpc({ eva_automind_enroll_begin: allowedBegin });
    const d = deps(service.client, {
      loadInstanceToken: vi.fn().mockRejectedValue(new Error("x")),
    });
    const result = await enrollInAutomind(d, owner.client, {
      empresaId: EMPRESA,
      deviceId: DEVICE,
    });
    expect(result).toMatchObject({
      called: false,
      status: "error",
      code: "automind_token_missing",
    });
    expect(d.provision).not.toHaveBeenCalled();
    expect(service.calls[0].args).toMatchObject({ p_outcome: "error" });
  });

  it("refuses a non-owner and a switched-off budget before any Automind call", async () => {
    for (const [code, status, expected] of [
      ["42501", 403, "automind_enroll_refused_forbidden"],
      ["23514", 409, "automind_enroll_refused"],
    ] as const) {
      const owner = fakeRpc({ eva_automind_enroll_begin: { error: { code } } });
      const d = deps(fakeRpc({}).client);
      const failure = await enrollInAutomind(d, owner.client, {
        empresaId: EMPRESA,
        deviceId: DEVICE,
      }).catch((e) => e);
      expect(failure).toBeInstanceOf(AutomindOperationError);
      expect(failure).toMatchObject({ status, code: expected });
      expect(d.provision).not.toHaveBeenCalled();
      expect(d.loadInstanceToken).not.toHaveBeenCalled();
    }
  });

  it("fails loudly when the receipt cannot be recorded", async () => {
    const service = fakeRpc({ eva_automind_finish: { error: { code: "XX000" } } });
    const owner = fakeRpc({ eva_automind_enroll_begin: allowedBegin });
    await expect(
      enrollInAutomind(deps(service.client), owner.client, {
        empresaId: EMPRESA,
        deviceId: DEVICE,
      }),
    ).rejects.toMatchObject({ code: "automind_audit_unavailable" });
  });
});

describe("remove from Automind", () => {
  it("manual removal goes through the owner's begin and records removed", async () => {
    const service = fakeRpc({ eva_automind_finish: {} });
    const owner = fakeRpc({ eva_automind_remove_begin: allowedBegin });
    const d = deps(service.client);
    const result = await removeFromAutomind(d, owner.client, {
      empresaId: EMPRESA,
      deviceId: DEVICE,
      trigger: "manual",
    });
    expect(result).toMatchObject({ operation: "remove", called: true, status: "removed" });
    expect(owner.calls[0]).toEqual({
      fn: "eva_automind_remove_begin",
      args: { p_empresa_id: EMPRESA, p_device_id: DEVICE, p_attempt_key: KEY, p_trigger: "manual" },
    });
    expect(d.remove).toHaveBeenCalledWith(
      { provider: "uazapi", instanceName: "chip-41-a" },
      { timeoutMs: undefined },
    );
    expect(d.provision).not.toHaveBeenCalled();
  });

  it("does nothing for a chip that is not in Automind", async () => {
    const owner = fakeRpc({ eva_automind_remove_begin: { allowed: false, status: "none" } });
    const d = deps(fakeRpc({}).client);
    const result = await removeFromAutomind(d, owner.client, {
      empresaId: EMPRESA,
      deviceId: DEVICE,
      trigger: "manual",
    });
    expect(result).toMatchObject({ called: false, status: "none" });
    expect(d.remove).not.toHaveBeenCalled();
  });
});

describe("scheduler sweep (automatic removal)", () => {
  it("does nothing at all while AUTOMIND_WARMUP_ENABLED is off", async () => {
    const service = fakeRpc({});
    const d = deps(service.client);
    await expect(sweepAutomind(d, {})).rejects.toMatchObject({ status: 423 });
    expect(service.calls).toEqual([]);
    expect(d.remove).not.toHaveBeenCalled();
  });

  it("takes out chips of a switched-off budget, only for the fixed tenant", async () => {
    const service = fakeRpc({
      eva_automind_due_removals: [
        { empresaId: EMPRESA, deviceId: DEVICE, trigger: "kill_switch" },
        { empresaId: OTHER, deviceId: "other-device", trigger: "kill_switch" },
      ],
      eva_automind_remove_begin: allowedBegin,
      eva_automind_finish: {},
    });
    const d = deps(service.client);
    const result = await sweepAutomind(d, OPEN);
    expect(result.results).toEqual([
      {
        deviceId: DEVICE,
        trigger: "kill_switch",
        outcome: "removed",
        code: null,
        runAssigned: false,
      },
      { deviceId: "other-device", trigger: "kill_switch", outcome: "tenant_not_allowed" },
    ]);
    expect(d.remove).toHaveBeenCalledTimes(1);
    expect(service.calls.find((c) => c.fn === "eva_automind_remove_begin")?.args.p_trigger).toBe(
      "kill_switch",
    );
  });

  it("after the days, removes from Automind and moves the pipeline run to the sales rotation", async () => {
    const service = fakeRpc({
      eva_automind_due_removals: [{ empresaId: EMPRESA, deviceId: DEVICE, trigger: "ready" }],
      eva_automind_remove_begin: allowedBegin,
      eva_automind_finish: {},
      eva_automind_device_state: { status: "removed", ready: true, warmingRunId: "run-1" },
      eva_chip_pipeline_assign_after_warmup: { status: "assigned" },
    });
    const result = await sweepAutomind(deps(service.client), OPEN);
    expect(result.results[0]).toMatchObject({ outcome: "removed", runAssigned: true });
    expect(service.calls.map((c) => c.fn)).toEqual([
      "eva_automind_due_removals",
      "eva_automind_remove_begin",
      "eva_automind_finish",
      "eva_automind_device_state",
      "eva_chip_pipeline_assign_after_warmup",
    ]);
  });

  it("an unknown removal does not move the chip to sales", async () => {
    const service = fakeRpc({
      eva_automind_due_removals: [{ empresaId: EMPRESA, deviceId: DEVICE, trigger: "ready" }],
      eva_automind_remove_begin: allowedBegin,
      eva_automind_finish: {},
    });
    const remove = vi
      .fn()
      .mockRejectedValue(new RaulMaturadorError(504, "raul_upstream_timeout", "timeout", "t"));
    const result = await sweepAutomind(deps(service.client, { remove }), OPEN);
    expect(result.results[0]).toMatchObject({ outcome: "unknown", runAssigned: false });
    expect(service.calls.map((c) => c.fn)).not.toContain("eva_chip_pipeline_assign_after_warmup");
  });
});

describe("chip pipeline warming step", () => {
  const state = (patch: Partial<AutomindDeviceState>): AutomindDeviceState => ({
    status: "enrolled",
    lastOperation: "enroll",
    ready: false,
    stale: false,
    daysInWarmup: 2,
    requiredDays: 7,
    ...patch,
  });

  it("waits while the chip warms and never assigns from an unknown state", () => {
    expect(warmingDecision(state({}), true)).toEqual({ kind: "wait", waitingFor: "automind_days" });
    expect(warmingDecision(state({ status: "unknown", ready: true }), true)).toEqual({
      kind: "wait",
      waitingFor: "automind_unknown",
    });
    expect(warmingDecision(state({ stale: true, status: "enrolling" }), true).kind).toBe("wait");
    expect(
      warmingDecision(state({ status: "error", lastOperation: "remove", ready: true }), true),
    ).toEqual({ kind: "wait", waitingFor: "automind_error" });
  });

  it("enrolls a fresh chip only with the gate open", () => {
    expect(warmingDecision(state({ status: "none" }), true)).toEqual({ kind: "enroll" });
    expect(warmingDecision(state({ status: "none" }), false)).toEqual({
      kind: "wait",
      waitingFor: "automind_disabled",
    });
  });

  it("removes from Automind before the sales rotation, or assigns a released chip", () => {
    expect(warmingDecision(state({ ready: true }), true)).toEqual({ kind: "remove_then_assign" });
    expect(warmingDecision(state({ ready: true }), false).kind).toBe("wait");
    expect(warmingDecision(state({ status: "removed", ready: true }), false)).toEqual({
      kind: "assign",
    });
    expect(warmingDecision(state({ status: "none", ready: true }), false)).toEqual({
      kind: "assign",
    });
  });

  it("knows when Automind may still be talking on the chip", () => {
    expect(stillInAutomind({ status: "enrolled" })).toBe(true);
    expect(stillInAutomind({ status: "error", lastOperation: "remove" })).toBe(true);
    expect(stillInAutomind({ status: "error", lastOperation: "enroll" })).toBe(false);
    expect(stillInAutomind({ status: "removed" })).toBe(false);
  });
});

describe("real Automind client with fetch mocked (no network)", () => {
  const env: Record<string, string> = {
    AUTOMIND_CONNECT_URL: "https://automind.example/webhook/create",
    AUTOMIND_DISCONNECT_URL: "https://automind.example/webhook/remove",
    AUTOMIND_BASIC_AUTH: "test-user:test-pass",
    UAZAPI_URL: "https://uazapi.example",
  };

  beforeEach(() => {
    vi.stubGlobal("Deno", { env: { get: (name: string) => env[name] } });
  });
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  function realDeps(service: RpcClient): AutomindDeps {
    return deps(service, {
      provision: provisionRaulInstance,
      remove: removeRaulInstance,
      timeoutMs: 20,
    });
  }

  it("enrolls through the connect webhook once and records enrolled", async () => {
    const fetchMock = vi.fn().mockResolvedValue(new Response("{}", { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);
    const service = fakeRpc({ eva_automind_finish: {} });
    const owner = fakeRpc({ eva_automind_enroll_begin: allowedBegin });
    const result = await enrollInAutomind(realDeps(service.client), owner.client, {
      empresaId: EMPRESA,
      deviceId: DEVICE,
    });
    expect(result.status).toBe("enrolled");
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe(env.AUTOMIND_CONNECT_URL);
    expect(JSON.parse(init.body)).toEqual({
      provider: "uazapi",
      url: env.UAZAPI_URL,
      instancia: "chip-41-a",
      token: CHIP_TOKEN,
    });
  });

  it("a hanging Automind becomes unknown after the timeout", async () => {
    const fetchMock = vi.fn(
      (_url: string, init: RequestInit) =>
        new Promise((_resolve, reject) => {
          init.signal?.addEventListener("abort", () =>
            reject(new DOMException("aborted", "AbortError")),
          );
        }),
    );
    vi.stubGlobal("fetch", fetchMock);
    const service = fakeRpc({ eva_automind_finish: {} });
    const owner = fakeRpc({ eva_automind_enroll_begin: allowedBegin });
    const result = await enrollInAutomind(realDeps(service.client), owner.client, {
      empresaId: EMPRESA,
      deviceId: DEVICE,
    });
    expect(result).toMatchObject({ status: "unknown", code: "raul_upstream_timeout" });
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it("a rejected credential is a definite error", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response("no", { status: 401 })));
    const service = fakeRpc({ eva_automind_finish: {} });
    const owner = fakeRpc({ eva_automind_remove_begin: allowedBegin });
    const result = await removeFromAutomind(realDeps(service.client), owner.client, {
      empresaId: EMPRESA,
      deviceId: DEVICE,
      trigger: "manual",
    });
    expect(result).toMatchObject({ status: "error", code: "raul_auth_rejected" });
  });
});

describe("Automind source contracts", () => {
  const fn = read("supabase/functions/automind-warmup/index.ts");
  const edge = read("supabase/functions/_shared/automindEdge.ts");
  const pipeline = read("supabase/functions/chip-pipeline/index.ts");
  const sql = read("supabase/migrations/20261020220000_eva_automind_warmup.sql");
  const scheduler = read("scripts/eva-scheduler.mjs");

  it("every owner action needs the active C-Level owner and the gate", () => {
    expect(fn).toContain("await requireOwner(request, input.empresaId);");
    expect(fn).toContain('"integrations.salvy.manage"');
    expect(fn.match(/requireGate\(input\.empresaId\)/g)?.length).toBe(3);
    expect(fn).toContain('if (!internal) throw new HttpError(403, "forbidden"');
    expect(edge).toContain('Deno.env.get("AUTOMIND_WARMUP_ENABLED")');
    expect(edge).toContain('Deno.env.get("AUTOMIND_WARMUP_EMPRESA_ID")');
    expect(edge).toContain(".instance_token");
  });

  it("never returns or logs the chip token", () => {
    expect(fn).not.toMatch(/instance_token|token:/);
    expect(edge).not.toMatch(/logEvent|console\./);
  });

  it("the pipeline enters the sales rotation only after Automind", () => {
    expect(pipeline).toContain('rpc("eva_chip_pipeline_assign_after_warmup"');
    expect(pipeline).not.toContain('record(service, run.id, "assigned")');
    expect(pipeline).toContain("warmingDecision(state, gateOpen)");
    const attach = sql.slice(sql.indexOf("function public.eva_chip_pipeline_attach_agent"));
    expect(attach.slice(0, attach.indexOf("$$;"))).not.toContain("agent_devices");
    const assign = sql.slice(sql.indexOf("function public.eva_chip_pipeline_assign_after_warmup"));
    expect(assign.slice(0, assign.indexOf("$$;"))).toContain("insert into public.agent_devices");
    expect(sql).toContain("Warm-up steps go through attach_agent and assign_after_warmup");
  });

  it("the scheduler only sweeps (removes) and has no warmup-engine job", () => {
    expect(scheduler).toContain('env.AUTOMIND_WARMUP_ENABLED === "true"');
    expect(scheduler).toContain('jobs.push("automind-warmup")');
    expect(scheduler).not.toContain('jobs.push("warmup-engine")');
    expect(scheduler).not.toContain("WARMUP_ENGINE_ENABLED");
    expect(read("deploy/env/scheduler.env.example")).toContain("AUTOMIND_WARMUP_ENABLED=false");
  });

  it("the retired internal engine answers 410 and sends nothing", () => {
    const retired = read("supabase/functions/warmup-engine/index.ts");
    expect(retired).toContain("410");
    expect(retired).toContain('"warmup_engine_retired"');
    expect(retired).not.toMatch(/sendText|fetch\(|\.rpc\(|getDeviceCredentials/);
    for (const signature of [
      "eva_warmup_plan_day(uuid,date)",
      "eva_warmup_session_set_script(uuid,jsonb)",
      "eva_warmup_claim_next(integer)",
      "eva_warmup_record_sent(uuid,integer,text,text,text,integer)",
    ]) {
      expect(sql).toContain(
        `revoke all on function public.${signature} from public, anon, authenticated, service_role;`,
      );
    }
    expect(sql).not.toMatch(/drop table|delete from|truncate/i);
  });
});
