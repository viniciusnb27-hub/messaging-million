import { decryptJson, sha256 } from "../_shared/crypto.ts";
import { createManualCustomerHandler } from "./handler.ts";

// Valores fictícios só para teste; nenhum é credencial ou dado real.
const ENV = {
  DATA_ENCRYPTION_KEY: "teste-chave-cifragem",
  PUBLIC_PAYMENT_SECURITY_PEPPER: "teste-pepper",
};

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

function assert(condition: unknown, message: string) {
  if (!condition) throw new Error(message);
}

const VALID = {
  organizationId: "00000000-0000-4000-8000-000000000999",
  sellerId: "00000000-0000-4000-8000-000000000561",
  customerOrigin: "NEW_ACQUISITION",
  titular: {
    fullName: "Maria Ficticia da Silva",
    cpf: "529.982.247-25",
    // Vindo do navegador: precisa ser ignorado.
    cpfHash: "hash-falso-do-navegador",
    cpfCiphertext: "v1.falso.falso",
    contacts: [{ kind: "WHATSAPP", value: "(41) 99999-0000", isPrimary: true }],
  },
  dependents: [
    { fullName: "Joao Ficticio", cpf: "111.444.777-35", relationship: "FILHO" },
    { fullName: "Ana Ficticia", relationship: "CONJUGE", cpfHash: "falso" },
  ],
};

function setup(env: Record<string, string> = ENV) {
  const sent: Array<Record<string, unknown>> = [];
  const handler = createManualCustomerHandler({
    env: { get: (name) => env[name] },
    createFamily(_request, payload) {
      sent.push(payload);
      return Promise.resolve({ customerAccountId: "conta-1" });
    },
  });
  const call = (body: unknown) =>
    handler(
      new Request("https://exemplo.test/functions/v1/manual-customer", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(body),
      }),
    );
  return { call, sent };
}

Deno.test("cadastro manda o resumo com segredo e a cópia cifrada do CPF", async () => {
  const { call, sent } = setup();
  const response = await call(VALID);
  assertEquals(response.status, 201);
  const titular = sent[0].titular as Record<string, unknown>;
  // Mesmo cálculo da public-payment-portal: a segunda via encontra a família.
  assertEquals(titular.cpfHash, await sha256(`teste-pepper:identifier:52998224725`));
  assert(titular.cpfHash !== (await sha256("52998224725")), "resumo sem segredo");
  assertEquals(titular.cpf, "52998224725");
  assertEquals(await decryptJson(String(titular.cpfCiphertext), ENV.DATA_ENCRYPTION_KEY), {
    identifier: "52998224725",
    identifierType: "CPF",
  });
  const contacts = titular.contacts as Array<Record<string, unknown>>;
  assertEquals(contacts[0].kind, "WHATSAPP");
  assert(String(contacts[0].valueCiphertext).startsWith("v1."), "contato cifrado");
});

Deno.test("dependente com CPF ganha resumo e cópia cifrada; sem CPF fica sem", async () => {
  const { call, sent } = setup();
  await call(VALID);
  const [withCpf, withoutCpf] = sent[0].dependents as Array<Record<string, unknown>>;
  assertEquals(withCpf.cpfHash, await sha256(`teste-pepper:identifier:11144477735`));
  assertEquals(
    (await decryptJson(String(withCpf.cpfCiphertext), ENV.DATA_ENCRYPTION_KEY)).identifier,
    "11144477735",
  );
  assertEquals(withoutCpf, { fullName: "Ana Ficticia", relationship: "CONJUGE" });
});

Deno.test(
  "sem PUBLIC_PAYMENT_SECURITY_PEPPER usa a DATA_ENCRYPTION_KEY, como a segunda via",
  async () => {
    const { call, sent } = setup({ DATA_ENCRYPTION_KEY: "teste-chave-cifragem" });
    await call(VALID);
    const titular = sent[0].titular as Record<string, unknown>;
    assertEquals(titular.cpfHash, await sha256(`teste-chave-cifragem:identifier:52998224725`));
  },
);

Deno.test("CPF inválido do titular ou do dependente volta 422 sem chamar o banco", async () => {
  const { call, sent } = setup();
  const badTitular = await call({ ...VALID, titular: { ...VALID.titular, cpf: "123.456.789-00" } });
  assertEquals(badTitular.status, 422);
  const badDependent = await call({
    ...VALID,
    dependents: [{ fullName: "Joao Ficticio", cpf: "111.111.111-11" }],
  });
  assertEquals(badDependent.status, 422);
  assertEquals(sent.length, 0);
});

Deno.test("sem chave de criptografia não grava", async () => {
  const { call, sent } = setup({});
  const response = await call(VALID);
  assert(response.status >= 400, "precisa falhar");
  assertEquals(sent.length, 0);
});
