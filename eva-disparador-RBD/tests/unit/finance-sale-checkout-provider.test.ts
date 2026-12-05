import { describe, expect, it } from "vitest";
import {
  isAsaasCheckoutExternalEffectPossible,
  issueAsaasSaleCheckout,
} from "../../supabase/functions/_shared/finance-sale-checkout.ts";

const input = {
  token: "test",
  externalReference: "eva_sale:c:i",
  amountCents: 3990,
  dueDate: "2026-09-09",
  customer: { legalName: "Pessoa Teste", document: "12345678901", phone: "11999999999" },
};
const response = (body: unknown) => new Response(JSON.stringify(body), { status: 200 });

describe("Asaas checkout adapter", () => {
  it("uses an existing receipt without a second POST", async () => {
    const calls: string[] = [];
    const receipt = await issueAsaasSaleCheckout(input, async (url) => {
      const path = String(url);
      calls.push(path);
      if (path.includes("/payments?"))
        return response({
          data: [
            {
              id: "pay_1",
              customer: "cus_1",
              value: 39.9,
              currency: "BRL",
              externalReference: input.externalReference,
              invoiceUrl: "https://www.asaas.com/i/pay_1",
              status: "PENDING",
            },
          ],
          hasMore: false,
        });
      return response({ id: "cus_1", cpfCnpj: input.customer.document });
    });
    expect(receipt.paymentId).toBe("pay_1");
    expect(calls.filter((path) => path.endsWith("/payments")).length).toBe(0);
  });
  it("fails closed for ambiguous lookup or mismatched provider receipt", async () => {
    await expect(
      issueAsaasSaleCheckout(input, async () => response({ data: [{}, {}] })),
    ).rejects.toThrow("ambiguous_lookup");
    await expect(
      issueAsaasSaleCheckout(input, async (url) => {
        const path = String(url);
        if (path.includes("/payments?"))
          return response({
            data: [
              {
                id: "pay_1",
                customer: "cus_1",
                value: 1,
                currency: "BRL",
                externalReference: input.externalReference,
                invoiceUrl: "https://www.asaas.com/i/pay_1",
                status: "PENDING",
              },
            ],
          });
        return response({ id: "cus_1", cpfCnpj: input.customer.document });
      }),
    ).rejects.toThrow("receipt_mismatch");
  });
  it("cancels an oversized provider stream before buffering it", async () => {
    let cancelled = false;
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new Uint8Array(900_000));
        controller.enqueue(new Uint8Array(200_000));
      },
      cancel() {
        cancelled = true;
      },
    });
    await expect(issueAsaasSaleCheckout(input, async () => new Response(stream))).rejects.toThrow(
      "response_too_large",
    );
    expect(cancelled).toBe(true);
  });
  it("distinguishes retryable pre-POST failure from uncertain POST failure", async () => {
    let beforePost: unknown;
    try {
      await issueAsaasSaleCheckout(input, async () => {
        throw new Error("offline");
      });
    } catch (error) {
      beforePost = error;
    }
    expect(isAsaasCheckoutExternalEffectPossible(beforePost)).toBe(false);
    let afterPost: unknown;
    try {
      await issueAsaasSaleCheckout(input, async (url, init) => {
        if (String(url).includes("/payments?")) return response({ data: [] });
        if (String(url).includes("/customers?")) return response({ data: [] });
        if (init?.method === "POST" && String(url).endsWith("/customers"))
          return response({ id: "cus_1", cpfCnpj: input.customer.document });
        throw new Error("connection lost after POST");
      });
    } catch (error) {
      afterPost = error;
    }
    expect(isAsaasCheckoutExternalEffectPossible(afterPost)).toBe(true);
  });
  it("holds validation and body-read failures after the payment POST as uncertain", async () => {
    let malformedCustomer: unknown;
    try {
      await issueAsaasSaleCheckout(input, async (url, init) => {
        if (String(url).includes("/payments?")) return response({ data: [] });
        if (String(url).includes("/customers?")) return response({ data: [] });
        if (init?.method === "POST") return response({ id: "cus_1", cpfCnpj: "wrong" });
        throw new Error("unexpected");
      });
    } catch (error) {
      malformedCustomer = error;
    }
    // A customer POST alone creates no charge: the next attempt reuses or creates it.
    expect(isAsaasCheckoutExternalEffectPossible(malformedCustomer)).toBe(false);

    let brokenPaymentBody: unknown;
    try {
      await issueAsaasSaleCheckout(input, async (url, init) => {
        if (String(url).includes("/payments?")) return response({ data: [] });
        if (String(url).includes("/customers?"))
          return response({ data: [{ id: "cus_1", cpfCnpj: input.customer.document }] });
        if (init?.method === "POST") {
          const stream = new ReadableStream<Uint8Array>({
            pull(controller) {
              controller.error(new Error("body interrupted"));
            },
          });
          return new Response(stream);
        }
        throw new Error("unexpected");
      });
    } catch (error) {
      brokenPaymentBody = error;
    }
    expect(isAsaasCheckoutExternalEffectPossible(brokenPaymentBody)).toBe(true);
  });
  it("accepts decimal cents with harmless binary representation and restricts checkout hosts", async () => {
    const fortyNineNinety = { ...input, amountCents: 4990 };
    const receipt = await issueAsaasSaleCheckout(fortyNineNinety, async (url) => {
      if (String(url).includes("/payments?"))
        return response({
          data: [
            {
              id: "pay_49",
              customer: "cus_1",
              value: 49.9,
              currency: "BRL",
              externalReference: input.externalReference,
              invoiceUrl: "https://www.asaas.com/i/pay_49",
              status: "PENDING",
            },
          ],
        });
      return response({ id: "cus_1", cpfCnpj: input.customer.document });
    });
    expect(receipt.amountCents).toBe(4990);
    await expect(
      issueAsaasSaleCheckout(input, async (url) => {
        if (String(url).includes("/payments?"))
          return response({
            data: [
              {
                id: "pay_bad",
                customer: "cus_1",
                value: 39.9,
                currency: "BRL",
                externalReference: input.externalReference,
                invoiceUrl: "https://evil.asaas.com/i/pay_bad",
                status: "PENDING",
              },
            ],
          });
        return response({ id: "cus_1", cpfCnpj: input.customer.document });
      }),
    ).rejects.toThrow("checkout_url_invalid");
  });
  it("chooses one of the duplicate customers of a CPF instead of failing the sale", async () => {
    const posts: string[] = [];
    const receipt = await issueAsaasSaleCheckout(input, async (url, init) => {
      const path = String(url);
      if (init?.method === "POST") {
        posts.push(path);
        const body = JSON.parse(String(init.body));
        return response({
          id: "pay_1",
          customer: body.customer,
          status: "PENDING",
          value: input.amountCents / 100,
          externalReference: input.externalReference,
          billingType: "PIX",
          dueDate: input.dueDate,
          invoiceUrl: "https://www.asaas.com/i/pay_1",
        });
      }
      if (path.includes("/payments?")) return response({ data: [] });
      if (path.includes("/customers?"))
        return response({
          data: [
            { id: "cus_000000000001", cpfCnpj: input.customer.document, deleted: true },
            { id: "cus_000000000002", cpfCnpj: input.customer.document, dateCreated: "2025-01-01" },
            { id: "cus_000000000003", cpfCnpj: input.customer.document, dateCreated: "2026-01-01" },
          ],
          hasMore: false,
        });
      throw new Error("unexpected");
    });
    expect(receipt.customerId).toBe("cus_000000000003");
    expect(posts.every((path) => path.endsWith("/payments"))).toBe(true);
  });
  it("a payment POST that Asaas refused (400/404/422) is not an uncertain charge", async () => {
    let refused: unknown;
    try {
      await issueAsaasSaleCheckout(input, async (url, init) => {
        if (String(url).includes("/payments?")) return response({ data: [] });
        if (String(url).includes("/customers?"))
          return response({ data: [{ id: "cus_1", cpfCnpj: input.customer.document }] });
        if (init?.method === "POST")
          return new Response(JSON.stringify({ errors: [] }), { status: 400 });
        throw new Error("unexpected");
      });
    } catch (error) {
      refused = error;
    }
    expect(String(refused)).toContain("asaas_checkout_rejected");
    expect(isAsaasCheckoutExternalEffectPossible(refused)).toBe(false);
  });
});
