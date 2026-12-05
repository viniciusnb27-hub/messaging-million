import {
  acceptRedirectUrl,
  buildRpcCall,
  emailField,
  inviteResult,
  isExistingUserError,
  isStaffAction,
  mapDatabaseError,
  resolveRedirectUrl,
  roleCodeField,
  StaffAccessError,
  tenantSlugField,
} from "./logic.ts";

const MEMBERSHIP = "00000000-0000-4000-8000-0000000000a1";

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

function assertEquals(actual: unknown, expected: unknown, label = "valor") {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${label}: esperado ${e}, recebido ${a}.`);
}

function assertStaffError(run: () => unknown, status: number) {
  try {
    run();
  } catch (error) {
    assert(error instanceof StaffAccessError, `erro inesperado: ${String(error)}`);
    assertEquals(error.status, status, "status");
    return;
  }
  throw new Error("deveria ter lançado StaffAccessError");
}

Deno.test("aceita só as ações conhecidas", () => {
  assert(isStaffAction("invite"), "invite");
  assert(isStaffAction("suspend"), "suspend");
  assert(!isStaffAction("delete"), "delete não existe");
  assert(!isStaffAction(undefined), "vazio");
});

Deno.test("valida e normaliza e-mail, papel e empresa", () => {
  assertEquals(emailField({ email: "  Pessoa@Exemplo.Test " }), "pessoa@exemplo.test");
  assertStaffError(() => emailField({ email: "sem-arroba" }), 422);
  assertEquals(roleCodeField({ roleCode: "seller" }), "SELLER");
  assertStaffError(() => roleCodeField({ roleCode: "drop table" }), 422);
  assertEquals(tenantSlugField({ tenantSlug: "luto-cruzeiro" }), "luto-cruzeiro");
  assertStaffError(() => tenantSlugField({}), 422);
});

Deno.test("monta a chamada de cada ação com a empresa da tela", () => {
  assertEquals(buildRpcCall("list", {}, "luto-cruzeiro"), {
    functionName: "query_staff_access",
    input: { tenantSlug: "luto-cruzeiro" },
  });
  assertEquals(buildRpcCall("invite", { email: "a@b.test", roleCode: "seller" }, "luto-cruzeiro"), {
    functionName: "command_invite_staff",
    input: { tenantSlug: "luto-cruzeiro", email: "a@b.test", roleCode: "SELLER" },
  });
  assertEquals(
    buildRpcCall("suspend", { membershipId: MEMBERSHIP }, "luto-cruzeiro").input.status,
    "SUSPENDED",
  );
  assertEquals(
    buildRpcCall("reactivate", { membershipId: MEMBERSHIP }, "luto-cruzeiro").input.status,
    "ACTIVE",
  );
  assertStaffError(() => buildRpcCall("change-role", { membershipId: "x" }, "luto-cruzeiro"), 422);
});

Deno.test("o link do e-mail só usa o endereço configurado e seguro", () => {
  assertEquals(
    resolveRedirectUrl("https://luto-teste.yattatecnologia.com/definir-senha?x=1#y"),
    "https://luto-teste.yattatecnologia.com/definir-senha",
  );
  assertEquals(
    resolveRedirectUrl("http://localhost:5173/definir-senha"),
    "http://localhost:5173/definir-senha",
  );
  assertStaffError(() => resolveRedirectUrl(undefined), 503);
  assertStaffError(() => resolveRedirectUrl("http://site.test/definir-senha"), 503);
  assertStaffError(() => resolveRedirectUrl("javascript:alert(1)"), 503);
});

Deno.test("erros do banco viram mensagens genéricas em português", () => {
  assertEquals(
    mapDatabaseError({ code: "42501", message: "Invitation permission required" }).status,
    403,
  );
  assertEquals(mapDatabaseError({ code: "P0002", message: "membership not found" }).status, 404);
  const self = mapDatabaseError({ code: "55000", message: "staff_access:self_change" });
  assertEquals(self.message, "Você não pode alterar o seu próprio acesso.");
  const lastAdmin = mapDatabaseError({ code: "55000", message: "staff_access:last_admin" });
  assert(lastAdmin.message.includes("administrador"), "último admin");
  const unknown = mapDatabaseError({
    code: "XX000",
    message: "relation public.secret does not exist",
  });
  assertEquals(unknown.status, 500);
  assert(!unknown.message.includes("relation"), "não repassa texto do Postgres");
});

Deno.test("resposta do convite não revela se o e-mail já tinha conta", () => {
  const nova = inviteResult("a@b.test", "SELLER");
  const existente = inviteResult("a@b.test", "SELLER");
  assertEquals(nova, existente);
  assert(!("accepted" in nova), "sem campo accepted");
});

Deno.test("reconhece o erro de e-mail já cadastrado no Auth", () => {
  assert(isExistingUserError({ code: "email_exists", status: 422 }), "code");
  assert(
    isExistingUserError({
      status: 422,
      message: "A user with this email address has already been registered",
    }),
    "mensagem",
  );
  assert(
    !isExistingUserError({ status: 429, message: "rate limit" }),
    "limite não é conta existente",
  );
  assert(!isExistingUserError(null), "nulo");
});

Deno.test("link de aceite parte do endereço configurado", () => {
  assertEquals(
    acceptRedirectUrl("https://luto-teste.yattatecnologia.com/definir-senha"),
    "https://luto-teste.yattatecnologia.com/definir-senha?modo=aceitar",
  );
});

Deno.test("convite de quem já está na equipe vira aviso em português", () => {
  const suspended = mapDatabaseError({ code: "55000", message: "staff_access:member_suspended" });
  assert(suspended.message.includes("Religar"), "sugere religar");
  assertEquals(suspended.status, 422);
  const member = mapDatabaseError({ code: "55000", message: "staff_access:already_member" });
  assert(member.message.includes("já faz parte"), "já na equipe");
});
