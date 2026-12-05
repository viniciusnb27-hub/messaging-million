import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";

const secret = "synthetic-limited-first-access-secret-only-tests";
const sourceId = "11111111-1111-4111-8111-111111111111";
const handoffId = "22222222-2222-4222-8222-222222222222";
Deno.env.set("SUPABASE_URL", "https://synthetic.invalid");
Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", "synthetic-service-role-key-not-a-credential");
Deno.env.set("EVA_PATIENT_FIRST_ACCESS_CHALLENGE_SECRET", secret);
let handler: (request: Request) => Response | Promise<Response>;
const serveDescriptor = Object.getOwnPropertyDescriptor(Deno, "serve")!;
Object.defineProperty(Deno, "serve", {
  value: (fn: typeof handler) => {
    handler = fn;
  },
  configurable: true,
});
try {
  await import("./index.ts");
} finally {
  Object.defineProperty(Deno, "serve", serveDescriptor);
}

async function signature(value: string) {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const bytes = new Uint8Array(
    await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(value)),
  );
  return {
    bytes,
    encoded: btoa(String.fromCharCode(...bytes))
      .replace(/\+/g, "-")
      .replace(/\//g, "_")
      .replace(/=+$/, ""),
  };
}
async function invoke(body: unknown, rpcResult: unknown) {
  const calls: { url: string; body: Record<string, unknown> }[] = [];
  const previousFetch = globalThis.fetch;
  globalThis.fetch = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const request = new Request(input, init);
    calls.push({ url: request.url, body: await request.json() });
    return Response.json(rpcResult);
  }) as typeof fetch;
  try {
    const response = await handler(
      new Request("https://synthetic.invalid/functions/v1/eva-patient-clinic-handoff", {
        method: "POST",
        headers: {
          "content-type": "application/json",
          origin: "https://app.mobimedical.com.br",
        },
        body: JSON.stringify(body),
      }),
    );
    return { response, data: await response.json(), calls };
  } finally {
    globalThis.fetch = previousFetch;
  }
}

Deno.test(
  "signed limited redemption uses only the restricted RPC and returns one opaque capability",
  async () => {
    const input = {
      action: "confirm_initial_identity",
      challenge: `${sourceId}.${(await signature(sourceId)).encoded}`,
      cpf: "52998224725",
    };
    const result = await invoke(input, { accepted: true, handoffId });
    assertEquals(result.response.status, 202);
    assertEquals(result.calls.length, 1);
    assert(result.calls[0].url.endsWith("/rest/v1/rpc/eva_patient_limited_first_access_command"));
    assertEquals(result.calls[0].body, {
      p_action: "redeem",
      p_payload: { challenge_id: sourceId, cpf_digits: input.cpf },
    });
    assertEquals(result.data, {
      accepted: true,
      handoffToken: `${handoffId}.${(await signature(handoffId)).encoded}`,
    });
  },
);
Deno.test("invalid signature cannot call either RPC", async () => {
  const result = await invoke(
    {
      action: "confirm_initial_identity",
      challenge: `${sourceId}.${"A".repeat(43)}`,
      cpf: "52998224725",
    },
    {},
  );
  assertEquals(result.calls.length, 0);
  assertEquals(result.data, { accepted: true });
});
Deno.test(
  "PIN is exactly four digits and only its purpose-bound HMAC crosses the RPC boundary",
  async () => {
    const result = await invoke(
      {
        action: "initial_pin",
        challenge: `${handoffId}.${(await signature(handoffId)).encoded}`,
        fullName: "Synthetic Patient",
        pin: "1234",
        confirmation: "1234",
        consentAccepted: true,
      },
      { accepted: true, state: "onboarding", limited: true },
    );
    const hash = [...(await signature(`eva:patient-initial-pin:v1:${handoffId}:1234`)).bytes]
      .map((value) => value.toString(16).padStart(2, "0"))
      .join("");
    assertEquals(result.calls.length, 1);
    assertEquals(result.calls[0].body, {
      p_action: "pin",
      p_payload: { handoff_id: handoffId, full_name: "Synthetic Patient", pin_hash: hash },
    });
    assertEquals(result.data, { accepted: true, state: "onboarding", limited: true });
  },
);
Deno.test(
  "invalid PIN, mismatched confirmation, missing consent and extra authority all fail before RPC",
  async () => {
    const valid = {
      action: "initial_pin",
      challenge: `${handoffId}.${(await signature(handoffId)).encoded}`,
      fullName: "Synthetic Patient",
      pin: "1234",
      confirmation: "1234",
      consentAccepted: true,
    };
    for (const changes of [
      { pin: "12345" },
      { pin: "abcd" },
      { confirmation: "4321" },
      { consentAccepted: false },
      { userId: sourceId },
      { fullName: "" },
    ]) {
      const result = await invoke({ ...valid, ...changes }, {});
      assertEquals(result.calls.length, 0);
      assertEquals(result.data, { accepted: true });
    }
  },
);
Deno.test("legacy signed redemption retains its original RPC and output", async () => {
  const result = await invoke(
    {
      action: "confirm_identity",
      challenge: `${sourceId}.${(await signature(sourceId)).encoded}`,
      cpf: "52998224725",
    },
    { outcome: "REDEEMED", handoffId },
  );
  assertEquals(result.calls.length, 1);
  assert(result.calls[0].url.endsWith("/rest/v1/rpc/eva_patient_whatsapp_clinic_handoff_redeem"));
  assertEquals(result.data, {
    accepted: true,
    handoffToken: `${handoffId}.${(await signature(handoffId)).encoded}`,
  });
});
