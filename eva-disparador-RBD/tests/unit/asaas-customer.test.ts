import { describe, expect, it } from "vitest";
import {
  asaasCustomerLock,
  resolveAsaasCustomer,
  selectAsaasCustomer,
} from "../../supabase/functions/_shared/asaas-customer.ts";
import { AsaasClient } from "../../supabase/functions/_shared/gestor/asaas-client.ts";

const fail = (code: string): never => {
  throw new Error(code);
};
const wanted = {
  document: "52998224725",
  legalName: "Pessoa Sintética",
  externalReference: "eva_x",
};

describe("one Asaas customer per CPF/CNPJ", () => {
  it("compares the document without punctuation and keeps an alphanumeric CNPJ", () => {
    expect(
      selectAsaasCustomer([{ id: "cus_1", cpfCnpj: "529.982.247-25" }], wanted, fail).customerId,
    ).toBe("cus_1");
    expect(
      selectAsaasCustomer(
        [{ id: "cus_2", cpfCnpj: "12.ABC.345/01DE-35" }],
        { ...wanted, document: "12ABC34501DE35" },
        fail,
      ).customerId,
    ).toBe("cus_2");
    expect(() =>
      selectAsaasCustomer([{ id: "cus_3", cpfCnpj: "11111111111" }], wanted, fail),
    ).toThrow("customer_mismatch");
  });

  it("sends only hashes of the API key and the document to the database", async () => {
    const calls: [string, Record<string, unknown>][] = [];
    const lock = asaasCustomerLock(
      {
        rpc: async (name, parameters) => {
          calls.push([name, parameters]);
          return name === "eva_asaas_customer_claim"
            ? { data: { status: "LEASED", leaseToken: "lease-1" }, error: null }
            : { data: { status: "MAPPED", customerId: "cus_1" }, error: null };
        },
      },
      "$aact_secret_key",
      "529.982.247-25",
    );
    expect(await lock.claim()).toEqual({ status: "LEASED", leaseToken: "lease-1" });
    await lock.record("cus_1", "lease-1");
    const serialized = JSON.stringify(calls);
    expect(serialized).not.toContain("aact_secret_key");
    expect(serialized).not.toContain("52998224725");
    expect(calls[0][1].p_account_scope).toMatch(/^[0-9a-f]{64}$/);
    expect(calls[0][1].p_document_sha256).toBe(calls[1][1].p_document_sha256);
  });

  it("fails closed, with no provider write, when the lock is unavailable", async () => {
    const writes: string[] = [];
    await expect(
      resolveAsaasCustomer({
        wanted,
        fail,
        lock: asaasCustomerLock(
          { rpc: async () => ({ data: null, error: { message: "down" } }) },
          "k",
          wanted.document,
        ),
        search: async () => [],
        read: async () => ({}),
        create: async () => {
          writes.push("POST /customers");
          return { id: "cus_9", cpfCnpj: wanted.document };
        },
      }),
    ).rejects.toThrow("customer_lock_unavailable");
    expect(writes).toEqual([]);
  });

  it("GestorFlow picks one of the duplicates instead of the first in the list", async () => {
    const requests: string[] = [];
    const client = new AsaasClient(
      { apiKey: "$aact_test", environment: "SANDBOX" },
      async (url, init) => {
        requests.push(`${init?.method ?? "GET"} ${String(url).split("?")[0]}`);
        return new Response(
          JSON.stringify({
            data: [
              {
                id: "cus_000000000001",
                cpfCnpj: wanted.document,
                name: "Outra Pessoa",
                dateCreated: "2024-01-01",
              },
              { id: "cus_000000000002", cpfCnpj: wanted.document, deleted: true },
              {
                id: "cus_000000000003",
                cpfCnpj: wanted.document,
                name: "Pessoa Sintetica",
                dateCreated: "2023-01-01",
              },
            ],
            hasMore: false,
          }),
          { status: 200, headers: { "content-type": "application/json" } },
        );
      },
    );
    const customer = await client.findOrCreateCustomer({
      cpfCnpj: wanted.document,
      name: "Pessoa Sintética",
      externalReference: "gestor:customer:1",
    });
    expect(customer.id).toBe("cus_000000000003");
    expect(requests.every((request) => request.startsWith("GET"))).toBe(true);
  });
  it("turns Asaas notifications on for the SaaS flow, on new and reused customers", async () => {
    const posts: Array<[string, Record<string, unknown>]> = [];
    const client = (existing: Record<string, unknown>[]) =>
      new AsaasClient(
        { apiKey: "fixture-key", environment: "SANDBOX" },
        async (input: string | URL | Request, init?: RequestInit) => {
          const url = String(input);
          if (init?.method === "POST") {
            posts.push([url, JSON.parse(String(init.body)) as Record<string, unknown>]);
            return new Response(JSON.stringify({ id: "cus_000000000009" }), { status: 200 });
          }
          return new Response(JSON.stringify({ data: existing, hasMore: false }), { status: 200 });
        },
      );
    const input = {
      cpfCnpj: wanted.document,
      name: "Pessoa Sintética",
      externalReference: "gf-tenant:1",
      enableNotifications: true,
    };

    await client([]).findOrCreateCustomer(input);
    expect(posts[0]?.[1].notificationDisabled).toBe(false);

    posts.length = 0;
    await client([
      {
        id: "cus_000000000009",
        cpfCnpj: wanted.document,
        name: "Pessoa Sintética",
        notificationDisabled: true,
      },
    ]).findOrCreateCustomer(input);
    expect(posts).toHaveLength(1);
    expect(posts[0]?.[0]).toContain("/customers/cus_000000000009");
    expect(posts[0]?.[1]).toEqual({ notificationDisabled: false });
  });
  it("renames a reused customer once when the Asaas name differs, never the document", async () => {
    const renames: Array<[string, string]> = [];
    const io = {
      wanted,
      fail,
      search: async () => [
        { id: "cus_000000000007", cpfCnpj: wanted.document, name: "Nome Antigo" },
      ],
      read: async () => ({}),
      create: async () => {
        throw new Error("no create");
      },
      rename: async (customerId: string, name: string) => {
        renames.push([customerId, name]);
        return { id: customerId, name };
      },
    };
    const result = await resolveAsaasCustomer(io);
    expect(result).toMatchObject({ customerId: "cus_000000000007", created: false, renamed: true });
    expect(renames).toEqual([["cus_000000000007", "Pessoa Sintética"]]);
  });

  it("does not rename when the name already matches (accents and case ignored)", async () => {
    const renames: string[] = [];
    const result = await resolveAsaasCustomer({
      wanted,
      fail,
      search: async () => [
        { id: "cus_000000000008", cpfCnpj: wanted.document, name: "PESSOA SINTETICA" },
      ],
      read: async () => ({}),
      create: async () => ({}),
      rename: async (customerId: string) => {
        renames.push(customerId);
        return {};
      },
    });
    expect(result.renamed).toBe(false);
    expect(renames).toEqual([]);
  });

  it("a failed rename never blocks the charge", async () => {
    const result = await resolveAsaasCustomer({
      wanted,
      fail,
      search: async () => [
        { id: "cus_000000000009", cpfCnpj: wanted.document, name: "Nome Antigo" },
      ],
      read: async () => ({}),
      create: async () => ({}),
      rename: async () => {
        throw new Error("asaas down");
      },
    });
    expect(result).toMatchObject({ customerId: "cus_000000000009", renamed: false });
  });
});
