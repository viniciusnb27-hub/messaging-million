import { expect as expectBase, test, type Page } from "./network-guard";
import { resolvePatientOrigin } from "../../supabase/functions/_shared/patient-origin";
import { alvo } from "./matriz/alvo";

// Sob o limite de CPU da pilha descartável o portal e o app levam mais de 5 s para a primeira tela.
const expect = expectBase.configure({ timeout: 20_000 });
// Matriz de entrada, portal do paciente (acesso), no navegador. IDs [PAC-NN] do relatório da frente 11.
// O pacote real do portal roda no endereço do paciente; todo pedido a ele é respondido por um BFF
// sintético daqui. Nada chega ao Supabase, ao WhatsApp, ao e-mail ou à clínica.
test.use({ bypassCSP: true });
test.skip(alvo.modo !== "ci", "Casos sintéticos: rodam no CI e na pilha descartável.");
// Sob CPU disputada a primeira tela do portal passa de 30 s; o tempo do teste acompanha.
test.beforeEach(() => {
  test.setTimeout(90_000);
});

/** Abre uma página do portal esperando só o documento; a navegação do app pode abortar a inicial. */
async function irPara(page: Page, caminho: string) {
  try {
    await page.goto(`${PATIENT_ORIGIN}${caminho}`, {
      waitUntil: "domcontentloaded",
      timeout: 60_000,
    });
  } catch (erro) {
    if (!String(erro).includes("ERR_ABORTED")) throw erro;
  }
}

const PATIENT_ORIGIN = resolvePatientOrigin(undefined);
const CPF = "52998224725";

type Sessao = "anonymous" | "locked" | "phone_required" | "authenticated";
type Chamada = { path: string; body: Record<string, unknown> };
type Resposta = { status?: number; body: unknown };
type Regras = {
  sessao?: Sessao;
  pinConfigurado?: boolean;
  /** Resposta por rota; sem regra, devolve o caminho feliz. */
  rotas?: Record<string, (body: Record<string, unknown>, estado: Estado) => Resposta>;
};
type Estado = {
  sessao: Sessao;
  pinConfigurado: boolean;
  chamadas: Chamada[];
  inesperados: string[];
};

function corpoSessao(estado: Estado) {
  if (estado.sessao === "authenticated")
    return {
      enabled: true,
      state: "authenticated",
      pinConfigured: estado.pinConfigurado,
      unlockedUntil: new Date(Date.now() + 15 * 60_000).toISOString(),
      user: { id: "sintetico", fullName: "Paciente", user_metadata: { full_name: "Paciente" } },
    };
  if (estado.sessao === "phone_required")
    return { enabled: true, state: "phone_required", pinConfigured: false };
  if (estado.sessao === "locked") return { enabled: true, state: "locked", pinConfigured: true };
  return { enabled: true, state: "anonymous" };
}

const MENSAGEM_CODIGO = {
  ok: true,
  message:
    "Se houver uma conta com esse CPF, enviamos o código para o contato cadastrado: o WhatsApp (e também o e-mail cadastrado, se houver).",
};

/** BFF sintético do portal. Devolve o estado para os testes conferirem o que foi pedido. */
async function bffSintetico(page: Page, baseURL: string, regras: Regras = {}): Promise<Estado> {
  const estado: Estado = {
    sessao: regras.sessao ?? "anonymous",
    pinConfigurado: regras.pinConfigurado ?? false,
    chamadas: [],
    inesperados: [],
  };
  const loopback = new URL(baseURL);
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
      estado.inesperados.push(`${request.method()} ${url.origin}${url.pathname}`);
      return route.abort();
    }
    if (url.pathname === "/api/patient-auth/session" && request.method() === "GET")
      return json(corpoSessao(estado));
    if (url.pathname === "/api/patient-auth/first-access/session")
      return json({ state: "unavailable", limited: true });
    if (url.pathname.startsWith("/api/patient-auth/") && request.method() === "POST") {
      const path = url.pathname.slice("/api/patient-auth".length);
      const body = (request.postDataJSON() ?? {}) as Record<string, unknown>;
      estado.chamadas.push({ path, body });
      const regra = regras.rotas?.[path];
      if (regra) {
        const r = regra(body, estado);
        return json(r.body, r.status ?? 200);
      }
      if (path === "/otp/request") return json(MENSAGEM_CODIGO, 202);
      if (path === "/registration/start")
        return json({ accepted: true, challenge: "desafio-sintetico" }, 202);
      if (path === "/registration/complete") {
        estado.sessao = "authenticated";
        estado.pinConfigurado = false;
        return json({ ...corpoSessao(estado), completed: true });
      }
      if (path === "/otp/verify") {
        estado.sessao = "authenticated";
        return json(corpoSessao(estado));
      }
      if (path === "/pin/login") {
        estado.sessao = "authenticated";
        estado.pinConfigurado = true;
        return json(corpoSessao(estado));
      }
      if (path === "/pin") {
        estado.pinConfigurado = true;
        return json(corpoSessao(estado));
      }
      if (path === "/logout" || path === "/lock") {
        estado.sessao = path === "/lock" ? "locked" : "anonymous";
        return json({ ok: true });
      }
      // Depois de entrar, o portal já abre e lê os dados do paciente (/proxy). Isso acontece antes ou
      // depois da conferência conforme a carga da máquina e não faz parte da matriz de acesso.
      if (path === "/proxy") return json({ error: "not_found" }, 404);
      estado.inesperados.push(`POST ${path}`);
      return json({ error: "not_found" }, 404);
    }
    if (request.method() === "GET" && !url.pathname.startsWith("/api/")) {
      // Fechar a página com um pedido em voo descarta a resposta; não é falha do portal.
      try {
        const response = await route.fetch({
          url: new URL(url.pathname + url.search, loopback).href,
          maxRedirects: 0,
        });
        return await route.fulfill({ response });
      } catch {
        return route.abort().catch(() => undefined);
      }
    }
    estado.inesperados.push(`${request.method()} ${url.pathname}`);
    return route.abort();
  });
  return estado;
}

async function preparar(page: Page, baseURL: string | undefined, nome: string, regras?: Regras) {
  await page.setViewportSize(
    nome.startsWith("mobile") ? { width: 375, height: 812 } : { width: 1440, height: 900 },
  );
  const loopback = new URL(baseURL ?? "");
  if (loopback.protocol !== "http:" || loopback.hostname !== "127.0.0.1")
    throw new Error("Este caso exige o servidor de teste em loopback.");
  const erros: string[] = [];
  page.on("pageerror", (e) => erros.push(`${e.name}: ${e.message}`));
  const estado = await bffSintetico(page, baseURL!, regras);
  return { estado, erros };
}
const semRolagemLateral = (page: Page) =>
  page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth <= 0,
  );

async function abrirCadastro(page: Page) {
  await irPara(page, "/login");
  await page.getByRole("button", { name: "Quero ser cliente" }).click();
}
async function preencherCadastro(
  page: Page,
  o: { cpf?: string; celular?: string; nome?: string } = {},
) {
  // The sign-up asks one question per step; a refused answer stays on its step.
  const continuar = async () => {
    await page.getByRole("button", { name: "Continuar" }).click();
    return page.getByRole("alert").isVisible();
  };
  if (await continuar()) return; // Pessoa física (default)
  await page.getByLabel("Nome completo", { exact: true }).fill(o.nome ?? "Paciente de Teste");
  if (await continuar()) return;
  await page.getByLabel("CPF", { exact: true }).fill(o.cpf ?? CPF);
  if (await continuar()) return;
  await page.getByLabel("Celular com DDD", { exact: true }).fill(o.celular ?? "41999998888");
  if (await continuar()) return;
  await page.getByRole("checkbox").check();
  await page.getByRole("button", { name: "Receber código no WhatsApp" }).click();
}

test.describe("[PAC-0x] Primeiro acesso", () => {
  test("[PAC-01] CPF novo: código por WhatsApp, acesso confirmado e criação do PIN", async ({
    page,
    baseURL,
  }, testInfo) => {
    const { estado, erros } = await preparar(page, baseURL, testInfo.project.name);
    await abrirCadastro(page);
    await preencherCadastro(page);
    await expect(page.getByLabel("Código de 6 dígitos")).toBeVisible();
    expect(estado.chamadas[0]).toMatchObject({
      path: "/registration/start",
      body: { cpf: CPF, phone: "41999998888" },
    });
    expect(await semRolagemLateral(page)).toBe(true);
    await page.getByLabel("Código de 6 dígitos").fill("123456");
    await page
      .getByRole("button", { name: /Confirmar|Criar|Continuar/ })
      .last()
      .click();
    await expect(page.getByRole("heading", { name: "Crie seu PIN de acesso" })).toBeVisible();
    await page.getByLabel("PIN de 4 números").fill("5307");
    await page.getByLabel("Repita o PIN").fill("5307");
    await page.getByRole("button", { name: "Salvar PIN" }).click();
    await expect.poll(() => estado.chamadas.map((c) => c.path)).toContain("/pin");
    expect(estado.chamadas.find((c) => c.path === "/pin")?.body).toEqual({
      pin: "5307",
      confirmation: "5307",
    });
    expect(estado.inesperados).toEqual([]);
    expect(erros).toEqual([]);
  });

  test("[PAC-02] CPF já cadastrado: o código do cadastro serve de login e o aviso aponta 'entrar com código'", async ({
    page,
    baseURL,
  }, testInfo) => {
    const { estado } = await preparar(page, baseURL, testInfo.project.name, {
      rotas: {
        "/registration/complete": () => ({
          status: 409,
          body: { error: "registration_cpf_in_use" },
        }),
      },
    });
    await abrirCadastro(page);
    await preencherCadastro(page);
    await page.getByLabel("Código de 6 dígitos").fill("123456");
    await page
      .getByRole("button", { name: /Confirmar|Criar|Continuar/ })
      .last()
      .click();
    await expect(page.getByRole("alert")).toContainText("Este CPF já tem cadastro no sistema");
    await expect(page.getByRole("button", { name: /Já tenho cadastro/ })).toBeVisible();
    expect(estado.sessao).toBe("anonymous");
    expect(await semRolagemLateral(page)).toBe(true);
  });

  test("[PAC-03] CPF inválido é recusado na tela, sem pedir código", async ({
    page,
    baseURL,
  }, testInfo) => {
    const { estado } = await preparar(page, baseURL, testInfo.project.name);
    await abrirCadastro(page);
    await preencherCadastro(page, { cpf: "11111111111" });
    await expect(page.getByRole("alert")).toContainText(
      "CPF inválido. Confira os 11 números e tente de novo.",
    );
    expect(estado.chamadas).toEqual([]);
  });

  test("[PAC-04] celular fixo é recusado na tela, com a explicação", async ({
    page,
    baseURL,
  }, testInfo) => {
    const { estado } = await preparar(page, baseURL, testInfo.project.name);
    await abrirCadastro(page);
    await preencherCadastro(page, { celular: "4133334444" });
    await expect(page.getByRole("alert")).toContainText("parece ser de telefone fixo");
    expect(estado.chamadas).toEqual([]);
    expect(await semRolagemLateral(page)).toBe(true);
  });

  test("[PAC-05] celular usado por outra conta: a tela pede outro número ou a Eva pelo WhatsApp", async ({
    page,
    baseURL,
  }, testInfo) => {
    await preparar(page, baseURL, testInfo.project.name, {
      sessao: "phone_required",
      rotas: { "/phone/request": () => ({ status: 409, body: { error: "phone_in_use" } }) },
    });
    await irPara(page, "/login");
    await expect(page.getByRole("heading", { name: "Cadastre seu celular" })).toBeVisible();
    await page.getByLabel("Celular com WhatsApp").fill("41999998888");
    await page.getByRole("button", { name: "Receber código no WhatsApp" }).click();
    await expect(page.getByRole("alert")).toContainText(
      "Esse número não pode ser usado nesta conta",
    );
  });

  test("[PAC-06] código errado e código vencido: cada um com a mensagem certa", async ({
    page,
    baseURL,
  }, testInfo) => {
    await page.clock.install({ time: new Date("2026-10-25T12:00:00-03:00") });
    const { estado } = await preparar(page, baseURL, testInfo.project.name, {
      rotas: { "/otp/verify": () => ({ status: 401, body: { error: "authentication_required" } }) },
    });
    await irPara(page, "/login");
    await page.getByRole("button", { name: "Já sou cliente" }).click();
    await page.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }).click();
    await page.getByLabel("CPF", { exact: true }).fill(CPF);
    await page.getByRole("button", { name: "Receber código no WhatsApp" }).click();
    await expect(page.getByRole("heading", { name: "Digite o código recebido" })).toBeVisible();
    await page.getByLabel("Código de 6 dígitos").fill("000000");
    await page.getByRole("button", { name: "Confirmar código" }).click();
    await expect(page.getByRole("alert")).toContainText("Código incorreto");
    // 11 minutos depois o mesmo erro vira "venceu".
    await page.clock.fastForward("11:00");
    await page.getByLabel("Código de 6 dígitos").fill("111111");
    await page.getByRole("button", { name: "Confirmar código" }).click();
    await expect(page.getByRole("alert")).toContainText("Este código venceu");
    expect(estado.chamadas.filter((c) => c.path === "/otp/verify")).toHaveLength(2);
  });

  test("[PAC-07] reenvio de código: espera 1 minuto, pede outro e avisa o limite de 3 por hora", async ({
    page,
    baseURL,
  }, testInfo) => {
    await page.clock.install({ time: new Date("2026-10-25T12:00:00-03:00") });
    const { estado } = await preparar(page, baseURL, testInfo.project.name);
    await irPara(page, "/login");
    await page.getByRole("button", { name: "Já sou cliente" }).click();
    await page.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }).click();
    await page.getByLabel("CPF", { exact: true }).fill(CPF);
    await page.getByRole("button", { name: "Receber código no WhatsApp" }).click();
    await expect(page.getByRole("button", { name: /Reenviar código em \d+s/ })).toBeDisabled();
    await page.clock.fastForward("01:05");
    const reenviar = page.getByRole("button", { name: "Reenviar código" });
    await expect(reenviar).toBeEnabled();
    await reenviar.click();
    await expect(page.getByRole("status")).toContainText("enviamos no máximo 3 códigos por hora");
    expect(estado.chamadas.filter((c) => c.path === "/otp/request")).toHaveLength(2);
  });

  test("[PAC-08] limite de pedidos: com o sistema recusando, a tela explica o caminho (Eva pelo WhatsApp) em vez de ficar muda", async ({
    page,
    baseURL,
  }, testInfo) => {
    await preparar(page, baseURL, testInfo.project.name, {
      rotas: { "/otp/request": () => ({ status: 429, body: { error: "rate_limited" } }) },
    });
    await irPara(page, "/login");
    await page.getByRole("button", { name: "Já sou cliente" }).click();
    await page.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }).click();
    await page.getByLabel("CPF", { exact: true }).fill(CPF);
    await page.getByRole("button", { name: "Receber código no WhatsApp" }).click();
    await expect(page.getByRole("alert")).toContainText(
      "Não foi possível enviar o código para este CPF",
    );
    await expect(page.getByRole("link", { name: /Fale com a Eva pelo WhatsApp/ })).toBeVisible();
  });
});

test.describe("[PAC-1x] Login, PIN e recuperação", () => {
  async function abrirPin(page: Page) {
    await irPara(page, "/login");
    await page.getByRole("button", { name: "Já sou cliente" }).click();
    await page.getByLabel("CPF", { exact: true }).fill(CPF);
  }

  test("[PAC-10] PIN certo entra no portal", async ({ page, baseURL }, testInfo) => {
    const { estado, erros } = await preparar(page, baseURL, testInfo.project.name);
    await abrirPin(page);
    await page.getByLabel("PIN de 4 números").fill("5307");
    await page.getByRole("button", { name: "Entrar" }).click();
    await expect.poll(() => estado.chamadas.map((c) => c.path)).toContain("/pin/login");
    expect(estado.chamadas.find((c) => c.path === "/pin/login")?.body).toEqual({
      cpf: CPF,
      pin: "5307",
    });
    await expect(page).toHaveURL(/\/cliente\/saude$/);
    expect(erros).toEqual([]);
  });

  test("[PAC-11] PIN errado: mensagem única e o caminho do WhatsApp vira o principal", async ({
    page,
    baseURL,
  }, testInfo) => {
    await preparar(page, baseURL, testInfo.project.name, {
      rotas: { "/pin/login": () => ({ status: 401, body: { error: "pin_invalid" } }) },
    });
    await abrirPin(page);
    await page.getByLabel("PIN de 4 números").fill("0583");
    await page.getByRole("button", { name: "Entrar" }).click();
    await expect(page.getByRole("alert")).toContainText("CPF ou PIN não conferem");
    await expect(page.getByLabel("PIN de 4 números")).toHaveValue("");
    await expect(
      page.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }),
    ).toBeVisible();
    expect(await semRolagemLateral(page)).toBe(true);
  });

  test("[PAC-12] bloqueio após erros: mensagem de pausa e orientação para o WhatsApp", async ({
    page,
    baseURL,
  }, testInfo) => {
    await preparar(page, baseURL, testInfo.project.name, {
      rotas: { "/pin/login": () => ({ status: 429, body: { error: "pin_locked" } }) },
    });
    await abrirPin(page);
    await page.getByLabel("PIN de 4 números").fill("0583");
    await page.getByRole("button", { name: "Entrar" }).click();
    await expect(page.getByRole("alert")).toContainText("o acesso por PIN deste CPF foi pausado");
    expect(await semRolagemLateral(page)).toBe(true);
  });

  test("[PAC-13] desbloqueio: o código do WhatsApp conferido leva à criação do novo PIN", async ({
    page,
    baseURL,
  }, testInfo) => {
    const { estado } = await preparar(page, baseURL, testInfo.project.name, {
      rotas: { "/pin/login": () => ({ status: 429, body: { error: "pin_locked" } }) },
    });
    await abrirPin(page);
    await page.getByLabel("PIN de 4 números").fill("0583");
    await page.getByRole("button", { name: "Entrar" }).click();
    await page.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }).click();
    await page.getByRole("button", { name: "Receber código no WhatsApp" }).click();
    await page.getByLabel("Código de 6 dígitos").fill("123456");
    await page.getByRole("button", { name: "Confirmar código" }).click();
    await expect(page.getByRole("heading", { name: "Identidade confirmada" })).toBeVisible();
    await expect(page.getByRole("heading", { name: "Crie um novo PIN" })).toBeVisible();
    expect(estado.chamadas.map((c) => c.path)).toEqual([
      "/pin/login",
      "/otp/request",
      "/otp/verify",
    ]);
  });

  test("[PAC-14] esqueci o PIN: /reset-password leva ao fluxo por CPF e WhatsApp", async ({
    page,
    baseURL,
  }, testInfo) => {
    const { estado } = await preparar(page, baseURL, testInfo.project.name);
    await irPara(page, "/reset-password");
    await expect(page.getByRole("heading", { name: "Recupere seu acesso" })).toBeVisible();
    await page.getByRole("link", { name: "Confirmar pelo WhatsApp" }).click();
    await expect(page.getByRole("heading", { name: "Esqueci meu PIN" })).toBeVisible();
    await page.getByLabel("CPF", { exact: true }).fill(CPF);
    await page.getByRole("button", { name: "Receber código no WhatsApp", exact: true }).click();
    await expect(page.getByRole("heading", { name: "Digite o código recebido" })).toBeVisible();
    expect(estado.chamadas[0]).toEqual({ path: "/otp/request", body: { identifier: CPF } });
    expect(await semRolagemLateral(page)).toBe(true);
  });

  test("[PAC-15] conta com celular: o código vai por WhatsApp e a tela cita a cópia por e-mail", async ({
    page,
    baseURL,
  }, testInfo) => {
    await preparar(page, baseURL, testInfo.project.name);
    await irPara(page, "/reset-password");
    await page.getByRole("link", { name: "Confirmar pelo WhatsApp" }).click();
    await expect(
      page.getByText("e, só como reserva, para o e-mail cadastrado, se houver"),
    ).toBeVisible();
    await page.getByLabel("CPF", { exact: true }).fill(CPF);
    await page.getByRole("button", { name: "Receber código no WhatsApp", exact: true }).click();
    await expect(
      page.getByText(
        /enviamos o código para o seu WhatsApp cadastrado \(e,\s+só como reserva, para o seu e-mail cadastrado/,
      ),
    ).toBeVisible();
  });

  test("[PAC-16] conta antiga sem celular: a tela explica o e-mail e, entrando, obriga cadastrar o celular", async ({
    page,
    baseURL,
  }, testInfo) => {
    const { estado } = await preparar(page, baseURL, testInfo.project.name, {
      rotas: {
        "/otp/verify": (_corpo, e) => {
          e.sessao = "phone_required";
          return { body: { enabled: true, state: "phone_required", pinConfigured: false } };
        },
      },
    });
    await irPara(page, "/reset-password");
    await page.getByRole("link", { name: "Confirmar pelo WhatsApp" }).click();
    await page.getByLabel("CPF", { exact: true }).fill(CPF);
    await page.getByRole("button", { name: "Receber código no WhatsApp", exact: true }).click();
    await expect(page.getByText("Conta antiga, criada sem celular?")).toBeVisible();
    await page.getByLabel("Código de 6 dígitos").fill("123456");
    await page.getByRole("button", { name: "Confirmar código" }).click();
    await expect(page.getByRole("heading", { name: "Cadastre seu celular" })).toBeVisible();
    expect(estado.sessao).toBe("phone_required");
    expect(await semRolagemLateral(page)).toBe(true);
  });
});

test.describe("[PAC-2x] Sessão", () => {
  test("[PAC-20] sessão expirada neste aparelho: cai direto no CPF + PIN com o aviso de segurança", async ({
    page,
    baseURL,
  }, testInfo) => {
    await preparar(page, baseURL, testInfo.project.name, {
      sessao: "locked",
      pinConfigurado: true,
    });
    await irPara(page, "/login");
    await expect(page.getByRole("heading", { name: "Entre com CPF e PIN" })).toBeVisible();
    await expect(page.getByText("Por segurança, seu acesso neste aparelho expirou")).toBeVisible();
    expect(await semRolagemLateral(page)).toBe(true);
  });

  test("[PAC-20b] sem sessão, abrir o portal pela URL manda para o login", async ({
    page,
    baseURL,
  }, testInfo) => {
    await preparar(page, baseURL, testInfo.project.name);
    await irPara(page, "/cliente/saude");
    await expect(page).toHaveURL(/\/login$/);
    await expect(
      page.getByRole("heading", { name: "Bem-vindo ao Portal do paciente" }),
    ).toBeVisible();
  });

  test("[PAC-21] sair: encerra no servidor e volta para o início", async ({
    page,
    baseURL,
  }, testInfo) => {
    const { estado } = await preparar(page, baseURL, testInfo.project.name, {
      sessao: "authenticated",
      pinConfigurado: false,
    });
    await irPara(page, "/login");
    await expect(page.getByRole("heading", { name: "Acesso confirmado" })).toBeVisible();
    await page.getByRole("button", { name: "Sair" }).click();
    await expect(
      page.getByRole("heading", { name: "Bem-vindo ao Portal do paciente" }),
    ).toBeVisible();
    expect(estado.chamadas.map((c) => c.path)).toContain("/logout");
    expect(estado.sessao).toBe("anonymous");
  });

  test("[PAC-22] dois aparelhos: sair em um não derruba o outro", async ({
    browser,
    baseURL,
  }, testInfo) => {
    const servidor = { A: true, B: true };
    const abrir = async (aparelho: "A" | "B") => {
      const contexto = await browser.newContext({ baseURL, bypassCSP: true });
      const page = await contexto.newPage();
      await page.setViewportSize(
        testInfo.project.name.startsWith("mobile")
          ? { width: 375, height: 812 }
          : { width: 1440, height: 900 },
      );
      const loopback = new URL(baseURL!);
      await page.route("**/*", async (route) => {
        const request = route.request();
        const url = new URL(request.url());
        if (url.origin !== PATIENT_ORIGIN) return route.abort();
        const json = (data: unknown) =>
          route.fulfill({
            status: 200,
            contentType: "application/json",
            body: JSON.stringify(data),
          });
        if (url.pathname === "/api/patient-auth/session")
          return json(
            servidor[aparelho]
              ? {
                  enabled: true,
                  state: "authenticated",
                  pinConfigured: false,
                  user: { id: "x", fullName: "P", user_metadata: {} },
                }
              : { enabled: true, state: "anonymous" },
          );
        if (url.pathname === "/api/patient-auth/first-access/session")
          return json({ state: "unavailable", limited: true });
        if (url.pathname === "/api/patient-auth/logout") {
          servidor[aparelho] = false;
          return json({ ok: true });
        }
        if (request.method() === "GET" && !url.pathname.startsWith("/api/")) {
          // Ao fechar o aparelho com um pedido ainda em voo, o Playwright descarta a resposta;
          // isso não é falha do portal, então o erro de rota encerrada é engolido.
          try {
            const response = await route.fetch({
              url: new URL(url.pathname + url.search, loopback).href,
              maxRedirects: 0,
            });
            return await route.fulfill({ response });
          } catch {
            return route.abort().catch(() => undefined);
          }
        }
        return route.abort();
      });
      await irPara(page, "/login");
      return { page, contexto };
    };
    const a = await abrir("A");
    const b = await abrir("B");
    await expect(a.page.getByRole("heading", { name: "Acesso confirmado" })).toBeVisible();
    await expect(b.page.getByRole("heading", { name: "Acesso confirmado" })).toBeVisible();
    await a.page.getByRole("button", { name: "Sair" }).click();
    await expect(
      a.page.getByRole("heading", { name: "Bem-vindo ao Portal do paciente" }),
    ).toBeVisible();
    await b.page.reload();
    await expect(b.page.getByRole("heading", { name: "Acesso confirmado" })).toBeVisible();
    await a.page.unrouteAll({ behavior: "ignoreErrors" });
    await b.page.unrouteAll({ behavior: "ignoreErrors" });
    await a.contexto.close();
    await b.contexto.close();
  });
});
