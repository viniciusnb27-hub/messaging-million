import { expect, test } from "./network-guard";
import { resolvePatientOrigin } from "../../supabase/functions/_shared/patient-origin";

// Old account without phone: CPF -> code by e-mail -> phone confirmed by a
// WhatsApp code -> new PIN. The real patient bundle runs on the patient host;
// every request to it is answered by a synthetic BFF here. Nothing reaches
// Supabase, Resend or WhatsApp.
test.use({ bypassCSP: true });

const PATIENT_ORIGIN = resolvePatientOrigin(undefined);
const CPF = "39053344705";

test("old account without phone signs in by e-mail and must confirm a phone before the PIN", async ({
  page,
  baseURL,
}, testInfo) => {
  // Owner rule: phone (375px) and desktop (1440px), one per project.
  await page.setViewportSize(
    testInfo.project.name.startsWith("mobile")
      ? { width: 375, height: 812 }
      : { width: 1440, height: 900 },
  );
  const loopback = new URL(baseURL ?? "");
  if (loopback.protocol !== "http:" || loopback.hostname !== "127.0.0.1")
    throw new Error("This journey requires the loopback test server.");
  const state = { session: "anonymous" as "anonymous" | "phone_required" | "authenticated" };
  const calls: Array<{ path: string; body: Record<string, unknown> }> = [];
  const unexpected: string[] = [];
  const sessionBody = () =>
    state.session === "authenticated"
      ? {
          enabled: true,
          state: "authenticated",
          pinConfigured: false,
          unlockedUntil: new Date(Date.now() + 15 * 60_000).toISOString(),
          user: { id: "synthetic", fullName: "Paciente", user_metadata: { full_name: "Paciente" } },
        }
      : state.session === "phone_required"
        ? { enabled: true, state: "phone_required", pinConfigured: false }
        : { enabled: true, state: "anonymous" };

  await page.route("**/*", async (route) => {
    const request = route.request();
    const url = new URL(request.url());
    const json = (data: unknown, status = 200) =>
      route.fulfill({
        status,
        contentType: "application/json",
        headers: { "cache-control": "no-store" },
        body: JSON.stringify(data),
      });
    if (url.origin !== PATIENT_ORIGIN) {
      unexpected.push(`${request.method()} ${url.origin}${url.pathname}`);
      return route.abort();
    }
    if (url.pathname === "/api/patient-auth/session" && request.method() === "GET")
      return json(sessionBody());
    if (url.pathname === "/api/patient-auth/first-access/session")
      return json({ state: "unavailable", limited: true });
    if (url.pathname.startsWith("/api/patient-auth/") && request.method() === "POST") {
      const path = url.pathname.slice("/api/patient-auth".length);
      const body = (request.postDataJSON() ?? {}) as Record<string, unknown>;
      calls.push({ path, body });
      if (path === "/otp/request")
        return json(
          {
            ok: true,
            message:
              "Se houver uma conta com esse CPF, enviamos o código para o contato cadastrado: o WhatsApp (e também o e-mail cadastrado, se houver).",
          },
          202,
        );
      if (path === "/otp/verify") {
        state.session = "phone_required";
        return json(sessionBody());
      }
      if (path === "/phone/request") return json({ ok: true }, 202);
      if (path === "/phone/verify") {
        if (body.code !== "654321") return json({ error: "authentication_required" }, 401);
        state.session = "authenticated";
        return json(sessionBody());
      }
      if (path === "/logout" || path === "/lock") return json({ ok: true });
      unexpected.push(`POST ${path}`);
      return json({ error: "not_found" }, 404);
    }
    if (request.method() === "GET" && !url.pathname.startsWith("/api/")) {
      const response = await route.fetch({
        url: new URL(url.pathname + url.search, loopback).href,
        maxRedirects: 0,
      });
      return route.fulfill({ response });
    }
    unexpected.push(`${request.method()} ${url.pathname}`);
    return route.abort();
  });

  const noSideScroll = async () =>
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth),
    ).toBe(true);

  await page.goto(`${PATIENT_ORIGIN}/reset-password`);
  await page.getByRole("link", { name: "Confirmar pelo WhatsApp" }).click();
  await expect(page.getByRole("heading", { name: "Esqueci meu PIN" })).toBeVisible();
  await expect(
    page.getByText("e, só como reserva, para o e-mail cadastrado, se houver"),
  ).toBeVisible();
  await page.getByLabel("CPF", { exact: true }).fill(CPF);
  await page.getByRole("button", { name: "Receber código no WhatsApp", exact: true }).click();

  // The code screen never says whether the CPF exists, and explains the e-mail case.
  await expect(page.getByRole("heading", { name: "Digite o código recebido" })).toBeVisible();
  await expect(page.getByText("Conta antiga, criada sem celular?")).toBeVisible();
  await noSideScroll();
  await page.getByLabel("Código de 6 dígitos").fill("123456");
  await page.getByRole("button", { name: "Confirmar código" }).click();

  // Signed in by e-mail: only the phone step is available.
  await expect(page.getByRole("heading", { name: "Cadastre seu celular" })).toBeVisible();
  await noSideScroll();
  await page.getByLabel("Celular com WhatsApp").fill("41999998888");
  await page.getByRole("button", { name: "Receber código no WhatsApp" }).click();
  await expect(page.getByRole("heading", { name: "Confirme seu celular" })).toBeVisible();
  expect(calls.find((call) => call.path === "/phone/request")?.body).toEqual({
    phone: "5541999998888",
  });
  await page.getByLabel("Código de 6 dígitos").fill("000000");
  await page.getByRole("button", { name: "Confirmar celular" }).click();
  await expect(page.getByRole("alert")).toContainText("Código incorreto");
  await page.getByLabel("Código de 6 dígitos").fill("654321");
  await page.getByRole("button", { name: "Confirmar celular" }).click();

  // With the phone confirmed, the patient creates the new PIN.
  await expect(page.getByLabel("PIN de 4 números")).toBeVisible();
  await expect(page.getByLabel("Repita o PIN")).toBeVisible();
  await noSideScroll();
  expect(calls.map((call) => call.path)).toEqual([
    "/otp/request",
    "/otp/verify",
    "/phone/request",
    "/phone/verify",
    "/phone/verify",
  ]);
  expect(unexpected).toEqual([]);
});
