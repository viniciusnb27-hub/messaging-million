#!/usr/bin/env node
// E2E noturno das telas da Diretoria e do portal, em celular (Pixel 7) e desktop, na VPS.
// Roda os specs pelo wrapper isolado (nunca `playwright test` direto) e grava o relatório
// da manhã em PT-BR.
//
//   node scripts/qualidade/e2e-noturno.mjs [--saida /var/log/eva-e2e-noturno]
//
// Agendamento: scripts/qualidade/instalar-e2e-noturno.sh (não roda sozinho).
// Sai com 1 se algum teste falhou, para o cron/monitor avisar.

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const SPECS_NOTURNOS = [
  "tests/e2e/diretoria-layout.spec.ts",
  "tests/e2e/c-level-menu.spec.ts",
  "tests/e2e/design-system-v11.spec.ts",
  "tests/e2e/quality-a11y.spec.ts",
  "tests/e2e/patient-access-by-cpf.spec.ts",
  "tests/e2e/patient-self-registration.spec.ts",
  "tests/e2e/mobimedical-sale-journey.spec.ts",
];

const ANSI = new RegExp(String.fromCharCode(27) + "\\[[0-9;]*m", "g");

function coletar(suite, saida) {
  for (const spec of suite.specs ?? []) {
    for (const t of spec.tests ?? []) {
      const ultimo = t.results?.[t.results.length - 1];
      saida.push({
        arquivo: suite.file ?? spec.file ?? "",
        titulo: spec.title,
        projeto: t.projectName,
        status: ultimo?.status ?? t.status,
        erro: (ultimo?.error?.message ?? "").replace(ANSI, "").split("\n")[0].slice(0, 200),
      });
    }
  }
  for (const filha of suite.suites ?? []) coletar(filha, saida);
}

export function resumir(json) {
  const itens = [];
  for (const s of json.suites ?? []) coletar(s, itens);
  const falhas = itens.filter((i) => !["passed", "skipped"].includes(i.status));
  return {
    itens,
    falhas,
    total: itens.length,
    passaram: itens.filter((i) => i.status === "passed").length,
  };
}

export function montarRelatorio(resumo, data, duracaoMs) {
  const ok = resumo.falhas.length === 0;
  const L = [`# E2E noturno — ${data}`, ""];
  L.push(ok ? "**Resultado: tudo certo.**" : `**Resultado: ${resumo.falhas.length} falha(s).**`);
  L.push(
    "",
    `Testes: ${resumo.total}; passaram: ${resumo.passaram}; duração: ${Math.round(duracaoMs / 1000)} s.`,
  );
  L.push(
    "Cobertura: telas da Diretoria e do portal do paciente, em celular (Pixel 7) e desktop.",
    "",
  );
  if (!ok) {
    L.push("## O que falhou", "");
    for (const f of resumo.falhas)
      L.push(`- [${f.projeto}] ${f.titulo} (${f.arquivo}) — ${f.erro || f.status}`);
    L.push("");
  }
  return L.join("\n");
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const a = process.argv.slice(2);
  const saidaDir = a.includes("--saida") ? a[a.indexOf("--saida") + 1] : "e2e-noturno";
  const raiz = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
  const inicio = Date.now();
  const r = spawnSync(
    process.execPath,
    ["scripts/run-e2e-isolated.mjs", "--reporter=json", ...SPECS_NOTURNOS],
    {
      cwd: raiz,
      encoding: "utf8",
      maxBuffer: 256 * 1024 * 1024,
      env: { ...process.env, CI: "" },
    },
  );
  const data = new Date().toISOString().slice(0, 10);
  fs.mkdirSync(saidaDir, { recursive: true });
  let resumo;
  try {
    resumo = resumir(JSON.parse(r.stdout.slice(r.stdout.indexOf("{"))));
  } catch {
    resumo = {
      itens: [],
      total: 0,
      passaram: 0,
      falhas: [
        {
          projeto: "-",
          titulo: "A execução não gerou resultado",
          arquivo: "",
          erro: (r.stderr || "").split("\n").slice(-3).join(" ").slice(0, 200),
          status: "erro",
        },
      ],
    };
  }
  const destino = path.join(saidaDir, `${data}.md`);
  fs.writeFileSync(destino, montarRelatorio(resumo, data, Date.now() - inicio));
  console.log(`Relatório: ${destino} — ${resumo.falhas.length} falha(s)`);
  process.exit(resumo.falhas.length ? 1 : 0);
}
