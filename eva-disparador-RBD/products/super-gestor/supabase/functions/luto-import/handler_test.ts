import { decryptJson, sha256 } from "../_shared/crypto.ts";
import {
  createLutoImportHandler,
  describeDatabaseError,
  InvalidInput,
  prepareFamily,
  todayInSaoPaulo,
} from "./handler.ts";

// Valores fictícios só para teste; nenhum é credencial, CPF ou dado real.
const ENV = {
  DATA_ENCRYPTION_KEY: "teste-chave-cifragem",
  PUBLIC_PAYMENT_SECURITY_PEPPER: "teste-pepper",
};
const SECRETS = {
  encryptionKey: ENV.DATA_ENCRYPTION_KEY,
  pepper: ENV.PUBLIC_PAYMENT_SECURITY_PEPPER,
};
const ORG = "00000000-0000-4000-8000-0000000000a1";
const USER = "00000000-0000-4000-8000-0000000000c1";
const JOB = "00000000-0000-4000-8000-0000000000f9";
const TODAY = "2026-10-18";
const HOLDER_CPF = "52998224725";
const DEPENDENT_CPF = "11144477735";

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

function family(overrides: Record<string, unknown> = {}) {
  return {
    familyCode: "FAM-001",
    sourceLine: 2,
    holder: {
      name: "Ana Paula Exemplo",
      cpf: "529.982.247-25",
      birthDate: "1968-03-12",
      phone: "(41) 90000-0001",
      email: "Ana.Exemplo@Example.com",
    },
    address: {
      street: "Rua das Flores Exemplo",
      number: "120",
      city: "Cidade Exemplo",
      state: "pr",
      postalCode: "83005-000",
    },
    dependents: [
      {
        name: "Marcos Exemplo",
        cpf: "111.444.777-35",
        birthDate: "1966-08-20",
        relationship: "conjuge",
        funeralCovered: true,
        telemedicineCovered: true,
      },
      {
        name: "Julia Exemplo",
        birthDate: "2015-02-14",
        relationship: "FILHA",
        funeralCovered: true,
      },
    ],
    contracts: [
      {
        number: "CT-0001",
        status: "ATIVO",
        adhesionDate: "2023-01-10",
        dueDay: 10,
        plan: { code: "PLANO-EX-2", name: "Plano Exemplo", monthlyCents: 2000, graceDays: 90 },
        seller: { code: "ven-001", name: "Vendedora Exemplo Um", active: true },
        installments: [
          {
            competence: "2026-09",
            dueDate: "2026-09-10",
            amountCents: 2000,
            paidCents: 2000,
            paidAt: "2026-09-10",
          },
          { competence: "2026-10", dueDate: "2026-10-10", amountCents: 2000, paidCents: 0 },
        ],
      },
    ],
    ...overrides,
  };
}

function setup(
  rpcResult: { data: unknown; error: unknown } = { data: { status: "STAGED" }, error: null },
) {
  const calls: Array<{ name: string; input: Record<string, unknown> }> = [];
  const handler = createLutoImportHandler({
    env: { get: (name: string) => ENV[name as keyof typeof ENV] },
    today: () => TODAY,
    authenticate: () => Promise.resolve({ userId: USER }),
    resolveOrganization: (slug: string) =>
      slug === "luto-teste"
        ? Promise.resolve(ORG)
        : Promise.reject(
            new InvalidInput("A carteira de planos não está habilitada para esta empresa.", 403),
          ),
    rpc: (name: string, input: Record<string, unknown>) => {
      calls.push({ name, input });
      return Promise.resolve(rpcResult);
    },
  });
  const post = (body: Record<string, unknown>) =>
    handler(
      new Request("http://localhost/luto-import", {
        method: "POST",
        headers: { authorization: "Bearer teste", "content-type": "application/json" },
        body: JSON.stringify(body),
      }),
    );
  return { calls, post };
}

const SHA = "a".repeat(64);

Deno.test("CPF vira resumo com pepper e cópia cifrada; nada aberto", async () => {
  const prepared = await prepareFamily(family(), SECRETS, TODAY);
  const holder = prepared.holder as Record<string, unknown>;
  assertEquals(
    holder.cpfHash,
    await sha256(`teste-pepper:identifier:${HOLDER_CPF}`),
    "resumo do titular",
  );
  assertEquals(holder.cpfLast4, "4725", "últimos 4");
  const decoded = await decryptJson(String(holder.cpfCiphertext), ENV.DATA_ENCRYPTION_KEY);
  assertEquals(decoded.identifier, HOLDER_CPF, "cópia cifrada decifra para o CPF");
  const json = JSON.stringify(prepared);
  assert(
    !json.includes(HOLDER_CPF) && !json.includes("529.982"),
    "CPF do titular aberto no payload",
  );
  assert(
    !json.includes(DEPENDENT_CPF) && !json.includes("111.444"),
    "CPF do dependente aberto no payload",
  );
  assert(
    !json.includes("90000-0001") && !json.includes("41900000001"),
    "telefone aberto no payload",
  );
  assert(!json.includes("ana.exemplo@example.com"), "e-mail aberto no payload");
  const dependents = prepared.dependents as Array<Record<string, unknown>>;
  assertEquals(dependents[0]?.relationship, "CONJUGE", "parentesco normalizado");
  assertEquals(dependents[1]?.cpfHash, undefined, "criança sem CPF");
  const contract = (prepared.contracts as Array<Record<string, unknown>>)[0]!;
  assertEquals(contract.monthlyCents, 2000, "valor mensal do plano quando o contrato não tem");
  assertEquals((contract.seller as Record<string, unknown>).code, "VEN-001", "código do vendedor");
  assertEquals((prepared.address as Record<string, unknown>).state, "PR", "UF");
});

Deno.test("reenviar a mesma família dá o mesmo resultado, fora as cópias cifradas", async () => {
  const strip = (value: unknown): unknown =>
    Array.isArray(value)
      ? value.map(strip)
      : value && typeof value === "object"
        ? Object.fromEntries(
            Object.entries(value as Record<string, unknown>)
              .filter(([key]) => !key.endsWith("Ciphertext"))
              .map(([key, item]) => [key, strip(item)]),
          )
        : value;
  const first = await prepareFamily(family(), SECRETS, TODAY);
  const second = await prepareFamily(family(), SECRETS, TODAY);
  assertEquals(strip(first), strip(second), "impressão digital estável");
  assert(
    (first.holder as Record<string, unknown>).cpfCiphertext !==
      (second.holder as Record<string, unknown>).cpfCiphertext,
    "cópia cifrada usa IV novo",
  );
});

Deno.test("CPF inválido é recusado sem repetir o número", async () => {
  const invalid = family({ holder: { name: "Ana Paula Exemplo", cpf: "529.982.247-26" } });
  try {
    await prepareFamily(invalid, SECRETS, TODAY);
    throw new Error("deveria recusar");
  } catch (error) {
    assert(error instanceof InvalidInput, "erro de dado");
    assert(!error.message.includes("529"), "mensagem não repete o CPF");
    assertEquals(error.message, "Família FAM-001: CPF do titular inválido.");
  }
});

Deno.test("multa acima de 2% e pagamento no futuro são recusados", async () => {
  const base = family();
  const contract = (base.contracts as Array<Record<string, unknown>>)[0]!;
  for (const [patch, expected] of [
    [{ lateFeeBasisPoints: 250 }, "multa acima de 2%"],
    [
      {
        installments: [
          {
            competence: "2026-10",
            dueDate: "2026-10-10",
            amountCents: 2000,
            paidCents: 2000,
            paidAt: "2026-12-01",
          },
        ],
      },
      "pagamento no futuro",
    ],
  ] as const) {
    try {
      await prepareFamily(family({ contracts: [{ ...contract, ...patch }] }), SECRETS, TODAY);
      throw new Error("deveria recusar");
    } catch (error) {
      assert(
        error instanceof InvalidInput && error.message.includes(expected),
        `recusa: ${expected}`,
      );
    }
  }
});

Deno.test("preparar chama o comando com o usuário do JWT e sem CPF aberto", async () => {
  const { calls, post } = setup();
  const response = await post({
    action: "stage",
    tenantSlug: "luto-teste",
    fileSha256: SHA,
    families: [family()],
    // Campos do navegador que nunca passam:
    actorProfileId: "00000000-0000-4000-8000-000000000666",
    organizationId: "00000000-0000-4000-8000-000000000777",
  });
  assertEquals(response.status, 200, "status");
  assertEquals(calls.length, 1, "uma chamada");
  assertEquals(calls[0]?.name, "command_stage_luto_portfolio_import", "comando");
  assertEquals(calls[0]?.input.actorProfileId, USER, "ator vem do JWT");
  assertEquals(calls[0]?.input.organizationId, ORG, "empresa vem do tenant");
  const sent = JSON.stringify(calls[0]?.input);
  assert(
    !sent.includes(HOLDER_CPF) && !sent.includes(DEPENDENT_CPF),
    "CPF aberto foi para o banco",
  );
});

Deno.test("empresa sem planos (veículos) é recusada antes do banco", async () => {
  const { calls, post } = setup();
  const response = await post({
    action: "stage",
    tenantSlug: "celomar",
    fileSha256: SHA,
    families: [family()],
  });
  assertEquals(response.status, 403, "status");
  assertEquals(calls.length, 0, "nenhuma chamada ao banco");
});

Deno.test("aprovar manda as opções de cobrança desligadas por padrão", async () => {
  const { calls, post } = setup({ data: { status: "APPROVED" }, error: null });
  const response = await post({
    action: "approve",
    tenantSlug: "luto-teste",
    importJobId: JOB,
    expectedFamilies: 3,
  });
  assertEquals(response.status, 200, "status");
  assertEquals(calls[0]?.name, "command_approve_luto_portfolio_import", "comando");
  assertEquals(
    calls[0]?.input.options,
    { createFutureBilling: false, releaseOpenInstallments: false },
    "opções desligadas",
  );
});

Deno.test("desfazer pede motivo; ações e lotes inválidos são recusados", async () => {
  const { calls, post } = setup();
  assertEquals(
    (await post({ action: "rollback", tenantSlug: "luto-teste", importJobId: JOB })).status,
    422,
    "sem motivo",
  );
  assertEquals(
    (await post({ action: "apagar", tenantSlug: "luto-teste" })).status,
    400,
    "ação inválida",
  );
  assertEquals(
    (await post({ action: "commit", tenantSlug: "luto-teste", importJobId: "x" })).status,
    422,
    "lote inválido",
  );
  assertEquals(
    (await post({ action: "stage", tenantSlug: "luto-teste", fileSha256: SHA, families: [] }))
      .status,
    422,
    "sem famílias",
  );
  assertEquals(calls.length, 0, "nada chegou ao banco");
});

Deno.test("erros do banco: só a mensagem do comando passa", async () => {
  assertEquals(
    describeDatabaseError({
      code: "23505",
      message: "Lote parado na família FAM-001: x Nada foi gravado.",
    }),
    { status: 409, message: "Lote parado na família FAM-001: x Nada foi gravado." },
  );
  assertEquals(
    describeDatabaseError({
      code: "23505",
      message: 'duplicate key value violates unique constraint "people_cpf_hash_unique"',
    }),
    { status: 409, message: "Dados em conflito com o que já está gravado. Nada foi alterado." },
  );
  assertEquals(describeDatabaseError({ code: "XX000", message: "detalhe interno" }), {
    status: 500,
    message: "Não foi possível processar a importação.",
  });
  const { post } = setup({
    data: null,
    error: {
      code: "42501",
      message: "Só um administrador da empresa pode aprovar, gravar ou desfazer a carteira.",
    },
  });
  const response = await post({ action: "commit", tenantSlug: "luto-teste", importJobId: JOB });
  assertEquals(response.status, 403, "sem permissão");
});

Deno.test("data de hoje em São Paulo", () => {
  assertEquals(
    todayInSaoPaulo(new Date("2026-10-18T02:30:00.000Z")),
    "2026-10-17",
    "antes da meia-noite local",
  );
});
