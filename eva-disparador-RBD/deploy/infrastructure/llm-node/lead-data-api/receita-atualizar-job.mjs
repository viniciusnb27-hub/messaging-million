/**
 * Atualização mensal da base da Receita no Cofre. DESLIGADO por padrão: só roda com
 * RECEITA_ATUALIZAR_ENABLED=true. `--plano` só consulta (mês, arquivos, disco) e não grava nada.
 *
 * Roda na VPS, no host, de madrugada, com baixa prioridade (nice/ionice nos processos do host,
 * um arquivo por vez, pausa entre arquivos). Cron sugerido (a coordenação instala, não este repo):
 *   0 2 5 * * flock -n /tmp/eva-receita.lock nice -n 19 ionice -c3 node <caminho>/receita-atualizar-job.mjs
 *
 * Fluxo (ver create-receita-atualizacao.sql, que precisa estar aplicado antes):
 *   1. descobre o mês mais recente da Receita (ou RECEITA_MES) e confere o espaço em disco;
 *   2. baixa um ZIP por vez, descompacta em fluxo (iconv LATIN1->UTF-8) para o COPY, apaga o ZIP;
 *      cada arquivo vira uma transação (ledger receita_carga.arquivo) => retomável;
 *   3. cria os índices, valida contagens mínimas contra as tabelas atuais;
 *   4. registra em eva_base.receita_saida os CNPJs que deixaram de estar ativos (100 lotes);
 *   5. troca atômica por rename (receita_carga.trocar) e descarta as *_antigo
 *      (RECEITA_MANTER_ANTIGO=true mantém).
 * Nunca toca em public.receita_* antes do passo 5. Falha em qualquer passo = nada trocado; rodar de
 * novo continua de onde parou. Falta de disco aborta.
 *
 * Ambiente: RECEITA_SHARE_TOKEN (token público do compartilhamento da Receita), RECEITA_BASE_URL,
 * RECEITA_MES (AAAA-MM), RECEITA_WORKDIR, RECEITA_PG_DATA_DIR, EVA_COFRE_CONTAINER,
 * RECEITA_PAUSA_S (5), RECEITA_RESERVA_GB (15), RECEITA_MANTER_ANTIGO.
 */
import { spawn, execFile } from "node:child_process";
import { mkdirSync, rmSync, existsSync } from "node:fs";
import { promisify } from "node:util";
import {
  avaliarDisco,
  discoSuficienteParaArquivo,
  listarZips,
  mesValido,
  prefixosLote,
  selecionarArquivos,
  ultimoMes,
  validarContagens,
} from "./receita-atualizar-lib.mjs";

const run = promisify(execFile);
const GB = 1024 ** 3;
const env = process.env;
const CONTAINER = env.EVA_COFRE_CONTAINER || "yatta-cofre-postgres-1";
const BASE_URL = (
  env.RECEITA_BASE_URL || "https://arquivos.receitafederal.gov.br/public.php/webdav"
).replace(/\/$/, "");
const TOKEN = env.RECEITA_SHARE_TOKEN || "YggdBLfdninEJX9";
const WORKDIR = env.RECEITA_WORKDIR || "/var/tmp/eva-receita";
const PG_DATA_DIR =
  env.RECEITA_PG_DATA_DIR || "/var/lib/docker/volumes/yatta-cofre_postgres_data/_data";
const PAUSA_MS = Math.max(0, Number(env.RECEITA_PAUSA_S ?? 5)) * 1000;
const RESERVA = Math.max(1, Number(env.RECEITA_RESERVA_GB ?? 15)) * GB;
const LOW = ["nice", "-n", "19", "ionice", "-c3"];

const log = (event, extra = {}) =>
  console.log(JSON.stringify({ at: new Date().toISOString(), event, ...extra }));
const dormir = (ms) => new Promise((r) => setTimeout(r, ms));

function psqlArgs(extra = []) {
  return [
    "exec",
    "-i",
    CONTAINER,
    "sh",
    "-c",
    'psql -U "${POSTGRES_USER:-postgres}" -d mega_data -v ON_ERROR_STOP=1 -At "$@"',
    "psql",
    ...extra,
  ];
}

/** SQL pela entrada padrão do psql do container; devolve a saída. */
async function sql(texto, { timeout = "30min" } = {}) {
  const script = `set statement_timeout = '${timeout}';\nset lock_timeout = '30s';\n${texto}\n`;
  return new Promise((resolve, reject) => {
    const p = spawn("docker", psqlArgs(), { stdio: ["pipe", "pipe", "pipe"] });
    let out = "";
    let err = "";
    p.stdout.on("data", (d) => (out += d));
    p.stderr.on("data", (d) => (err += d));
    p.on("close", (code) =>
      code === 0
        ? resolve(out.trim())
        : reject(new Error(`psql ${code}: ${err.trim().slice(0, 500)}`)),
    );
    p.stdin.end(script);
  });
}

async function numero(consulta, opcoes) {
  const saida = await sql(consulta, opcoes);
  return Number(saida.split("\n").pop());
}

async function propfind(caminho) {
  const { stdout } = await run(
    "curl",
    [
      "-fsS",
      "--max-time",
      "60",
      "-u",
      `${TOKEN}:`,
      "-X",
      "PROPFIND",
      "-H",
      "Depth: 1",
      `${BASE_URL}/${caminho}`,
    ],
    { maxBuffer: 16 * 1024 * 1024 },
  );
  return stdout;
}

async function livreBytes() {
  const { stdout } = await run("df", ["-B1", "--output=avail", PG_DATA_DIR]);
  return Number(stdout.trim().split("\n").pop());
}

/** curl -> disco, descompacta, converte e entrega ao COPY; apaga o ZIP no fim. */
async function carregarZip(mes, arquivo) {
  const destino = `${WORKDIR}/${mes}`;
  mkdirSync(destino, { recursive: true });
  const zip = `${destino}/${arquivo.nome}`;
  const baixar = [
    "curl",
    "-fsS",
    "-L",
    "--retry",
    "10",
    "--retry-all-errors",
    "--retry-delay",
    "10",
    "--connect-timeout",
    "30",
    "-C",
    "-",
    "-u",
    `${TOKEN}:`,
    "-o",
    zip,
    `${BASE_URL}/${mes}/${arquivo.nome}`,
  ];
  await run(LOW[0], [...LOW.slice(1), ...baixar], { timeout: 6 * 3600 * 1000 });
  const copy = `\\copy receita_carga.raw_${arquivo.tabela} from stdin with (format csv, delimiter ';')`;
  // Cada nome vem validado (A-Za-z0-9_.-) e o mês por mesValido: vão como argumento, nunca em shell.
  const cmd =
    'set -o pipefail; nice -n 19 ionice -c3 unzip -p "$1" | nice -n 19 iconv -f LATIN1 -t UTF-8 | docker "${@:2}"';
  await new Promise((resolve, reject) => {
    const p = spawn("bash", ["-c", cmd, "carga", zip, ...psqlArgs(["-c", copy])], {
      stdio: ["ignore", "ignore", "pipe"],
    });
    let err = "";
    p.stderr.on("data", (d) => (err += d));
    p.on("close", (code) =>
      code === 0
        ? resolve()
        : reject(new Error(`copy ${arquivo.nome} (${code}): ${err.trim().slice(0, 400)}`)),
    );
  });
  rmSync(zip, { force: true });
}

async function contagemAtual() {
  const out = await sql(
    `select relname, reltuples::bigint from pg_class where relnamespace = 'public'::regnamespace and relname in ('receita_estabelecimentos','receita_empresas','receita_simples','receita_municipios');
select 'ativos', count(*) from public.receita_estabelecimentos where situacao_cadastral = '02';`,
    { timeout: "20min" },
  );
  return mapaContagem(out);
}

function mapaContagem(out) {
  const m = {};
  for (const linha of out.split("\n")) {
    const [nome, valor] = linha.split("|");
    m[nome.replace(/^receita_/, "")] = Number(valor);
  }
  return m;
}

async function contagemNova() {
  const out = await sql(
    `select tabela, sum(linhas) from receita_carga.arquivo group by tabela;
select 'ativos', count(*) from receita_carga.receita_estabelecimentos where situacao_cadastral = '02';`,
    { timeout: "20min" },
  );
  return mapaContagem(out);
}

async function main() {
  const plano = process.argv.includes("--plano");
  if (!plano && env.RECEITA_ATUALIZAR_ENABLED !== "true") {
    log("receita_atualizar_disabled");
    return;
  }
  const mes = env.RECEITA_MES || ultimoMes(await propfind(""));
  if (!mesValido(mes)) throw new Error(`mês inválido: ${mes}`);
  const arquivos = selecionarArquivos(listarZips(await propfind(`${mes}/`)));
  if (!arquivos.length) throw new Error(`nenhum arquivo em ${mes}`);

  const tamanhoAtual = await numero(
    `select sum(pg_total_relation_size(c.oid)) from pg_class c where c.relnamespace = 'public'::regnamespace and c.relname in ('receita_estabelecimentos','receita_empresas','receita_simples','receita_municipios');`,
  );
  const disco = avaliarDisco({
    livreBytes: await livreBytes(),
    tabelasAtuaisBytes: tamanhoAtual,
    maiorZipBytes: Math.max(...arquivos.map((a) => a.bytes)),
    reservaBytes: RESERVA,
  });
  log("receita_plano", {
    mes,
    arquivos: arquivos.length,
    zipGB: +(arquivos.reduce((s, a) => s + a.bytes, 0) / GB).toFixed(2),
    disco: {
      ok: disco.ok,
      livreGB: +(disco.livreBytes / GB).toFixed(1),
      necessarioGB: +(disco.necessario / GB).toFixed(1),
    },
  });
  if (plano) return;
  if (!disco.ok) throw new Error("disco insuficiente para a troca: abortado antes de baixar");

  if ((await sql("select to_regproc('receita_carga.trocar') is not null;")) !== "t")
    throw new Error("aplique create-receita-atualizacao.sql antes");
  const estado = await sql(`select mes || ' ' || estado from receita_carga.execucao;`);
  const [mesExec, estadoExec] = estado ? estado.split(" ") : [];
  if (mesExec && mesExec >= mes && estadoExec === "trocado")
    return log("receita_ja_atualizada", { mes: mesExec });
  // Sobra de uma troca anterior (mês passado): libera o espaço antes de começar.
  await sql(
    `drop table if exists public.receita_estabelecimentos_antigo, public.receita_empresas_antigo, public.receita_simples_antigo, public.receita_municipios_antigo;`,
    { timeout: "10min" },
  );
  if (mesExec && mesExec !== mes && estadoExec !== "trocado") {
    log("receita_carga_abandonada_descartada", { mesExec });
    await sql("select receita_carga.limpar();");
  } else if (mesExec && mesExec !== mes) {
    await sql("select receita_carga.limpar();");
  }
  await sql(`select receita_carga.preparar();
insert into receita_carga.execucao (id, mes, estado) values (1, '${mes}', 'carregando')
on conflict (id) do update set estado = case when receita_carga.execucao.estado in ('carregando','abortado') then 'carregando' else receita_carga.execucao.estado end, atualizado_em = now();`);

  if (existsSync(WORKDIR) === false) mkdirSync(WORKDIR, { recursive: true });
  try {
    const feitos = new Set(
      (await sql(`select arquivo from receita_carga.arquivo where mes = '${mes}';`))
        .split("\n")
        .filter(Boolean),
    );
    for (const a of arquivos) {
      if (feitos.has(a.nome)) continue;
      if (!discoSuficienteParaArquivo({ livreBytes: await livreBytes(), zipBytes: a.bytes }))
        throw new Error(`disco acabando antes de ${a.nome}: abortado`);
      await sql(`truncate receita_carga.raw_${a.tabela};`);
      await carregarZip(mes, a);
      const linhas = await sql(
        `select receita_carga.carregar_arquivo('${a.tabela}', '${mes}', '${a.nome}');`,
        { timeout: "2h" },
      );
      log("receita_arquivo_ok", { arquivo: a.nome, linhas: Number(linhas) });
      await dormir(PAUSA_MS);
    }
    await sql(`update receita_carga.execucao set estado = 'indexando', atualizado_em = now();`);
    await sql(
      `set maintenance_work_mem = '512MB'; set max_parallel_maintenance_workers = 1; select receita_carga.indexar();`,
      { timeout: "3h" },
    );
    await sql(
      `analyze receita_carga.receita_estabelecimentos; analyze receita_carga.receita_empresas; analyze receita_carga.receita_simples; analyze receita_carga.receita_municipios;`,
      { timeout: "1h" },
    );

    const novo = await contagemNova();
    const atual = await contagemAtual();
    const validacao = validarContagens({ novo, atual });
    log("receita_validacao", { novo, atual, ...validacao });
    if (!validacao.ok) {
      await sql(
        `update receita_carga.execucao set estado = 'abortado', detalhe = jsonb_build_object('falhas', '${validacao.falhas.join("; ").replace(/'/g, "")}'), atualizado_em = now();`,
      );
      throw new Error(`validação reprovou, nada trocado: ${validacao.falhas.join("; ")}`);
    }
    await sql(`update receita_carga.execucao set estado = 'validado', atualizado_em = now();`);

    let saidas = 0;
    for (const p of prefixosLote()) {
      saidas += Number(
        await sql(`select receita_carga.registrar_saidas('${mes}', '${p}');`, { timeout: "30min" }),
      );
      await dormir(Math.min(PAUSA_MS, 2000));
    }
    log("receita_saidas_registradas", { mes, saidas });

    await sql(`select receita_carga.trocar('${mes}');`, { timeout: "5min" });
    log("receita_trocada", { mes });
    if (env.RECEITA_MANTER_ANTIGO !== "true") {
      await sql(
        `drop table if exists public.receita_estabelecimentos_antigo, public.receita_empresas_antigo, public.receita_simples_antigo, public.receita_municipios_antigo;`,
        { timeout: "10min" },
      );
      log("receita_antigo_descartado");
    }
    rmSync(`${WORKDIR}/${mes}`, { recursive: true, force: true });
  } catch (erro) {
    log("receita_retomavel", { mes, dica: "rodar de novo continua do último arquivo concluído" });
    throw erro;
  }
}

main().catch((erro) => {
  log("receita_atualizar_falhou", { motivo: String(erro?.message ?? erro).slice(0, 600) });
  process.exitCode = 1;
});
