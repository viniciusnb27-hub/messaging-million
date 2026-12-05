import {
  decoyVerificationMessage,
  demoOtpAllowed,
  isUuid,
  lookupAcceptedBody,
  lookupLimits,
} from "./portal-security.ts";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

Deno.test("L21: código de acesso só volta em local/test/development com a flag", () => {
  for (const env of ["local", "test", "development", "TEST", " development "]) {
    assertEquals(demoOtpAllowed(env, "true"), true, env);
  }
  for (const env of [undefined, "", "staging", "pilot", "production", "prod", "homologacao"]) {
    assertEquals(demoOtpAllowed(env, "true"), false, String(env));
  }
  for (const flag of [undefined, "", "false", "1", "sim", "yes"]) {
    assertEquals(demoOtpAllowed("development", flag), false, String(flag));
  }
});

Deno.test("L21: resposta da busca tem a mesma forma com ou sem cliente", () => {
  const expiresAt = "2026-10-18T12:10:00.000Z";
  const withCustomer = lookupAcceptedBody({
    challengeId: "6a1d9c3e-8b2f-4e7a-a1c5-3d9e7f0b2a4c",
    expiresAt,
  });
  const withoutCustomer = lookupAcceptedBody({
    challengeId: "0b8f2f6e-5c7a-4c1e-9d3a-2f1e0a9b8c7d",
    expiresAt,
  });
  assertEquals(Object.keys(withCustomer), Object.keys(withoutCustomer));
  assertEquals({ ...withCustomer, challengeId: "x" }, { ...withoutCustomer, challengeId: "x" });
  assertEquals("destinationMasked" in withCustomer, false, "contato mascarado revela o cliente");
  assertEquals("demoOtp" in withCustomer, false);
  assertEquals(
    lookupAcceptedBody({ challengeId: "c", expiresAt, demoOtp: "123456" }).demoOtp,
    "123456",
  );
});

Deno.test("L21: limites de busca com padrões seguros", () => {
  assertEquals(lookupLimits(undefined), { perIp: 10, perIdentifier: 5, windowMinutes: 15 });
  assertEquals(lookupLimits({ perIp: 0, perIdentifier: 999, windowMinutes: "abc" }), {
    perIp: 1,
    perIdentifier: 50,
    windowMinutes: 15,
  });
  assertEquals(lookupLimits({ perIp: 20, perIdentifier: 3, windowMinutes: 60 }), {
    perIp: 20,
    perIdentifier: 3,
    windowMinutes: 60,
  });
});

Deno.test("L21: isca responde com as mesmas mensagens do desafio real", () => {
  assertEquals(decoyVerificationMessage("INVALID"), "Código inválido.");
  assertEquals(decoyVerificationMessage("NOT_FOUND"), "Código inválido.");
  assertEquals(decoyVerificationMessage("BLOCKED"), "Acesso bloqueado por excesso de tentativas.");
  assertEquals(decoyVerificationMessage("EXPIRED"), "Código expirado.");
  assertEquals(isUuid("6a1d9c3e-8b2f-4e7a-a1c5-3d9e7f0b2a4c"), true);
  assertEquals(isUuid("mock-challenge"), false);
});
