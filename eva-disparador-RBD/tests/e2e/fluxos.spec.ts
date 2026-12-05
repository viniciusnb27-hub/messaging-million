import { expect, test } from "./network-guard";
import { asDiretoria, EMPRESA } from "./diretoria-fixture";
import {
  EXECUCOES_EXEMPLO,
  FLUXOS_EXEMPLO,
  PROBLEMAS_EXEMPLO,
  VERSOES_EXEMPLO,
  contagensExemplo,
} from "../../src/lib/eva/fluxos/sample-data";
import { simularLocalmente } from "../../src/lib/eva/fluxos/simulador-local";
import type { FluxoLeadFicticio } from "../../src/lib/eva/fluxos/types";

// Tela "Flow e Agentes" (/fluxos) com as RPCs do contrato respondidas por dados sintéticos:
// no desktop (1440px) edita, no celular (375px) só visualiza; sem rolagem lateral nos dois.
test.use({ bypassCSP: true });

async function comRpcsDoFlow(page: Parameters<typeof asDiretoria>[0]) {
  await asDiretoria(page);
  await page.route("**/rest/v1/rpc/eva_**", async (route) => {
    const url = route.request().url();
    const fn = /\/rest\/v1\/rpc\/([a-z0-9_]+)/.exec(url)?.[1] ?? "";
    const body = route.request().postDataJSON?.() as Record<string, unknown> | undefined;
    const json = (data: unknown) =>
      route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(data) });
    switch (fn) {
      case "eva_flows_list":
        return json(FLUXOS_EXEMPLO.map((f) => ({ ...f, empresa_id: EMPRESA.id })));
      case "eva_flow_get": {
        const flowId = String(body?.p_flow ?? "");
        return json({
          flow: FLUXOS_EXEMPLO.find((f) => f.id === flowId) ?? FLUXOS_EXEMPLO[0],
          versions: VERSOES_EXEMPLO.filter((v) => v.flow_id === flowId),
        });
      }
      case "eva_flow_live_counts": {
        const flowId = String(body?.p_flow ?? "");
        const versao = VERSOES_EXEMPLO.filter((v) => v.flow_id === flowId).at(-1);
        return json(versao ? contagensExemplo(flowId, versao.graph) : { nodes: {}, edges: {} });
      }
      case "eva_flow_save_draft":
        return json({
          id: "v-nova",
          flow_id: body?.p_flow,
          version: 99,
          graph: body?.p_graph,
          note: body?.p_note ?? null,
          created_at: new Date().toISOString(),
        });
      case "eva_flow_simulate": {
        const flowId = String(body?.p_flow ?? "");
        const versao = VERSOES_EXEMPLO.filter((v) => v.flow_id === flowId).at(-1);
        return json(
          versao ? simularLocalmente(versao.graph, body?.p_lead_ficticio as FluxoLeadFicticio) : [],
        );
      }
      case "eva_flow_publish":
      case "eva_flow_pause":
        return json(null);
      case "eva_flow_runs_list":
        return json(EXECUCOES_EXEMPLO);
      case "eva_supervisor_problemas":
        return json(PROBLEMAS_EXEMPLO);
      default:
        return route.fallback();
    }
  });
}

test("desktop (1440px): edita o Flow, vê contadores, regras e o Supervisor", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "Tamanho definido aqui.");
  await page.setViewportSize({ width: 1440, height: 900 });
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(`${error.name}: ${error.message}`));
  await comRpcsDoFlow(page);
  await page.goto("/fluxos?modo=criacao");

  await expect(page.getByRole("heading", { name: "Flow e Agentes" })).toBeVisible({
    timeout: 30_000,
  });
  await expect(page.getByTestId("fluxo-cartao")).toHaveCount(3);
  await expect(page.getByTestId("fluxo-canvas")).toHaveAttribute("data-modo", "edicao");
  await expect(page.getByTestId("fluxo-no").first()).toBeVisible({ timeout: 15_000 });
  expect(await page.getByTestId("fluxo-no").count()).toBeGreaterThan(10);

  // Contadores ao vivo e selo do Supervisor.
  await expect(page.getByTestId("fluxo-no-leads").filter({ hasText: "31" }).first()).toBeVisible();
  await expect(page.getByTestId("supervisor-selo")).toContainText("Precisa de atenção · 3");
  await expect(page.getByTestId("fluxo-no-alerta").first()).toBeVisible();

  // Paleta, minimapa e botões de edição.
  await expect(page.getByTestId("fluxo-paleta")).toBeVisible();
  await expect(page.locator(".react-flow__minimap")).toBeVisible();
  await expect(
    page.getByTestId("fluxo-acoes").getByRole("button", { name: "Publicar" }),
  ).toBeEnabled();

  // Clicar num nó abre o painel com regras em PT-BR.
  await page.getByTestId("fluxo-no").filter({ hasText: "Follow-up 72h" }).first().click();
  const painel = page.getByTestId("fluxo-painel");
  await expect(painel).toBeVisible();
  await painel.getByRole("tab", { name: /Regras/ }).click();
  await expect(painel.getByText("Envio só das 8h às 20h")).toBeVisible();
  await painel.getByRole("tab", { name: "Mensagem" }).click();
  await expect(painel.getByTestId("fluxo-previa-whatsapp")).toBeVisible();
  await painel.getByRole("tab", { name: "Configurar" }).click();
  await painel.getByLabel("Nome do passo").fill("Último lembrete");
  await expect(page.getByText("Alterações não salvas")).toBeVisible();

  // Desfazer volta o nome (nada mais a salvar); refazer traz a alteração de volta.
  await page.getByRole("button", { name: "Desfazer" }).click();
  await expect(page.getByText("Alterações não salvas")).toHaveCount(0);
  await page.getByRole("button", { name: "Refazer" }).click();
  await expect(page.getByText("Alterações não salvas")).toBeVisible();

  // Adicionar um passo pela paleta (clique) e salvar.
  await page.getByTestId("fluxo-paleta-espera").click();
  await expect(
    page.getByTestId("fluxo-painel").getByRole("heading", { name: "Espera" }),
  ).toBeVisible();
  await page.getByRole("button", { name: "Salvar rascunho" }).click();
  await expect(page.getByText("Alterações não salvas")).toHaveCount(0, { timeout: 10_000 });

  // Resultados do Flow no topo e atalhos.
  await expect(page.getByTestId("fluxo-resultados")).toBeVisible();
  await page.getByRole("button", { name: "Atalhos" }).click();
  await expect(page.getByTestId("fluxo-atalhos")).toBeVisible();
  await page.keyboard.press("Escape");

  // Simular mostra os passos.
  await page.getByRole("button", { name: "Simular" }).click();
  await page.getByRole("button", { name: "Rodar simulação" }).click();
  await expect(page.getByTestId("simulacao-passos").getByRole("listitem").first()).toBeVisible();
  await expect(
    page
      .getByTestId("simulacao-passos")
      .getByText(/após 1h/)
      .first(),
  ).toBeVisible();
  await page.keyboard.press("Escape");

  // Versões.
  await page.getByRole("button", { name: "Versões" }).click();
  await expect(page.getByTestId("fluxo-versoes").getByRole("listitem").first()).toBeVisible();
  await page.keyboard.press("Escape");

  // Lista do Supervisor com 1 clique.
  await page.getByTestId("supervisor-selo").click();
  await expect(page.getByTestId("supervisor-problemas").getByRole("listitem")).toHaveCount(3);
  await page.keyboard.press("Escape");

  // Abas.
  await page.getByRole("tab", { name: "Execuções" }).click();
  await expect(page.getByTestId("aba-execucoes-padrao")).toBeVisible();
  await page.getByRole("tab", { name: "Agentes" }).click();
  await expect(page.getByTestId("agentes-unificados")).toBeVisible();

  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
  expect(overflow, "rolagem lateral").toBeLessThanOrEqual(0);
  expect(errors, "erros de página").toEqual([]);
});

test("celular (375px): só visualiza o Flow", async ({ page }, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "Tamanho definido aqui.");
  await page.setViewportSize({ width: 375, height: 812 });
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(`${error.name}: ${error.message}`));
  await comRpcsDoFlow(page);
  await page.goto("/fluxos");

  await expect(page.getByRole("heading", { name: "Flow e Agentes" })).toBeVisible({
    timeout: 30_000,
  });
  await expect(page.getByTestId("fluxo-canvas")).toHaveAttribute("data-modo", "visualizacao");
  await expect(page.getByTestId("fluxo-aviso-celular")).toBeVisible();
  await expect(page.getByTestId("fluxo-acoes")).toHaveCount(0);
  await expect(page.getByTestId("fluxo-paleta")).toHaveCount(0);
  await expect(page.getByTestId("fluxo-no").first()).toBeVisible({ timeout: 15_000 });
  // Lista vertical com os números ao vivo.
  await expect(page.getByRole("list", { name: "Passos do Flow" })).toBeVisible();
  await expect(page.getByText("31 agora")).toBeVisible();
  await expect(page.getByTestId("fluxo-resultados")).toBeVisible();

  await page.getByTestId("fluxo-no").filter({ hasText: "Pagou?" }).first().click();
  const painel = page.getByTestId("fluxo-painel");
  await expect(painel).toBeVisible();
  await expect(painel.getByLabel("Nome do passo")).toBeDisabled();
  await expect(painel.getByRole("button", { name: "Remover passo" })).toHaveCount(0);

  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
  expect(overflow, "rolagem lateral").toBeLessThanOrEqual(0);
  expect(errors, "erros de página").toEqual([]);
});

test("desktop (1440px): o canvas abre legível, com o gatilho à vista, e Ajustar à tela respeita o mínimo", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "Tamanho definido aqui.");
  await page.setViewportSize({ width: 1440, height: 900 });
  await comRpcsDoFlow(page);
  await page.goto("/fluxos?modo=criacao");
  await expect(page.getByTestId("fluxo-canvas")).toHaveAttribute("data-modo", "edicao", {
    timeout: 30_000,
  });
  await expect(page.getByTestId("fluxo-no").first()).toBeVisible({ timeout: 15_000 });

  const zoomAtual = async () =>
    Number.parseInt(((await page.getByTestId("fluxo-zoom").textContent()) ?? "0").replace("%", ""));
  await expect.poll(zoomAtual).toBeGreaterThanOrEqual(60);

  const area = (await page.locator(".react-flow").boundingBox())!;
  const gatilho = (await page
    .locator('[data-testid="fluxo-no"][data-tipo="gatilho"]')
    .first()
    .boundingBox())!;
  expect(gatilho.x).toBeGreaterThanOrEqual(area.x - 1);
  expect(gatilho.y).toBeGreaterThanOrEqual(area.y - 1);
  expect(gatilho.x + gatilho.width).toBeLessThanOrEqual(area.x + area.width + 1);
  expect(gatilho.y + gatilho.height).toBeLessThanOrEqual(area.y + area.height + 1);
  expect(area.height).toBeLessThanOrEqual(900);

  await page.getByRole("button", { name: "Ajustar à tela" }).click();
  await expect.poll(zoomAtual).toBeGreaterThanOrEqual(60);

  await page.getByRole("button", { name: "Organizar" }).click();
  await expect.poll(zoomAtual).toBeGreaterThanOrEqual(60);
  await expect(page.getByText("Alterações não salvas")).toBeVisible();
  await page.getByTestId("fluxo-no").first().click();
  await expect(page.getByRole("button", { name: "Focar no passo selecionado" })).toBeEnabled();
});

test("desktop (1440px): o canvas abre legível, clique duplo edita e a lista foca o passo", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "Tamanho definido aqui.");
  await page.setViewportSize({ width: 1440, height: 900 });
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(`${error.name}: ${error.message}`));
  await comRpcsDoFlow(page);
  await page.goto("/fluxos?modo=criacao");

  const canvas = page.getByTestId("fluxo-canvas");
  await expect(canvas).toHaveAttribute("data-modo", "edicao", { timeout: 30_000 });
  await expect(page.getByTestId("fluxo-no").first()).toBeVisible({ timeout: 15_000 });

  const zoomAtual = async () =>
    Number.parseInt(((await page.getByTestId("fluxo-zoom").textContent()) ?? "0").replace("%", ""));
  const dentroDoCanvas = async (locator: ReturnType<typeof page.getByTestId>) => {
    const area = await page.locator(".react-flow").boundingBox();
    const caixa = await locator.boundingBox();
    expect(area, "área do canvas").not.toBeNull();
    expect(caixa, "caixa do passo").not.toBeNull();
    return (
      caixa!.x >= area!.x - 1 &&
      caixa!.y >= area!.y - 1 &&
      caixa!.x + caixa!.width <= area!.x + area!.width + 1 &&
      caixa!.y + caixa!.height <= area!.y + area!.height + 1
    );
  };

  // 1. Abre legível (nunca menor que 60%) e com o gatilho à vista; o quadro não é uma faixa vazia.
  await expect.poll(zoomAtual).toBeGreaterThanOrEqual(60);
  const gatilho = page.locator('[data-testid="fluxo-no"][data-tipo="gatilho"]').first();
  expect(await dentroDoCanvas(gatilho), "gatilho à vista ao abrir").toBe(true);
  const alturaCanvas = (await page.locator(".react-flow").boundingBox())!.height;
  expect(alturaCanvas).toBeLessThanOrEqual(900);

  // O mini-mapa só aparece quando o fluxo não cabe na tela; Ajustar à tela respeita a escala mínima.
  await page.getByRole("button", { name: "Ajustar à tela" }).click();
  await expect.poll(zoomAtual).toBeGreaterThanOrEqual(60);

  // 2. A lista de passos seleciona e foca o passo no canvas.
  const alternar = page.getByTestId("fluxo-lista-alternar");
  if ((await alternar.getAttribute("aria-pressed")) !== "true") await alternar.click();
  const lista = page.getByTestId("fluxo-lista-passos");
  await expect(lista).toBeVisible();
  expect(await lista.getByTestId("fluxo-lista-passo").count()).toBeGreaterThan(10);
  await lista.getByTestId("fluxo-lista-passo").filter({ hasText: "Follow-up 72h" }).click();
  await expect(page.getByTestId("fluxo-painel").getByRole("heading")).toHaveText("Follow-up 72h");
  const alvo = page.getByTestId("fluxo-no").filter({ hasText: "Follow-up 72h" }).first();
  await expect(alvo).toHaveAttribute("data-selected", "true");
  await expect.poll(() => dentroDoCanvas(alvo)).toBe(true);

  // Botão "Focar no passo selecionado" também leva até o passo.
  await page.getByRole("button", { name: "Focar no passo selecionado" }).click();
  await expect.poll(() => dentroDoCanvas(alvo)).toBe(true);

  // 3. Clique duplo no passo abre o editor completo em gaveta larga.
  await page.getByTestId("fluxo-no").filter({ hasText: "Pagou?" }).first().dblclick();
  const editor = page.getByTestId("fluxo-editor-completo");
  await expect(editor).toBeVisible();
  expect((await editor.boundingBox())!.width).toBeGreaterThanOrEqual(600);
  await editor.getByLabel("Nome do passo").fill("Pagou de verdade?");
  await page.keyboard.press("Escape");
  await expect(editor).toHaveCount(0);
  await expect(page.getByText("Alterações não salvas")).toBeVisible();
  await page.getByRole("button", { name: "Desfazer" }).click();

  // Enter no passo selecionado também abre o editor; Delete pede confirmação antes de remover.
  await page.getByTestId("fluxo-no").filter({ hasText: "Pagou?" }).first().click();
  await page.keyboard.press("Enter");
  await expect(page.getByTestId("fluxo-editor-completo")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(page.getByTestId("fluxo-editor-completo")).toHaveCount(0);

  const antes = await page.getByTestId("fluxo-no").count();
  await page.getByTestId("fluxo-lista-passo").filter({ hasText: "Pagou?" }).click();
  await page.keyboard.press("Delete");
  const confirmar = page.getByRole("alertdialog");
  await expect(confirmar).toBeVisible();
  await confirmar.getByRole("button", { name: "Cancelar" }).click();
  await expect(confirmar).toHaveCount(0);
  expect(await page.getByTestId("fluxo-no").count()).toBe(antes);

  // 4. Organizar quebra o fluxo em linhas e o canvas reabre legível.
  await page.getByRole("button", { name: "Organizar" }).click();
  await expect.poll(zoomAtual).toBeGreaterThanOrEqual(60);
  await expect(page.getByText("Alterações não salvas")).toBeVisible();

  expect(errors, "erros de página").toEqual([]);
});

test("celular (375px): só lista de passos e painel, sem canvas editável", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop-chromium", "Tamanho definido aqui.");
  await page.setViewportSize({ width: 375, height: 812 });
  await comRpcsDoFlow(page);
  await page.goto("/fluxos");
  await expect(page.getByTestId("fluxo-canvas")).toHaveAttribute("data-modo", "visualizacao", {
    timeout: 30_000,
  });
  await expect(page.getByRole("list", { name: "Passos do Flow" })).toBeVisible();
  await expect(page.locator(".react-flow")).toHaveCount(0);
  await expect(page.getByTestId("fluxo-lista-alternar")).toHaveCount(0);
  await expect(page.getByTestId("fluxo-controles")).toHaveCount(0);
});
