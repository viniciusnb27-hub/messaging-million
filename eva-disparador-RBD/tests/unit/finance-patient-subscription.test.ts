import { describe, expect, it, vi } from "vitest";
import {
  asaasDiagnosticPath,
  AsaasPatientSubscriptionError,
  isAsaasPatientSubscriptionExternalEffectPossible,
  issueAsaasPatientSubscription,
  addOneCalendarMonth,
  isValidPixCopyPaste,
  readAsaasPaymentPixQrCode,
  reconcileAsaasPatientSubscription,
  selectAsaasPatientCustomer,
} from "../../supabase/functions/_shared/finance-patient-subscription.ts";

const input = {
  token: "synthetic-token",
  externalReference: "eva_patient_plan:contract-1:cycle-1",
  amountCents: 4990,
  dueDate: "2026-10-21",
  customer: { legalName: "Pessoa Sintética", document: "52998224725", phone: "11999999999" },
};
const response = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
const subscription = {
  id: "sub_synthetic_1",
  customer: "cus_synthetic_1",
  status: "ACTIVE",
  billingType: "PIX",
  cycle: "MONTHLY",
  value: 49.9,
  nextDueDate: input.dueDate,
  externalReference: input.externalReference,
};

describe("Asaas patient subscription adapter", () => {
  it("creates a monthly PIX subscription and preserves its id while the first charge is pending", async () => {
    const calls: { url: string; method: string; body?: Record<string, unknown> }[] = [];
    const receipt = await issueAsaasPatientSubscription(input, async (url, init) => {
      const path = String(url);
      const method = init?.method ?? "GET";
      calls.push({
        url: path,
        method,
        body: typeof init?.body === "string" ? JSON.parse(init.body) : undefined,
      });
      if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
      if (path.includes("/customers?"))
        return response({
          data: [{ id: "cus_synthetic_1", cpfCnpj: input.customer.document }],
          hasMore: false,
        });
      if (method === "POST" && path.endsWith("/subscriptions")) return response(subscription);
      if (path.includes("/subscriptions/sub_synthetic_1/payments?"))
        return response({ data: [], hasMore: false });
      throw new Error("unexpected synthetic request");
    });

    expect(receipt).toEqual({
      status: "UNKNOWN",
      subscriptionId: "sub_synthetic_1",
      customerId: "cus_synthetic_1",
      payment: null,
    });
    const creation = calls.find((call) => call.method === "POST");
    expect(creation?.body).toMatchObject({
      customer: "cus_synthetic_1",
      billingType: "PIX",
      value: 49.9,
      nextDueDate: input.dueDate,
      cycle: "MONTHLY",
      externalReference: input.externalReference,
    });
    expect(calls.filter((call) => call.method === "POST")).toHaveLength(1);
  });

  it("reconciles the first charge by subscription, CPF, amount and due date", async () => {
    const calls: string[] = [];
    const receipt = await reconcileAsaasPatientSubscription(input, async (url) => {
      const path = String(url);
      calls.push(path);
      if (path.includes("/subscriptions?"))
        return response({ data: [subscription], hasMore: false });
      if (path.endsWith("/customers/cus_synthetic_1"))
        return response({ id: "cus_synthetic_1", cpfCnpj: input.customer.document });
      if (path.includes("/subscriptions/sub_synthetic_1/payments?"))
        return response({
          data: [
            {
              id: "pay_synthetic_1",
              subscription: "sub_synthetic_1",
              customer: "cus_synthetic_1",
              billingType: "PIX",
              value: 49.9,
              dueDate: input.dueDate,
              // The Asaas guide does not promise to copy the subscription
              // externalReference onto each generated payment.
              invoiceUrl: "https://www.asaas.com/i/pay_synthetic_1",
              status: "PENDING",
            },
          ],
          hasMore: false,
        });
      throw new Error("unexpected synthetic request");
    });

    expect(receipt).toEqual({
      status: "CREATED",
      subscriptionId: "sub_synthetic_1",
      customerId: "cus_synthetic_1",
      payment: {
        paymentId: "pay_synthetic_1",
        invoiceUrl: "https://www.asaas.com/i/pay_synthetic_1",
        amountCents: input.amountCents,
        dueDate: input.dueDate,
        externalReference: input.externalReference,
        customerId: "cus_synthetic_1",
        subscriptionId: "sub_synthetic_1",
      },
    });
    expect(calls.every((path) => !path.includes("/payments?externalReference="))).toBe(true);
  });

  it("uses a persisted subscription id even after nextDueDate advances", async () => {
    const calls: string[] = [];
    const receipt = await reconcileAsaasPatientSubscription(
      { ...input, subscriptionId: "sub_synthetic_1" },
      async (url) => {
        const path = String(url);
        calls.push(path);
        if (path.endsWith("/subscriptions/sub_synthetic_1"))
          return response({ ...subscription, nextDueDate: "2026-11-21" });
        if (path.endsWith("/customers/cus_synthetic_1"))
          return response({ id: "cus_synthetic_1", cpfCnpj: input.customer.document });
        if (path.includes("/subscriptions/sub_synthetic_1/payments?"))
          return response({ data: [], hasMore: false });
        throw new Error("unexpected synthetic request");
      },
    );
    expect(receipt).toMatchObject({ status: "UNKNOWN", subscriptionId: "sub_synthetic_1" });
    expect(calls[0]).toBe("https://api.asaas.com/v3/subscriptions/sub_synthetic_1");
    expect(calls.every((path) => !path.includes("/subscriptions?externalReference="))).toBe(true);
  });

  it("rejects ambiguous or mismatched subscription lookup before any POST", async () => {
    await expect(
      issueAsaasPatientSubscription(input, async () =>
        response({ data: [subscription, { ...subscription, id: "sub_duplicate" }] }),
      ),
    ).rejects.toThrow("ambiguous_lookup");

    await expect(
      issueAsaasPatientSubscription(input, async (url) => {
        if (String(url).includes("/subscriptions?"))
          return response({ data: [{ ...subscription, value: 1 }], hasMore: false });
        throw new Error("unexpected request");
      }),
    ).rejects.toThrow("subscription_mismatch");

    await expect(
      issueAsaasPatientSubscription(input, async (url) => {
        if (String(url).includes("/subscriptions?"))
          return response({ data: [{ ...subscription, status: "INACTIVE" }], hasMore: false });
        throw new Error("unexpected request");
      }),
    ).rejects.toThrow("subscription_mismatch");
  });

  it("fails closed on conflicting charge keys and unsafe invoice URLs", async () => {
    const issue = (payment: Record<string, unknown>) =>
      reconcileAsaasPatientSubscription(input, async (url) => {
        const path = String(url);
        if (path.includes("/subscriptions?"))
          return response({ data: [subscription], hasMore: false });
        if (path.endsWith("/customers/cus_synthetic_1"))
          return response({ id: "cus_synthetic_1", cpfCnpj: input.customer.document });
        if (path.includes("/subscriptions/sub_synthetic_1/payments?"))
          return response({ data: [payment], hasMore: false });
        throw new Error("unexpected synthetic request");
      });
    const valid = {
      id: "pay_synthetic_1",
      subscription: "sub_synthetic_1",
      customer: "cus_synthetic_1",
      billingType: "PIX",
      value: 49.9,
      dueDate: input.dueDate,
      externalReference: "wrong-reference",
      invoiceUrl: "https://www.asaas.com/i/pay_synthetic_1",
      status: "PENDING",
    };
    await expect(issue(valid)).rejects.toThrow("payment_reference_mismatch");
    await expect(
      issue({
        ...valid,
        externalReference: input.externalReference,
        invoiceUrl: "https://evil.invalid/invoice",
      }),
    ).rejects.toThrow("invoice_url_invalid");
    await expect(
      issue({
        ...valid,
        externalReference: input.externalReference,
        invoiceUrl: "https://www.asaas.com/i/pay_synthetic_1#unsafe-fragment",
      }),
    ).rejects.toThrow("invoice_url_invalid");
    await expect(
      issue({
        ...valid,
        externalReference: input.externalReference,
        invoiceUrl: "https://user:secret@www.asaas.com/i/pay_synthetic_1",
      }),
    ).rejects.toThrow("invoice_url_invalid");
    await expect(
      issue({
        ...valid,
        externalReference: input.externalReference,
        invoiceUrl: "https://www.asaas.com:8443/i/pay_synthetic_1",
      }),
    ).rejects.toThrow("invoice_url_invalid");
  });

  it("marks failures after subscription POST as uncertain and never exposes provider bodies", async () => {
    let thrown: unknown;
    try {
      await issueAsaasPatientSubscription(input, async (url, init) => {
        const path = String(url);
        if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
        if (path.includes("/customers?"))
          return response({ data: [{ id: "cus_synthetic_1", cpfCnpj: input.customer.document }] });
        if (init?.method === "POST" && path.endsWith("/subscriptions"))
          throw new Error("private provider response body");
        throw new Error("unexpected synthetic request");
      });
    } catch (error) {
      thrown = error;
    }
    expect(isAsaasPatientSubscriptionExternalEffectPossible(thrown)).toBe(true);
    expect(String(thrown)).not.toContain("private provider response body");
  });
});

function crc16(value: string) {
  let crc = 0xffff;
  for (let index = 0; index < value.length; index += 1) {
    crc ^= value.charCodeAt(index) << 8;
    for (let bit = 0; bit < 8; bit += 1)
      crc = crc & 0x8000 ? ((crc << 1) ^ 0x1021) & 0xffff : (crc << 1) & 0xffff;
  }
  return crc.toString(16).toUpperCase().padStart(4, "0");
}
const pixBody =
  "00020126580014br.gov.bcb.pix0136123e4567-e12b-12d1-a456-4266554400005204000053039865802BR5913Pessoa Sintet6009SAO PAULO62070503***6304";
const copyPaste = `${pixBody}${crc16(pixBody)}`;
const qrCodeBase64 = Buffer.concat([
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
  Buffer.alloc(120, 7),
]).toString("base64");

describe("Asaas payment PIX QR code", () => {
  it("reads the QR code and copia e cola of one payment with a GET", async () => {
    const calls: { url: string; method: string; token: unknown }[] = [];
    const pix = await readAsaasPaymentPixQrCode(
      { token: "synthetic-token", paymentId: "pay_synthetic_1" },
      async (url, init) => {
        calls.push({
          url: String(url),
          method: init?.method ?? "GET",
          token: (init?.headers as Record<string, string>).access_token,
        });
        return response({
          success: true,
          encodedImage: qrCodeBase64,
          payload: copyPaste,
          expirationDate: "2026-10-30 23:59:59",
        });
      },
    );
    expect(pix).toEqual({ qrCodeBase64, copyPaste, expiresAt: "2026-10-30T23:59:59-03:00" });
    expect(calls).toEqual([
      {
        url: "https://api.asaas.com/v3/payments/pay_synthetic_1/pixQrCode",
        method: "GET",
        token: "synthetic-token",
      },
    ]);
  });

  it.each([
    ["a wrong CRC", { encodedImage: qrCodeBase64, payload: `${pixBody}0000` }],
    ["a non-BR Code payload", { encodedImage: qrCodeBase64, payload: "x".repeat(80) }],
    ["an image that is not a PNG", { encodedImage: "R0lGOD".padEnd(160, "A"), payload: copyPaste }],
    ["success false", { success: false, encodedImage: qrCodeBase64, payload: copyPaste }],
  ])("refuses %s", async (_label, body) => {
    await expect(
      readAsaasPaymentPixQrCode({ token: "t", paymentId: "pay_1" }, async () => response(body)),
    ).rejects.toThrow("asaas_patient_subscription_pix_invalid");
  });

  it("refuses a malformed payment id before any request", async () => {
    let called = false;
    await expect(
      readAsaasPaymentPixQrCode({ token: "t", paymentId: "../customers" }, async () => {
        called = true;
        return response({});
      }),
    ).rejects.toThrow();
    expect(called).toBe(false);
  });

  it("keeps a missing or odd expiration as null and validates BR Codes", async () => {
    const pix = await readAsaasPaymentPixQrCode({ token: "t", paymentId: "pay_1" }, async () =>
      response({ encodedImage: qrCodeBase64, payload: copyPaste, expirationDate: "amanhã" }),
    );
    expect(pix.expiresAt).toBeNull();
    expect(isValidPixCopyPaste(copyPaste)).toBe(true);
    expect(isValidPixCopyPaste(`${copyPaste}\n`)).toBe(false);
  });
});

describe("Asaas patient subscription diagnostics", () => {
  it("keeps the HTTP status and the path without query or ids", async () => {
    let thrown: unknown;
    try {
      await issueAsaasPatientSubscription(input, async (url) => {
        const path = String(url);
        if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
        return response({ errors: [{ description: "private body" }] }, 401);
      });
    } catch (error) {
      thrown = error;
    }
    expect(thrown).toBeInstanceOf(AsaasPatientSubscriptionError);
    const error = thrown as AsaasPatientSubscriptionError;
    expect(error.code).toBe("unavailable");
    expect(error.externalEffectPossible).toBe(false);
    expect(error.diagnostic).toEqual({ httpStatus: 401, path: "/customers" });
    expect(JSON.stringify(error.diagnostic)).not.toContain(input.customer.document);
  });

  it("keeps the diagnostic when a failure follows a POST", async () => {
    let thrown: unknown;
    try {
      await issueAsaasPatientSubscription(input, async (url, init) => {
        const path = String(url);
        if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
        if (path.includes("/customers?"))
          return response({ data: [{ id: "cus_synthetic_1", cpfCnpj: input.customer.document }] });
        if (init?.method === "POST") return response(subscription);
        return response({}, 503);
      });
    } catch (error) {
      thrown = error;
    }
    const error = thrown as AsaasPatientSubscriptionError;
    expect(error.externalEffectPossible).toBe(true);
    expect(error.diagnostic).toEqual({ httpStatus: 503, path: "/subscriptions/:id/payments" });
  });

  it("normalizes provider paths", () => {
    expect(asaasDiagnosticPath("/customers?cpfCnpj=52998224725&limit=100")).toBe("/customers");
    expect(asaasDiagnosticPath("/payments/pay_123/pixQrCode")).toBe("/payments/:id/pixQrCode");
  });
});

describe("Asaas customer choice when the CPF repeats", () => {
  const doc = input.customer.document;
  const customer = (id: string, extra: Record<string, unknown> = {}) => ({
    id,
    cpfCnpj: doc,
    name: "Outra Pessoa",
    dateCreated: "2024-01-10",
    ...extra,
  });

  it("returns no customer for an empty list and the only one for a single match", () => {
    expect(selectAsaasPatientCustomer([], input)).toEqual({
      customerId: null,
      reason: "none",
      candidates: 0,
      deletedIgnored: 0,
    });
    expect(selectAsaasPatientCustomer([customer("cus_000000000001")], input)).toMatchObject({
      customerId: "cus_000000000001",
      reason: "single",
    });
  });

  it("ignores deleted customers", () => {
    expect(
      selectAsaasPatientCustomer(
        [
          customer("cus_000000000009", { deleted: true, name: "Pessoa Sintética" }),
          customer("cus_000000000001"),
        ],
        input,
      ),
    ).toEqual({
      customerId: "cus_000000000001",
      reason: "single",
      candidates: 1,
      deletedIgnored: 1,
    });
    expect(
      selectAsaasPatientCustomer([customer("cus_000000000009", { deleted: true })], input),
    ).toMatchObject({ customerId: null, reason: "none", deletedIgnored: 1 });
  });

  it("prefers the customer the EVA created, then the same normalized name", () => {
    expect(
      selectAsaasPatientCustomer(
        [
          customer("cus_000000000003", { name: "Pessoa Sintética", dateCreated: "2025-05-01" }),
          customer("cus_000000000002", { externalReference: "eva_patient_plan:old:1" }),
          customer("cus_000000000001", { externalReference: "legacy-crm-77" }),
        ],
        input,
      ),
    ).toMatchObject({ customerId: "cus_000000000002", reason: "eva_reference", candidates: 3 });
    expect(
      selectAsaasPatientCustomer(
        [
          customer("cus_000000000003", { dateCreated: "2025-05-01" }),
          customer("cus_000000000002", { name: "  PESSOA  sintetica " }),
        ],
        input,
      ),
    ).toMatchObject({ customerId: "cus_000000000002", reason: "same_name" });
  });

  it("falls back to the most recent when names diverge, breaking date ties by Asaas id", () => {
    expect(
      selectAsaasPatientCustomer(
        [
          customer("cus_000000000005", { dateCreated: "2023-02-01" }),
          customer("cus_000000000004", { name: "Terceira Pessoa", dateCreated: "2025-03-01" }),
        ],
        input,
      ),
    ).toMatchObject({ customerId: "cus_000000000004", reason: "most_recent" });
    expect(
      selectAsaasPatientCustomer(
        [customer("cus_000000000010"), customer("cus_000000000011")],
        input,
      ),
    ).toMatchObject({ customerId: "cus_000000000011", reason: "most_recent" });
  });

  it("fails closed when it cannot decide or a document diverges", () => {
    expect(() =>
      selectAsaasPatientCustomer([customer("legacy-a"), customer("legacy-b")], input),
    ).toThrow("ambiguous_customer");
    expect(() =>
      selectAsaasPatientCustomer(
        [customer("cus_000000000001"), customer("cus_000000000001")],
        input,
      ),
    ).toThrow("ambiguous_customer");
    expect(() =>
      selectAsaasPatientCustomer(
        [customer("cus_000000000001"), customer("cus_000000000002", { cpfCnpj: "11144477735" })],
        input,
      ),
    ).toThrow("customer_mismatch");
  });

  it("reuses the chosen customer without creating another and logs no personal data", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    const posts: { url: string; body: Record<string, unknown> }[] = [];
    try {
      const receipt = await issueAsaasPatientSubscription(input, async (url, init) => {
        const path = String(url);
        if (init?.method === "POST") {
          posts.push({ url: path, body: JSON.parse(String(init.body)) });
          if (path.endsWith("/subscriptions"))
            return response({ ...subscription, customer: "cus_000000000002" });
        }
        if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
        if (path.includes("/customers?"))
          return response({
            data: [
              customer("cus_000000000001", { dateCreated: "2025-09-01" }),
              customer("cus_000000000002", { name: "Pessoa Sintética" }),
              customer("cus_000000000003", { deleted: true, name: "Pessoa Sintética" }),
            ],
            hasMore: false,
          });
        if (path.includes("/subscriptions/sub_synthetic_1/payments?"))
          return response({ data: [], hasMore: false });
        throw new Error("unexpected synthetic request");
      });
      expect(receipt).toMatchObject({ status: "UNKNOWN", customerId: "cus_000000000002" });
      expect(posts.map(({ url }) => new URL(url).pathname.endsWith("/customers"))).toEqual([false]);
      expect(posts[0].body.customer).toBe("cus_000000000002");
      expect(log).toHaveBeenCalledTimes(1);
      const line = String(log.mock.calls[0][0]);
      expect(JSON.parse(line)).toEqual({
        event: "asaas_patient_customer_selected",
        customerId: "cus_000000000002",
        reason: "same_name",
        candidates: 2,
        deletedIgnored: 1,
      });
      expect(line).not.toContain(doc);
      expect(line).not.toContain("Pessoa");
    } finally {
      log.mockRestore();
    }
  });
});

describe("Asaas patient subscription: one customer per CPF and refused POSTs", () => {
  type Claim =
    | { status: "MAPPED"; customerId: string }
    | { status: "LEASED"; leaseToken: string }
    | { status: "BUSY" };
  const fakeLock = (claims: Claim[]) => {
    const calls = { claim: [] as (string | undefined)[], record: [] as [string, string | null][] };
    return {
      calls,
      lock: {
        claim: async (stale?: string) => {
          calls.claim.push(stale);
          const next = claims.shift();
          if (!next) throw new Error("unexpected claim");
          return next;
        },
        record: async (customerId: string, lease: string | null) => {
          calls.record.push([customerId, lease]);
        },
      },
    };
  };
  const happyProvider =
    (paths: string[], customers: unknown[] = []) =>
    async (url: string | URL | Request, init?: RequestInit) => {
      const path = String(url).replace(/^https:\/\/[^/]+\/v3/, "");
      paths.push(`${init?.method ?? "GET"} ${path.split("?")[0]}`);
      if (path.startsWith("/subscriptions?")) return response({ data: [], hasMore: false });
      if (path.startsWith("/customers?")) return response({ data: customers, hasMore: false });
      if (path === "/customers/cus_000000000001")
        return response({ id: "cus_000000000001", cpfCnpj: input.customer.document });
      if (path === "/customers/cus_000000000009")
        return response({
          id: "cus_000000000009",
          cpfCnpj: input.customer.document,
          deleted: true,
        });
      if (init?.method === "POST" && path === "/customers")
        return response({ id: "cus_000000000002", cpfCnpj: input.customer.document });
      if (init?.method === "POST" && path === "/subscriptions") {
        const body = JSON.parse(String(init.body));
        return response({ ...subscription, id: "sub_1", customer: body.customer });
      }
      if (path.startsWith("/subscriptions/sub_1/payments"))
        return response({ data: [], hasMore: false });
      throw new Error(`unexpected ${path}`);
    };

  it("treats a subscription POST that Asaas refused (400/422) as not sent", async () => {
    for (const status of [400, 422]) {
      let thrown: unknown;
      try {
        await issueAsaasPatientSubscription(input, async (url, init) => {
          const path = String(url);
          if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
          if (path.includes("/customers?"))
            return response({ data: [{ id: "cus_1", cpfCnpj: input.customer.document }] });
          if (init?.method === "POST") return response({ errors: [] }, status);
          throw new Error("unexpected");
        });
      } catch (error) {
        thrown = error;
      }
      expect((thrown as AsaasPatientSubscriptionError).code).toBe("rejected");
      expect(isAsaasPatientSubscriptionExternalEffectPossible(thrown)).toBe(false);
    }
  });

  it("a failed customer POST alone leaves no charge behind", async () => {
    let thrown: unknown;
    try {
      await issueAsaasPatientSubscription(input, async (url, init) => {
        const path = String(url);
        if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
        if (path.includes("/customers?")) return response({ data: [], hasMore: false });
        if (init?.method === "POST" && path.endsWith("/customers")) return response({}, 503);
        throw new Error("unexpected");
      });
    } catch (error) {
      thrown = error;
    }
    expect(isAsaasPatientSubscriptionExternalEffectPossible(thrown)).toBe(false);
  });

  it("reuses the mapped customer without searching or creating", async () => {
    const paths: string[] = [];
    const { lock, calls } = fakeLock([{ status: "MAPPED", customerId: "cus_000000000001" }]);
    const receipt = await issueAsaasPatientSubscription(input, happyProvider(paths), lock);
    expect(receipt.customerId).toBe("cus_000000000001");
    expect(paths).not.toContain("GET /customers");
    expect(paths).not.toContain("POST /customers");
    expect(calls.record).toEqual([]);
  });

  it("forgets a mapped customer deleted in Asaas and maps the one found", async () => {
    const paths: string[] = [];
    const { lock, calls } = fakeLock([
      { status: "MAPPED", customerId: "cus_000000000009" },
      { status: "LEASED", leaseToken: "lease-1" },
    ]);
    const receipt = await issueAsaasPatientSubscription(
      input,
      happyProvider(paths, [{ id: "cus_000000000001", cpfCnpj: input.customer.document }]),
      lock,
    );
    expect(calls.claim).toEqual([undefined, "cus_000000000009"]);
    expect(receipt.customerId).toBe("cus_000000000001");
    expect(calls.record).toEqual([["cus_000000000001", "lease-1"]]);
    expect(paths).not.toContain("POST /customers");
  });

  it("creates the customer once under the lease and records it", async () => {
    const paths: string[] = [];
    const { lock, calls } = fakeLock([{ status: "LEASED", leaseToken: "lease-2" }]);
    const receipt = await issueAsaasPatientSubscription(input, happyProvider(paths), lock);
    expect(receipt.customerId).toBe("cus_000000000002");
    expect(paths.filter((path) => path === "POST /customers")).toHaveLength(1);
    expect(calls.record).toEqual([["cus_000000000002", "lease-2"]]);
  });

  it("a parallel checkout of the same CPF waits instead of creating another customer", async () => {
    const paths: string[] = [];
    const { lock } = fakeLock([{ status: "BUSY" }]);
    let thrown: unknown;
    try {
      await issueAsaasPatientSubscription(input, happyProvider(paths), lock);
    } catch (error) {
      thrown = error;
    }
    expect((thrown as AsaasPatientSubscriptionError).code).toBe("customer_busy");
    expect(isAsaasPatientSubscriptionExternalEffectPossible(thrown)).toBe(false);
    expect(paths.some((path) => path.startsWith("POST"))).toBe(false);
  });
});

describe("Asaas patient subscription: first charge due today (Brasília)", () => {
  // Synthetic copy of the 2026-10-27 23:17 BRT checkout: Asaas generated the
  // first charge at once and answered the POST with nextDueDate one cycle ahead.
  const sameDay = { ...input, amountCents: 5990, dueDate: "2026-10-27" };
  const created = {
    ...subscription,
    value: 59.9,
    nextDueDate: "2026-11-27",
    externalReference: sameDay.externalReference,
  };
  const firstPayment = {
    id: "pay_synthetic_today",
    subscription: "sub_synthetic_1",
    customer: "cus_synthetic_1",
    billingType: "PIX",
    value: 59.9,
    dueDate: "2026-10-27",
    externalReference: sameDay.externalReference,
    invoiceUrl: "https://www.asaas.com/i/pay_synthetic_today",
    status: "PENDING",
  };
  const issue = (answer: Record<string, unknown>, payments: unknown[] = [firstPayment]) => {
    const posts: string[] = [];
    const run = issueAsaasPatientSubscription(sameDay, async (url, init) => {
      const path = String(url);
      if (init?.method === "POST") posts.push(path);
      if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
      if (path.includes("/customers?"))
        return response({
          data: [{ id: "cus_synthetic_1", cpfCnpj: sameDay.customer.document }],
          hasMore: false,
        });
      if (init?.method === "POST" && path.endsWith("/subscriptions")) return response(answer);
      if (path.includes("/subscriptions/sub_synthetic_1/payments?"))
        return response({ data: payments, hasMore: false });
      throw new Error("unexpected synthetic request");
    });
    return { run, posts };
  };

  it("accepts nextDueDate advanced one cycle and records the first charge of today", async () => {
    const { run, posts } = issue(created, [
      firstPayment,
      { ...firstPayment, id: "pay_synthetic_next", dueDate: "2026-11-27" },
    ]);
    await expect(run).resolves.toEqual({
      status: "CREATED",
      subscriptionId: "sub_synthetic_1",
      customerId: "cus_synthetic_1",
      payment: {
        paymentId: "pay_synthetic_today",
        invoiceUrl: "https://www.asaas.com/i/pay_synthetic_today",
        amountCents: 5990,
        dueDate: "2026-10-27",
        externalReference: sameDay.externalReference,
        customerId: "cus_synthetic_1",
        subscriptionId: "sub_synthetic_1",
      },
    });
    expect(posts).toHaveLength(1);
  });

  it("keeps the subscription id as UNKNOWN when the first charge is not listed yet", async () => {
    const { run } = issue(created, []);
    await expect(run).resolves.toMatchObject({
      status: "UNKNOWN",
      subscriptionId: "sub_synthetic_1",
      payment: null,
    });
  });

  it.each([
    ["another customer", { customer: "cus_other" }],
    ["another amount", { value: 49.9 }],
    ["another cycle", { cycle: "YEARLY" }],
    ["another billing type", { billingType: "BOLETO" }],
    ["another externalReference", { externalReference: "eva_sale:other" }],
    ["inactive", { status: "INACTIVE" }],
    ["two cycles ahead", { nextDueDate: "2026-12-27" }],
    ["one day ahead", { nextDueDate: "2026-10-28" }],
    ["earlier date", { nextDueDate: "2026-10-26" }],
    ["malformed date", { nextDueDate: "27/11/2026" }],
    ["missing date", { nextDueDate: undefined }],
  ])("still rejects %s (subscription_mismatch, effect possible)", async (_, patch) => {
    const { run } = issue({ ...created, ...patch });
    const error = await run.catch((thrown: unknown) => thrown);
    expect(error).toBeInstanceOf(AsaasPatientSubscriptionError);
    expect((error as AsaasPatientSubscriptionError).code).toBe("subscription_mismatch");
    expect(isAsaasPatientSubscriptionExternalEffectPossible(error)).toBe(true);
  });

  it("adds one calendar month, clamping month ends", () => {
    expect(addOneCalendarMonth("2026-10-27")).toBe("2026-11-27");
    expect(addOneCalendarMonth("2026-12-15")).toBe("2027-01-15");
    expect(addOneCalendarMonth("2027-01-31")).toBe("2027-02-28");
    expect(addOneCalendarMonth("2028-01-31")).toBe("2028-02-29");
    expect(addOneCalendarMonth("2026-03-31")).toBe("2026-04-30");
  });
});

describe("Asaas subscription of a door that only touches its own customers", () => {
  const paymentsOf = (status: string) => ({
    data: [
      {
        id: "pay_synthetic_1",
        subscription: "sub_synthetic_1",
        customer: "cus_synthetic_1",
        billingType: "PIX",
        value: 49.9,
        dueDate: input.dueDate,
        invoiceUrl: "https://www.asaas.com/i/pay_synthetic_1",
        status,
      },
    ],
    hasMore: false,
  });
  const reconcile = (
    status: string,
    options?: { unissuableIsUnknown?: boolean; overdueIsIssuable?: boolean },
  ) =>
    reconcileAsaasPatientSubscription(
      input,
      async (url) => {
        const path = String(url);
        if (path.includes("/subscriptions?"))
          return response({ data: [subscription], hasMore: false });
        if (path.endsWith("/customers/cus_synthetic_1"))
          return response({ id: "cus_synthetic_1", cpfCnpj: input.customer.document });
        return response(paymentsOf(status));
      },
      options,
    );

  it("after the due date the reconcile keeps the subscription id instead of failing forever", async () => {
    await expect(reconcile("OVERDUE", { unissuableIsUnknown: true })).resolves.toEqual({
      status: "UNKNOWN",
      subscriptionId: "sub_synthetic_1",
      customerId: "cus_synthetic_1",
      payment: null,
    });
  });

  it("the patient door keeps its refusal", async () => {
    await expect(reconcile("OVERDUE")).rejects.toMatchObject({ code: "payment_not_issuable" });
  });

  it("with the recovery option an overdue first charge is shown to the patient", async () => {
    await expect(
      reconcile("OVERDUE", { unissuableIsUnknown: true, overdueIsIssuable: true }),
    ).resolves.toMatchObject({
      status: "CREATED",
      subscriptionId: "sub_synthetic_1",
      payment: { invoiceUrl: "https://www.asaas.com/i/pay_synthetic_1" },
    });
  });

  it("the recovery option never turns a closed charge into an issuable one", async () => {
    await expect(reconcile("REFUNDED", { overdueIsIssuable: true })).rejects.toMatchObject({
      code: "payment_not_issuable",
    });
    await expect(
      reconcile("REFUNDED", { unissuableIsUnknown: true, overdueIsIssuable: true }),
    ).resolves.toMatchObject({
      status: "UNKNOWN",
      subscriptionId: "sub_synthetic_1",
      payment: null,
    });
  });

  const issue = async (customers: unknown[]) => {
    const calls: { path: string; method: string; body: unknown }[] = [];
    await issueAsaasPatientSubscription(
      input,
      async (url, init) => {
        const path = String(url);
        const method = init?.method ?? "GET";
        calls.push({ path, method, body: init?.body ? JSON.parse(String(init.body)) : null });
        if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
        if (path.includes("/customers?")) return response({ data: customers, hasMore: false });
        if (method === "POST" && path.endsWith("/customers"))
          return response({ id: "cus_synthetic_1", cpfCnpj: input.customer.document });
        if (method === "POST" && path.endsWith("/subscriptions")) return response(subscription);
        return response(paymentsOf("PENDING"));
      },
      null,
      { ownCustomersOnly: true },
    );
    return calls;
  };

  it("never reuses or renames a customer of another origin with the same document", async () => {
    const calls = await issue([
      {
        id: "cus_paciente",
        cpfCnpj: input.customer.document,
        name: "Paciente de Outra Origem",
        externalReference: "eva_patient_1",
      },
    ]);
    expect(calls.some(({ path }) => path.includes("cus_paciente"))).toBe(false);
    const posts = calls.filter(({ method }) => method === "POST");
    expect(posts.map(({ path }) => path.replace(/^.*\/v3/, ""))).toEqual([
      "/customers",
      "/subscriptions",
    ]);
    expect(posts[1].body).toMatchObject({ customer: "cus_synthetic_1" });
  });

  it("reuses the customer this same charge already created, without a rename", async () => {
    const calls = await issue([
      {
        id: "cus_synthetic_1",
        cpfCnpj: input.customer.document,
        name: "Outro Nome",
        externalReference: input.externalReference,
      },
    ]);
    const posts = calls.filter(({ method }) => method === "POST");
    expect(posts).toHaveLength(1);
    expect(posts[0].path).toMatch(/\/subscriptions$/);
  });
});
