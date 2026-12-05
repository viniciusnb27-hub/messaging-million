import { createHmac } from "node:crypto";
import { describe, expect, it } from "vitest";
import { FakeMobiMedicalProvider } from "../src/fake-mobimedical.js";
import {
  EVA_LIVES_PATH,
  EvaLivesError,
  EvaTelemedicineLivesClient,
  EvaTelemedicineProvider,
  chunkLifeOperations,
  createTelemedicineProvider,
  enrollmentStatusFor,
  externalLifeIdFor,
  orderLifeOperations,
  resolveTelemedicineMode,
  signEvaLivesRequest,
  type EvaLifeOperation,
  type EvaTelemedicineConfig,
} from "../src/eva-telemedicine-provider.js";

// Tudo fictício: empresa, segredo, chave anon e CPF de teste.
const config: EvaTelemedicineConfig = {
  endpoint: `https://eva.exemplo.test${EVA_LIVES_PATH}`,
  secret: "v".repeat(40),
  anonKey: "anon-de-teste",
  tenantSlug: "luto-cruzeiro",
  organizationId: "00000000-0000-4000-8118-0000000000a1",
};

interface Captured {
  headers: Headers;
  body: Record<string, unknown>;
}

function fakeEva(reply: (body: Record<string, unknown>) => { status?: number; body: unknown }) {
  const calls: Captured[] = [];
  const fetchImpl = async (url: string, init: RequestInit) => {
    expect(url).toBe(config.endpoint);
    const headers = new Headers(init.headers);
    const rawBody = init.body as string;
    // Mesma conferência do receptor da EVA.
    const canonical = [
      "POST",
      EVA_LIVES_PATH,
      headers.get("x-yatta-timestamp"),
      headers.get("x-yatta-nonce"),
      rawBody,
    ].join("\n");
    expect(headers.get("x-yatta-signature")).toBe(
      createHmac("sha256", config.secret).update(canonical).digest("hex"),
    );
    const body = JSON.parse(rawBody) as Record<string, unknown>;
    calls.push({ headers, body });
    const answer = reply(body);
    return new Response(JSON.stringify(answer.body), { status: answer.status ?? 200 });
  };
  return { calls, fetchImpl };
}

function applied(body: Record<string, unknown>) {
  const lives = (body.lives ?? []) as Array<Record<string, unknown>>;
  return {
    body: {
      ok: true,
      operation: "APPLY",
      results: lives.map((life) => ({
        externalLifeId: life.external_life_id,
        result:
          life.action === "INACTIVATE"
            ? "INACTIVATED"
            : life.cpf
              ? "ACTIVATED"
              : "ACTIVATED_NO_CPF",
      })),
    },
  };
}

describe("vidas da telemedicina pela EVA", () => {
  it("id da vida estável, sem CPF nem nome", () => {
    expect(externalLifeIdFor("4f8f5c1e-0000-4000-8000-000000000001")).toBe(
      "sg-member:4f8f5c1e-0000-4000-8000-000000000001",
    );
  });

  it("ordem do contrato: inativa dependentes antes do titular e ativa o titular antes", () => {
    const operations: EvaLifeOperation[] = [
      {
        external_life_id: "dep-2",
        action: "ACTIVATE",
        role: "DEPENDENT",
        holder_external_life_id: "tit-2",
      },
      { external_life_id: "tit-1", action: "INACTIVATE" },
      { external_life_id: "tit-2", action: "ACTIVATE", role: "HOLDER", cpf: "11122233344" },
      { external_life_id: "dep-1", action: "INACTIVATE" },
    ];
    const ordered = orderLifeOperations(operations, new Map([["tit-1", "HOLDER"]]));
    expect(ordered.map((operation) => operation.external_life_id)).toEqual([
      "dep-1",
      "tit-1",
      "tit-2",
      "dep-2",
    ]);
  });

  it("lotes de 1 a 100 vidas", () => {
    const many = Array.from({ length: 230 }, (_, index) => ({
      external_life_id: `v-${index}`,
      action: "INACTIVATE" as const,
    }));
    expect(chunkLifeOperations(many).map((chunk) => chunk.length)).toEqual([100, 100, 30]);
  });

  it("status da tela da L7 a partir do resultado", () => {
    const activate: EvaLifeOperation = {
      external_life_id: "a",
      action: "ACTIVATE",
      role: "HOLDER",
    };
    const inactivate: EvaLifeOperation = { external_life_id: "a", action: "INACTIVATE" };
    expect(enrollmentStatusFor(activate, { externalLifeId: "a", result: "ACTIVATED" })).toBe(
      "ACTIVE",
    );
    expect(enrollmentStatusFor(activate, { externalLifeId: "a", result: "ACTIVATED_NO_CPF" })).toBe(
      "ACTIVE",
    );
    expect(
      enrollmentStatusFor(activate, { externalLifeId: "a", result: "REFUSED", code: "cpf_in_use" }),
    ).toBe("ERROR");
    expect(
      enrollmentStatusFor(inactivate, { externalLifeId: "a", result: "INACTIVATED" }, "SUSPENDED"),
    ).toBe("SUSPENDED");
    expect(
      enrollmentStatusFor(inactivate, {
        externalLifeId: "a",
        result: "REFUSED",
        code: "life_not_found",
      }),
    ).toBe("CANCELLED");
    expect(enrollmentStatusFor(activate, undefined)).toBe("ERROR");
  });

  it("assina POST, caminho, timestamp, nonce e corpo", () => {
    const signed = signEvaLivesRequest({
      secret: config.secret,
      rawBody: "{}",
      nowMs: 1_790_000_000_000,
      nonce: "6f1c2a3b-4d5e-4f60-8a7b-9c0d1e2f3a4b",
    });
    expect(signed.timestamp).toBe("1790000000");
    expect(signed.signature).toBe(
      createHmac("sha256", config.secret)
        .update(`POST\n${EVA_LIVES_PATH}\n1790000000\n6f1c2a3b-4d5e-4f60-8a7b-9c0d1e2f3a4b\n{}`)
        .digest("hex"),
    );
  });

  it("envia o lote assinado e preso à empresa, com cabeçalhos do contrato", async () => {
    const eva = fakeEva(applied);
    const client = new EvaTelemedicineLivesClient(config, { fetchImpl: eva.fetchImpl });
    const results = await client.apply(
      [
        {
          external_life_id: "dep",
          action: "ACTIVATE",
          role: "DEPENDENT",
          holder_external_life_id: "tit",
        },
        { external_life_id: "tit", action: "ACTIVATE", role: "HOLDER", cpf: "11122233344" },
      ],
      { requestId: "lives:teste:0001" },
    );
    expect(eva.calls).toHaveLength(1);
    const call = eva.calls[0];
    expect(call.body).toMatchObject({
      tenant_slug: "luto-cruzeiro",
      organization_id: config.organizationId,
      operation: "APPLY",
      request_id: "lives:teste:0001:0",
    });
    expect(
      (call.body.lives as Array<{ external_life_id: string }>).map((l) => l.external_life_id),
    ).toEqual(["tit", "dep"]);
    expect(call.headers.get("apikey")).toBe("anon-de-teste");
    expect(call.headers.get("authorization")).toBe("Bearer anon-de-teste");
    expect(call.headers.get("x-yatta-nonce")).toMatch(/^[0-9a-f-]{36}$/);
    expect(results.map((result) => result.result)).toEqual(["ACTIVATED", "ACTIVATED_NO_CPF"]);
  });

  it("erro da chamada inteira: diz se pode repetir", async () => {
    const closed = fakeEva(() => ({
      status: 409,
      body: { ok: false, code: "lives_closed", retryable: false, message: "Contrato fechado." },
    }));
    const client = new EvaTelemedicineLivesClient(config, { fetchImpl: closed.fetchImpl });
    const error = await client.status().catch((caught: unknown) => caught);
    expect(error).toBeInstanceOf(EvaLivesError);
    expect(error).toMatchObject({ code: "lives_closed", retryable: false, httpStatus: 409 });

    const down = fakeEva(() => ({
      status: 503,
      body: { ok: false, code: "lives_disabled", retryable: true },
    }));
    const downClient = new EvaTelemedicineLivesClient(config, { fetchImpl: down.fetchImpl });
    await expect(downClient.status()).rejects.toMatchObject({
      code: "lives_disabled",
      retryable: true,
    });
  });

  it("recusa configuração incompleta", () => {
    expect(() => new EvaTelemedicineLivesClient({ ...config, secret: "curto" })).toThrow();
    expect(
      () => new EvaTelemedicineLivesClient({ ...config, endpoint: "http://eva.exemplo.test" }),
    ).toThrow();
    expect(() => new EvaTelemedicineLivesClient({ ...config, organizationId: "x" })).toThrow();
    expect(() => new EvaTelemedicineLivesClient({ ...config, anonKey: "" })).toThrow();
  });

  it("provider: ativa titular com CPF e criança sem CPF; suspende e cancela", async () => {
    const eva = fakeEva(applied);
    const provider = new EvaTelemedicineProvider(config, { fetchImpl: eva.fetchImpl });
    const holder = await provider.provisionBeneficiary({
      idempotencyKey: "telemedicine:sub:tit",
      subscriptionId: "sub",
      personId: "tit",
      fullName: "Titular Exemplo",
      cpfToken: "11122233344",
      metadata: { subscriptionMemberId: "tit", role: "HOLDER" },
    });
    expect(holder).toEqual({ externalId: "sg-member:tit", status: "ACTIVE" });
    const child = await provider.provisionBeneficiary({
      idempotencyKey: "telemedicine:sub:dep",
      subscriptionId: "sub",
      personId: "dep",
      fullName: "Criança Exemplo",
      metadata: { subscriptionMemberId: "dep", holderExternalLifeId: "sg-member:tit" },
    });
    expect(child.status).toBe("ACTIVE");
    expect(eva.calls[1]?.body.lives).toEqual([
      {
        external_life_id: "sg-member:dep",
        action: "ACTIVATE",
        role: "DEPENDENT",
        holder_external_life_id: "sg-member:tit",
      },
    ]);
    expect((await provider.suspendBeneficiary("sg-member:dep")).status).toBe("SUSPENDED");
    expect((await provider.cancelBeneficiary("sg-member:tit")).status).toBe("CANCELLED");
    expect(await provider.resendFirstAccess()).toEqual({ delivered: false });
    await expect(provider.verifyWebhook()).rejects.toThrow();
  });

  it("modo: desligado usa o fornecedor de mentira; live usa a EVA", () => {
    expect(resolveTelemedicineMode({})).toBe("off");
    expect(resolveTelemedicineMode({ MOBIMEDICAL_MODE: "live" })).toBe("live");
    expect(resolveTelemedicineMode({ EVA_TELEMEDICINE_MODE: "live" })).toBe("live");
    expect(
      resolveTelemedicineMode({ EVA_TELEMEDICINE_MODE: "off", MOBIMEDICAL_MODE: "live" }),
    ).toBe("off");

    const company = { tenantSlug: config.tenantSlug, organizationId: config.organizationId };
    expect(createTelemedicineProvider({ MOBIMEDICAL_MODE: "fake" }, company)).toBeInstanceOf(
      FakeMobiMedicalProvider,
    );
    const live = createTelemedicineProvider(
      {
        EVA_TELEMEDICINE_MODE: "live",
        EVA_TELEMEDICINE_LIVES_ENDPOINT: config.endpoint,
        YATTA_SG_LIVES_HMAC_SECRET: config.secret,
        EVA_SUPABASE_ANON_KEY: config.anonKey,
      },
      company,
    );
    expect(live).toBeInstanceOf(EvaTelemedicineProvider);
    expect(live.providerName).toBe("EVA");
    expect(() => createTelemedicineProvider({ EVA_TELEMEDICINE_MODE: "live" }, company)).toThrow();
  });
});
