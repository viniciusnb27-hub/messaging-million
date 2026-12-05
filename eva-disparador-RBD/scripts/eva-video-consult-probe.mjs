#!/usr/bin/env node
// Teste diário da consulta por vídeo (entrar, fila e sala) com alerta se falhar. Roda na VPS por
// systemd (deploy/systemd/eva-video-probe.*). Usa um paciente de TESTE do dono; nunca cria conta
// nem PIN. As credenciais ficam só em /etc/eva/video-probe.env (fora do repositório).
//
// Variáveis: EVA_PROBE_CPF, EVA_PROBE_PIN (paciente de teste com cortesia ativa),
// EVA_PROBE_PATIENT_URL (padrão https://app.mobimedical.com.br),
// EVA_PROBE_ALERT_URL (opcional: URL interna que envia o aviso ao WhatsApp do dono; JSON {text}),
// EVA_MONITOR_STATE_DIR (padrão /var/lib/eva-monitor).
// Sem EVA_PROBE_CPF/PIN o teste sai com código 3 ("não configurado") e não alerta.
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";
import {
  alertText,
  cancelOpenEmergency,
  decideProbe,
} from "./lib/video-consult-probe-decision.mjs";

const base = (process.env.EVA_PROBE_PATIENT_URL ?? "https://app.mobimedical.com.br").replace(
  /\/$/,
  "",
);
const cpf = process.env.EVA_PROBE_CPF ?? "";
const pin = process.env.EVA_PROBE_PIN ?? "";
const alertUrl = process.env.EVA_PROBE_ALERT_URL ?? "";
const stateDir = process.env.EVA_MONITOR_STATE_DIR ?? "/var/lib/eva-monitor";
const stateFile = join(stateDir, "video-consult-probe.json");

async function previousState() {
  try {
    return JSON.parse(await readFile(stateFile, "utf8"));
  } catch {
    return {};
  }
}

async function runSteps() {
  const results = [];
  const { chromium } = await import("@playwright/test");
  const browser = await chromium.launch({ args: ["--no-sandbox"] });
  let page = null;
  let queueClicked = false;
  try {
    page = await (await browser.newContext({ viewport: { width: 375, height: 812 } })).newPage();
    page.setDefaultTimeout(30_000);
    // 1) entrar: CPF + PIN no portal.
    try {
      await page.goto(`${base}/cliente/entrar`, { waitUntil: "domcontentloaded" });
      await page.getByLabel(/CPF/i).first().fill(cpf);
      await page.getByLabel(/PIN/i).first().fill(pin);
      await page.getByRole("button", { name: /^entrar$/i }).click();
      await page.waitForURL(/\/cliente\/saude/);
      results.push({ step: "entrar", ok: true });
    } catch (e) {
      results.push({ step: "entrar", ok: false, detail: String(e?.message ?? e).slice(0, 200) });
      return results;
    }
    // 2) fila: iniciar o pronto atendimento e chegar na espera. Não fala com médico.
    try {
      queueClicked = true;
      await page
        .getByRole("button", { name: /pronto atendimento|iniciar atendimento|falar com médico/i })
        .first()
        .click();
      await page
        .getByText(/fila|aguarde|aguardando|sua vez/i)
        .first()
        .waitFor();
      results.push({ step: "fila", ok: true });
    } catch (e) {
      results.push({ step: "fila", ok: false, detail: String(e?.message ?? e).slice(0, 200) });
      return results;
    }
    // 3) sala: o link da sala de vídeo abre (iframe ou página) sem erro de carregamento.
    try {
      await page
        .locator("iframe[src*='http'], a[href*='http'][target='_blank']")
        .first()
        .waitFor({ timeout: 60_000 });
      results.push({ step: "sala", ok: true });
    } catch (e) {
      results.push({ step: "sala", ok: false, detail: String(e?.message ?? e).slice(0, 200) });
    }
  } finally {
    // Não deixa consulta fantasma na fila: cancela o que o teste abriu (idempotente).
    if (page && queueClicked) {
      const cancel = await cancelOpenEmergency(page);
      if (cancel === "falhou") console.error("video_probe_cancel_unconfirmed");
    }
    await browser.close();
  }
  return results;
}

const configured = Boolean(cpf && pin);
const before = await previousState();
const results = configured
  ? await runSteps().catch((e) => [
      { step: "entrar", ok: false, detail: String(e?.message ?? e).slice(0, 200) },
    ])
  : [];
const now = new Date();
const decision = decideProbe({ configured, results, previousStatus: before.status });

await mkdir(stateDir, { recursive: true });
// Falha repetida avisa uma vez por dia; recuperação avisa sempre.
const sameDay =
  before.alertedAt && before.alertedAt.slice(0, 10) === now.toISOString().slice(0, 10);
const shouldAlert =
  decision.alert && !(decision.status === "falhou" && before.status === "falhou" && sameDay);
const state = {
  status: decision.status,
  failedStep: decision.failedStep ?? null,
  checked_at: now.toISOString(),
  alertedAt: shouldAlert ? now.toISOString() : (before.alertedAt ?? null),
};
await writeFile(`${stateFile}.tmp`, JSON.stringify(state) + "\n");
await rename(`${stateFile}.tmp`, stateFile);

if (shouldAlert && alertUrl) {
  await fetch(alertUrl, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ text: alertText(decision, now) }),
    signal: AbortSignal.timeout(15_000),
  }).catch(() => console.error("video_probe_alert_unconfirmed"));
}
console.log(
  `EVA consulta por vídeo: ${decision.status}${decision.failedStep ? ` (${decision.failedStep})` : ""}`,
);
process.exit(decision.exitCode);
