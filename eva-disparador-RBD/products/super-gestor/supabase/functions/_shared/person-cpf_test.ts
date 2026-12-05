import { decryptJson, encryptJson, sha256 } from "./crypto.ts";
import {
  cpfIdentifierHash,
  cpfSecretsFrom,
  decryptCpf,
  protectCpf,
  revealPersonCpf,
} from "./person-cpf.ts";
import {
  cpfsFromText,
  decryptJson as scriptDecrypt,
  encryptJson as scriptEncrypt,
  pepperedCpfHash,
  planRehash,
  runRehash,
  secretsFrom,
} from "../../../scripts/luto-recalcular-resumo-cpf.mjs";

// Valores fictícios só para teste; nenhum é credencial ou dado real.
const SECRETS = { encryptionKey: "teste-chave-cifragem", pepper: "teste-pepper" };
const CPF = "52998224725";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

function assert(condition: unknown, message: string) {
  if (!condition) throw new Error(message);
}

async function rejects(fn: () => Promise<unknown>, message: string) {
  try {
    await fn();
  } catch {
    return;
  }
  throw new Error(message);
}

Deno.test("resumo do CPF é o mesmo da segunda via e da importação do Celomar", async () => {
  // public-payment-portal: sha256(`${pepper}:identifier:${identifier}`)
  // celomar-import: securityHash("identifier", document) = sha256(`${pepper}:identifier:${document}`)
  const portal = await sha256(`${SECRETS.pepper}:identifier:${CPF}`);
  assertEquals(await cpfIdentifierHash("529.982.247-25", SECRETS.pepper), portal);
  assert(portal !== (await sha256(CPF)), "resumo não pode ser o sha256 do CPF puro");
});

Deno.test("pepper: PUBLIC_PAYMENT_SECURITY_PEPPER e, na falta, a DATA_ENCRYPTION_KEY", () => {
  const env = (values: Record<string, string>) => ({ get: (name: string) => values[name] });
  assertEquals(
    cpfSecretsFrom(env({ DATA_ENCRYPTION_KEY: "k", PUBLIC_PAYMENT_SECURITY_PEPPER: "p" })),
    { encryptionKey: "k", pepper: "p" },
  );
  assertEquals(cpfSecretsFrom(env({ DATA_ENCRYPTION_KEY: "k" })), {
    encryptionKey: "k",
    pepper: "k",
  });
  let failed = false;
  try {
    cpfSecretsFrom(env({}));
  } catch {
    failed = true;
  }
  assert(failed, "sem chave precisa falhar");
});

Deno.test("cópia cifrada no formato que o Asaas já lê (identifier)", async () => {
  const protectedCpf = await protectCpf(CPF, SECRETS);
  assert(protectedCpf.cpfCiphertext.startsWith("v1."), "formato v1");
  assert(!protectedCpf.cpfCiphertext.includes(CPF), "CPF em claro na cópia cifrada");
  assertEquals(protectedCpf.cpfLast4, "4725");
  const decoded = await decryptJson(protectedCpf.cpfCiphertext, SECRETS.encryptionKey);
  assertEquals(decoded, { identifier: CPF, identifierType: "CPF" });
  assertEquals(await decryptCpf(protectedCpf.cpfCiphertext, SECRETS.encryptionKey), CPF);
  await rejects(
    () => decryptCpf(protectedCpf.cpfCiphertext, "outra-chave"),
    "chave errada não pode decifrar",
  );
});

Deno.test("revealPersonCpf chama a função restrita e decifra", async () => {
  const ciphertext = await encryptJson(
    { identifier: CPF, identifierType: "CPF" },
    SECRETS.encryptionKey,
  );
  const calls: Array<[string, Record<string, unknown>]> = [];
  const client = {
    rpc(name: string, args: Record<string, unknown>) {
      calls.push([name, args]);
      return Promise.resolve({ data: ciphertext, error: null });
    },
  };
  const cpf = await revealPersonCpf(
    client,
    {
      organizationId: "org-1",
      personId: "pessoa-1",
      purpose: "ASAAS_CUSTOMER",
      requestId: "req-1",
    },
    SECRETS.encryptionKey,
  );
  assertEquals(cpf, CPF);
  assertEquals(calls, [
    [
      "reveal_person_cpf_ciphertext",
      {
        target_organization_id: "org-1",
        target_person_id: "pessoa-1",
        purpose: "ASAAS_CUSTOMER",
        request_id: "req-1",
      },
    ],
  ]);
  await rejects(
    () =>
      revealPersonCpf(
        { rpc: () => Promise.resolve({ data: null, error: { message: "permission denied" } }) },
        { organizationId: "org-1", personId: "pessoa-1", purpose: "LSX_LIFE_ACTIVATION" },
        SECRETS.encryptionKey,
      ),
    "erro do banco precisa falhar",
  );
  await rejects(
    () =>
      revealPersonCpf(
        client,
        // deno-lint-ignore no-explicit-any
        { organizationId: "org-1", personId: "pessoa-1", purpose: "MARKETING" as any },
        SECRETS.encryptionKey,
      ),
    "finalidade fora da lista precisa falhar",
  );
});

Deno.test("script de recálculo usa a mesma cifra e o mesmo resumo das Edge Functions", async () => {
  assertEquals(
    await pepperedCpfHash(CPF, SECRETS.pepper),
    await cpfIdentifierHash(CPF, SECRETS.pepper),
  );
  const fromScript = await scriptEncrypt(
    { identifier: CPF, identifierType: "CPF" },
    SECRETS.encryptionKey,
  );
  assertEquals(await decryptCpf(fromScript, SECRETS.encryptionKey), CPF);
  const fromEdge = (await protectCpf(CPF, SECRETS)).cpfCiphertext;
  assertEquals(await scriptDecrypt(fromEdge, SECRETS.encryptionKey), {
    identifier: CPF,
    identifierType: "CPF",
  });
  assertEquals(secretsFrom({ DATA_ENCRYPTION_KEY: "k" }), { encryptionKey: "k", pepper: "k" });
});

Deno.test("script lê CPFs válidos de CSV e ignora o resto", () => {
  assertEquals(
    cpfsFromText(
      "nome;cpf\nMaria;529.982.247-25\nJoao;111.444.777-35\nErro;123.456.789-00\nMaria;52998224725",
    ),
    ["52998224725", "11144477735"],
  );
});

Deno.test("plano de recálculo: antigo, já certo, sem CPF e cifra estragada", async () => {
  const legacyCpf = "39053344705";
  const edgeCiphertext = (await protectCpf(CPF, SECRETS)).cpfCiphertext;
  const candidates = [
    // antigo: sha256 do CPF puro, sem cópia cifrada, CPF na lista
    { person_id: "p1", cpf_hash: await sha256(legacyCpf), cpf_last4: "4705", cpf_ciphertext: null },
    // já certo (cadastro novo)
    {
      person_id: "p2",
      cpf_hash: await cpfIdentifierHash(CPF, SECRETS.pepper),
      cpf_last4: "4725",
      cpf_ciphertext: edgeCiphertext,
    },
    // antigo sem CPF na lista
    {
      person_id: "p3",
      cpf_hash: await sha256("11144477735"),
      cpf_last4: "7735",
      cpf_ciphertext: null,
    },
    // cópia cifrada que não abre com esta chave
    { person_id: "p4", cpf_hash: "x", cpf_last4: "0000", cpf_ciphertext: "v1.aXY=.ZGFkb3M=" },
    // resumo antigo com cópia cifrada (importação antiga): só troca o resumo
    {
      person_id: "p5",
      cpf_hash: await sha256(CPF),
      cpf_last4: "4725",
      cpf_ciphertext: edgeCiphertext,
    },
  ];
  const plan = await planRehash({ candidates, cpfs: [legacyCpf], secrets: SECRETS });
  assertEquals(
    plan.map((item: { personId: string; status: string }) => [item.personId, item.status]),
    [
      ["p1", "ATUALIZAR"],
      ["p2", "OK"],
      ["p3", "PENDENTE_CPF"],
      ["p4", "ERRO_CIFRA"],
      ["p5", "ATUALIZAR"],
    ],
  );
  const p1 = plan[0];
  assertEquals(p1.newHash, await cpfIdentifierHash(legacyCpf, SECRETS.pepper));
  assertEquals(await decryptCpf(String(p1.newCiphertext), SECRETS.encryptionKey), legacyCpf);
  assertEquals(plan[4].newCiphertext, null, "não troca a cópia cifrada que já existe");
  assert(!JSON.stringify(plan).includes(legacyCpf), "o plano não pode levar o CPF em claro");
});

Deno.test(
  "runRehash simula sem gravar e, com --aplicar, grava e remonta a segunda via",
  async () => {
    const legacyCpf = "39053344705";
    const candidates = [
      {
        person_id: "p1",
        cpf_hash: await sha256(legacyCpf),
        cpf_last4: "4705",
        cpf_ciphertext: null,
      },
    ];
    const run = async (apply: boolean) => {
      const calls: string[] = [];
      const rpc = (name: string, _args: Record<string, unknown>) => {
        calls.push(name);
        if (name === "people_cpf_rehash_candidates") return Promise.resolve(candidates);
        if (name === "people_cpf_rehash_apply") return Promise.resolve({ status: "UPDATED" });
        return Promise.resolve({});
      };
      const results = await runRehash({
        rpc,
        organizationId: "org-1",
        cpfs: [legacyCpf],
        secrets: SECRETS,
        apply,
        requestId: "req-1",
      });
      return { calls, results };
    };
    const simulated = await run(false);
    assertEquals(simulated.calls, ["people_cpf_rehash_candidates"]);
    assertEquals(simulated.results, [{ personId: "p1", status: "ATUALIZAR" }]);
    const applied = await run(true);
    assertEquals(applied.calls, [
      "people_cpf_rehash_candidates",
      "people_cpf_rehash_apply",
      "rebuild_payment_portal_subjects",
    ]);
    assertEquals(applied.results, [{ personId: "p1", status: "UPDATED" }]);
  },
);
