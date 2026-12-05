import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import { createPatientTestResetResponse } from "@/lib/patient-test-reset-server";

const ORIGIN = "https://crm.yattatecnologia.com";
const TARGET = "642b0f3a-48e5-489c-997f-b3cc9ef6d3a0";
const OTHER_TARGET = "25214032-b9b5-4e06-bb38-861ff0965660";
const OPERATION = "11111111-2222-4333-8444-555555555555";
const OWNER = "88888888-2222-4333-8444-555555555555";
const TOKEN = "synthetic.owner.jwt";
const env = {
  SUPABASE_URL: "https://synthetic-project.supabase.co",
  SUPABASE_PUBLISHABLE_KEY: "synthetic-public-key",
  SUPABASE_SERVICE_ROLE_KEY: "synthetic-private-key",
} as NodeJS.ProcessEnv;
const validBody = {
  targetId: TARGET,
  reason: "Reset explicitly authorized test account",
  confirmed: true,
};
const prepared = { operationId: OPERATION, targetUserId: TARGET, status: "prepared" };
const completed = { ...prepared, status: "completed", phoneCleared: true };
function request(
  body: unknown = validBody,
  headers: Record<string, string> = {},
  url = ORIGIN,
  method = "POST",
) {
  return new Request(`${url}/api/patient-test-reset`, {
    method,
    headers: {
      origin: ORIGIN,
      "content-type": "application/json",
      authorization: `Bearer ${TOKEN}`,
      "sec-fetch-site": "same-origin",
      ...headers,
    },
    ...(method === "POST" ? { body: JSON.stringify(body) } : {}),
  });
}
type Stage = "user" | "prepare" | "delete" | "complete";
function harness(overrides: Partial<Record<Stage, unknown | Response | Error>> = {}) {
  const calls: Array<{
    stage: Stage;
    headers: Headers;
    body: Record<string, unknown> | null;
    method: string;
    path: string;
  }> = [];
  const fetchImpl = vi.fn<typeof fetch>(async (resource, init = {}) => {
    const url = new URL(resource instanceof Request ? resource.url : String(resource));
    const stage: Stage = url.pathname.endsWith("/eva_patient_test_reset_prepare")
      ? "prepare"
      : url.pathname.endsWith("/eva_patient_test_reset_complete")
        ? "complete"
        : url.pathname.includes("/admin/users/")
          ? "delete"
          : "user";
    calls.push({
      stage,
      headers: new Headers(init.headers),
      method: init.method ?? "GET",
      path: url.pathname,
      body: typeof init.body === "string" ? JSON.parse(init.body) : null,
    });
    const value =
      stage in overrides
        ? overrides[stage]
        : { user: { id: OWNER }, prepare: prepared, delete: { id: TARGET }, complete: completed }[
            stage
          ];
    if (value instanceof Error) throw value;
    return value instanceof Response ? value : Response.json(value);
  });
  return {
    calls,
    fetchImpl,
    run: (req = request()) => createPatientTestResetResponse(req, { env, fetchImpl }),
  };
}

describe("scoped patient test reset BFF", () => {
  it("uses the real owner JWT for both RPCs and a separate admin key for soft delete only", async () => {
    const h = harness();
    const result = await h.run();
    expect(result.status).toBe(200);
    expect(await result.json()).toEqual({
      stage: "COMPLETED",
      operationId: OPERATION,
      targetUserId: TARGET,
      phoneCleared: true,
    });
    expect(h.calls.map((call) => call.stage)).toEqual(["user", "prepare", "delete", "complete"]);
    for (const call of h.calls.filter((call) => call.stage !== "delete")) {
      expect(call.headers.get("authorization")).toBe(`Bearer ${TOKEN}`);
      expect(call.headers.get("apikey")).toBe(env.SUPABASE_PUBLISHABLE_KEY);
    }
    expect(h.calls[1].body).toEqual({ p_target_id: TARGET, p_reason: validBody.reason });
    expect(h.calls[2].method).toBe("DELETE");
    expect(h.calls[2].path).toBe(`/auth/v1/admin/users/${TARGET}`);
    expect(h.calls[2].headers.get("apikey")).toBe(env.SUPABASE_SERVICE_ROLE_KEY);
    expect(h.calls[2].body).toEqual({ should_soft_delete: true });
    expect(h.calls[3].body).toEqual({ p_operation_id: OPERATION });
    expect(result.headers.get("cache-control")).toContain("no-store");
    expect(result.headers.get("set-cookie")).toBeNull();
  });

  it("denies wrong host/origin/method and missing authentication before any upstream request", async () => {
    for (const [req, status] of [
      [request(validBody, {}, "https://app.mobimedical.com.br"), 404],
      [request(validBody, { host: "attacker.invalid" }), 404],
      [request(validBody, { origin: "https://attacker.invalid" }), 403],
      [request(validBody, { origin: "" }), 403],
      [request(validBody, { "sec-fetch-site": "cross-site" }), 403],
      [request(validBody, {}, ORIGIN, "GET"), 405],
      [request(validBody, { authorization: "" }), 401],
      [request(validBody, { authorization: "Bearer service-key" }), 401],
    ] as const) {
      const h = harness();
      expect((await h.run(req)).status).toBe(status);
      expect(h.fetchImpl).not.toHaveBeenCalled();
    }
  });

  it("bounds the body and rejects arbitrary targets, false confirmation, and actor spoofing", async () => {
    for (const body of [
      null,
      [],
      {},
      { ...validBody, targetId: OWNER },
      { ...validBody, confirmed: "true" },
      { ...validBody, confirmed: false },
      { ...validBody, actorUserId: OWNER },
      { ...validBody, reason: "short" },
      { ...validBody, reason: "x".repeat(2_100) },
      { ...validBody, reason: "reason\nspoof" },
    ]) {
      const h = harness();
      expect((await h.run(request(body))).status).toBe(400);
      expect(h.calls).toHaveLength(0);
    }
    const h = harness();
    expect((await h.run(request(validBody, { "content-length": "9999" }))).status).toBe(400);
    expect(h.calls).toHaveLength(0);
  });

  it("rejects invalid JWT and nonowner RPC denial without invoking admin", async () => {
    const anonymous = harness({ user: Response.json({ message: "Invalid JWT" }, { status: 401 }) });
    expect((await anonymous.run()).status).toBe(401);
    expect(anonymous.calls.map((call) => call.stage)).toEqual(["user"]);
    const patient = harness({
      prepare: Response.json({ code: "42501", message: "denied" }, { status: 403 }),
    });
    expect((await patient.run()).status).toBe(403);
    expect(patient.calls.map((call) => call.stage)).toEqual(["user", "prepare"]);
  });

  it("never deletes a different target even if prepare returns another allowlisted UUID", async () => {
    for (const value of [
      { ...prepared, targetUserId: OTHER_TARGET },
      { ...prepared, targetUserId: OWNER },
      { ...prepared, operationId: "invalid" },
      { ...prepared, status: "unexpected" },
      {},
      [prepared],
      null,
    ]) {
      const h = harness({ prepare: value });
      const result = await h.run();
      expect(result.status).toBe(202);
      expect((await result.json()).stage).toBe("PENDING");
      expect(h.calls.map((call) => call.stage)).toEqual(["user", "prepare"]);
    }
  });

  it("keeps partial failures pending, never claims success or leaks upstream credentials", async () => {
    for (const stage of ["prepare", "delete", "complete"] as const) {
      const h = harness({
        [stage]: Response.json(
          { message: `private ${env.SUPABASE_SERVICE_ROLE_KEY}` },
          { status: 503 },
        ),
      });
      const result = await h.run();
      const text = await result.text();
      expect(result.status).toBe(202);
      expect(text).toContain("PENDING");
      expect(text).not.toContain("COMPLETED");
      expect(text).not.toContain(env.SUPABASE_SERVICE_ROLE_KEY);
      expect(h.calls.length).toBe({ prepare: 2, delete: 3, complete: 4 }[stage]);
    }
  });

  it("sanitizes thrown transport details and does not fall back to hard delete", async () => {
    const h = harness({ delete: new Error(`Bearer ${TOKEN} ${env.SUPABASE_SERVICE_ROLE_KEY}`) });
    const result = await h.run();
    expect(result.status).toBe(202);
    expect(await result.text()).not.toContain(TOKEN);
    expect(h.calls.map((call) => call.stage)).toEqual(["user", "prepare", "delete"]);
    expect(h.calls[2].body).toEqual({ should_soft_delete: true });
  });

  it("requires completion proof matching the same operation and target, including phone clearance", async () => {
    for (const value of [
      { ...completed, phoneCleared: false },
      { ...completed, operationId: OWNER },
      { ...completed, targetUserId: OTHER_TARGET },
      prepared,
      { completed: true },
      null,
    ]) {
      const h = harness({ complete: value });
      const result = await h.run();
      expect(result.status).toBe(202);
      expect((await result.json()).stage).toBe("PENDING");
    }
  });

  it("revalidates completed operations through complete without repeating the administrative delete", async () => {
    const h = harness({ prepare: completed });
    expect((await h.run()).status).toBe(200);
    expect(h.calls.map((call) => call.stage)).toEqual(["user", "prepare", "complete"]);
  });

  it("uses the existing patient-scoped publishable key when configured", async () => {
    const h = harness();
    const result = await createPatientTestResetResponse(request(), {
      env: { ...env, EVA_PATIENT_AUTH_PUBLISHABLE_KEY: "synthetic-scoped-public-key" },
      fetchImpl: h.fetchImpl,
    });
    expect(result.status).toBe(200);
    expect(h.calls[0].headers.get("apikey")).toBe("synthetic-scoped-public-key");
    expect(h.calls[1].headers.get("apikey")).toBe("synthetic-scoped-public-key");
    expect(h.calls[3].headers.get("apikey")).toBe("synthetic-scoped-public-key");
  });

  it("stops an already-aborted request without reaching prepare or admin", async () => {
    const controller = new AbortController();
    controller.abort();
    const h = harness();
    const result = await h.run(new Request(request(), { signal: controller.signal }));
    expect(result.status).toBe(400);
    expect(h.calls).toHaveLength(0);
  });

  it("preserves request cancellation in every bounded upstream signal", async () => {
    const controller = new AbortController();
    const signals: AbortSignal[] = [];
    const h = harness();
    const result = await createPatientTestResetResponse(
      new Request(request(), { signal: controller.signal }),
      {
        env,
        fetchImpl: async (resource, init) => {
          expect(init?.redirect).toBe("error");
          signals.push(init!.signal!);
          return h.fetchImpl(resource, init);
        },
      },
    );
    expect(result.status).toBe(200);
    expect(signals).toHaveLength(4);
    controller.abort();
    expect(signals.every((signal) => signal.aborted)).toBe(true);
  });

  it("registers the exact route behind the existing patient host guard", () => {
    const server = readFileSync(`${process.cwd()}/src/server.ts`, "utf8");
    expect(server).toContain('url.pathname === "/api/patient-test-reset"');
    expect(server).toContain("withSecurityHeaders(await createPatientTestResetResponse(request))");
    expect(server.indexOf('=== "deny"')).toBeLessThan(
      server.indexOf('url.pathname === "/api/patient-test-reset"'),
    );
  });
});
