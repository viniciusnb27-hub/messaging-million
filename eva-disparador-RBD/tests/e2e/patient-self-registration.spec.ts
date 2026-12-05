import { expect, test, type Route } from "./network-guard";

test.use({ bypassCSP: true });

const SUPABASE_ORIGIN = "http://127.0.0.1:54331";
const APP_ORIGIN = `http://127.0.0.1:${process.env.EVA_E2E_PORT ?? "3101"}`;
const USER_ID = "patient-self-registration-e2e";
const PHONE = "41992345678";
const PASSWORD = "senha-de-teste-123";
const CHALLENGE = "synthetic-challenge-never-issued-by-a-provider";

function syntheticJwt() {
  const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return `${encode({ alg: "none", typ: "JWT" })}.${encode({
    sub: USER_ID,
    role: "authenticated",
    exp: Math.floor(Date.now() / 1000) + 3600,
  })}.synthetic-signature`;
}

async function reply(route: Route, body: unknown, status = 200) {
  const origin = route.request().headers().origin ?? "null";
  await route.fulfill({
    status,
    contentType: "application/json",
    headers: {
      "access-control-allow-origin": origin,
      "access-control-allow-headers": "authorization, apikey, content-type, x-client-info",
      "access-control-allow-methods": "GET, POST, OPTIONS",
      "cache-control": "no-store",
      vary: "Origin",
    },
    body: JSON.stringify(body),
  });
}

test("patient registers on the portal and reaches account-only health without real OTP delivery", async ({
  page,
}) => {
  const user = {
    id: USER_ID,
    aud: "authenticated",
    role: "authenticated",
    phone: `+55${PHONE}`,
    app_metadata: { provider: "phone", providers: ["phone"] },
    user_metadata: { full_name: "Maria da Silva" },
  };
  const session = {
    access_token: syntheticJwt(),
    refresh_token: "synthetic-refresh-token",
    token_type: "bearer",
    expires_in: 3600,
    expires_at: Math.floor(Date.now() / 1000) + 3600,
    user,
  };
  let startPayload: Record<string, unknown> | null = null;
  let completionPayload: Record<string, unknown> | null = null;
  let loginPayload: Record<string, unknown> | null = null;
  let emergencyCalls = 0;

  await page.route("**/*", async (route) => {
    const request = route.request();
    const url = new URL(request.url());
    // Keep this registration journey on the legacy session. Clinic eligibility
    // is intentionally unknown until the patient BFF is enabled for this user.
    if (url.origin === APP_ORIGIN && url.pathname === "/api/patient-auth/session")
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ enabled: false, state: "anonymous" }),
      });
    if (url.origin !== SUPABASE_ORIGIN) {
      if (url.origin === APP_ORIGIN) return route.continue();
      return route.abort();
    }

    if (request.method() === "OPTIONS")
      return route.fulfill({
        status: 204,
        headers: {
          "access-control-allow-origin": request.headers().origin ?? "null",
          "access-control-allow-headers": "authorization, apikey, content-type, x-client-info",
          "access-control-allow-methods": "GET, POST, OPTIONS",
          "access-control-max-age": "86400",
        },
      });
    if (url.pathname === "/functions/v1/eva-patient-self-registration-start") {
      startPayload = request.postDataJSON() as Record<string, unknown>;
      return reply(route, { challenge: CHALLENGE }, 202);
    }
    if (url.pathname === "/functions/v1/eva-patient-self-registration-complete") {
      completionPayload = request.postDataJSON() as Record<string, unknown>;
      return reply(route, { completed: true });
    }
    if (url.pathname === "/functions/v1/eva-auth-login") {
      loginPayload = request.postDataJSON() as Record<string, unknown>;
      return reply(route, { session });
    }
    if (url.pathname === "/auth/v1/user") return reply(route, user);
    if (url.pathname === "/rest/v1/user_roles") return reply(route, [{ role: "client" }]);
    if (url.pathname === "/rest/v1/profiles") return reply(route, { active: true });
    if (url.pathname === "/rest/v1/client_device_access") return reply(route, []);
    if (url.pathname === "/rest/v1/rpc/eva_list_available_empresas") return reply(route, []);
    if (url.pathname === "/rest/v1/rpc/eva_clinic_patient_self_context")
      return reply(route, { externalEffects: false, contexts: [] });
    if (url.pathname === "/rest/v1/rpc/eva_patient_portal_self_registration_status")
      return reply(route, { accountOnly: true, clinicLinkPending: true, externalEffects: false });
    if (url.pathname === "/rest/v1/rpc/eva_clinic_emergency_session") emergencyCalls += 1;
    return reply(route, { error: "unmocked_synthetic_request" }, 404);
  });

  await page.goto("/login?acesso=paciente");
  await page.getByRole("button", { name: /quero me cadastrar/i }).click();
  await page.getByLabel("Nome completo").fill("Maria da Silva");
  await page.getByLabel("CPF", { exact: true }).fill("52998224725");
  await page.getByLabel("Celular com DDD").fill("+55 (41) 99234-5678");
  await expect(page.getByLabel("Celular com DDD")).toHaveValue("(41) 99234-5678");
  await page.getByRole("checkbox").check();
  await page.getByRole("button", { name: "Continuar" }).click();

  await expect(page.getByLabel("Código de 6 dígitos")).toBeVisible();
  expect(startPayload).toMatchObject({
    fullName: "Maria da Silva",
    cpf: "52998224725",
    phone: PHONE,
    consentVersion: "portal-patient-registration-v2",
    consentAccepted: true,
  });
  await page.getByPlaceholder("Digite o código").fill("123456");
  await page.getByLabel("Crie uma senha").fill(PASSWORD);
  await page.getByLabel("Digite a senha novamente").fill(PASSWORD);
  await page.getByRole("button", { name: "Criar meu acesso" }).click();

  await expect(page).toHaveURL(/\/cliente\/saude$/);
  await expect(
    page.getByRole("heading", { name: "Seu acesso está pronto", exact: true }),
  ).toBeVisible();
  await expect(
    page.getByText(
      "Estamos conferindo qual opção está disponível para você. Tente atualizar esta tela em instantes.",
    ),
  ).toBeVisible();
  await expect(page.getByTestId("patient-emergency-start")).toHaveCount(0);
  await expect(page.getByRole("button", { name: /iniciar pronto atendimento/i })).toHaveCount(0);
  expect(completionPayload).toMatchObject({
    challenge: CHALLENGE,
    fullName: "Maria da Silva",
    cpf: "52998224725",
    phone: PHONE,
    consentVersion: "portal-patient-registration-v2",
    otp: "123456",
    password: PASSWORD,
  });
  expect(loginPayload).toEqual({ identifier: PHONE, password: PASSWORD });
  expect(emergencyCalls).toBe(0);
});
