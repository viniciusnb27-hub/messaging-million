import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import {
  DEFAULTS,
  RECEITA_BY_CNPJ_SQL,
  createPacer,
  inOffPeak,
  ifoodFicha,
  mapPorte,
  parseCheckResponse,
  simulateCheckConfiguration,
  receitaUpdate,
  firstNameOf,
  fetchReceita,
  SOCIO_ADMIN_SQL,
  reviewStep,
  runChipStep,
  scoreStep,
  uazapiCheck,
  uazapiConnected,
  validateChips,
} from "../../deploy/infrastructure/llm-node/lead-data-api/whatsapp-check.mjs";

const dir = "deploy/infrastructure/llm-node/lead-data-api";
const chip = {
  id: "chk-1",
  label: "Chip 1",
  baseUrl: "https://yatta.uazapi.com",
  token: "token-do-chip-1",
};
const goodChip = { ...chip, finalidade: "checagem" };

describe("chips de checagem (nunca os de venda)", () => {
  it("aceita só chip declarado como de checagem, em https do UAZAPI", () => {
    expect(validateChips([goodChip], {})[0]).toMatchObject({
      id: "chk-1",
      baseUrl: "https://yatta.uazapi.com",
    });
    expect(() => validateChips([{ ...goodChip, finalidade: "venda" }], {})).toThrow(
      "check_chip_not_dedicated",
    );
    expect(() => validateChips([{ ...chip }], {})).toThrow("check_chip_not_dedicated");
  });
  it("simulação valida chips sem abrir banco nem chamar provedor", () => {
    expect(simulateCheckConfiguration([goodChip], {})).toEqual({
      chips: 1,
      databaseWrites: 0,
      providerCalls: 0,
    });
    expect(() => simulateCheckConfiguration([{ ...goodChip, finalidade: "venda" }], {})).toThrow(
      "check_chip_not_dedicated",
    );
  });
  it("recusa endereço fora do UAZAPI, sem https ou com credencial na URL, salvo host liberado", () => {
    for (const baseUrl of [
      "http://yatta.uazapi.com",
      "https://evil.example.com",
      "https://u:p@yatta.uazapi.com",
      "https://yatta.uazapi.com/?x=1",
    ])
      expect(() => validateChips([{ ...goodChip, baseUrl }], {})).toThrow("check_chips_invalid");
    expect(
      validateChips([{ ...goodChip, baseUrl: "https://uaz.interno.example" }], {
        LEAD_BASE_CHECK_ALLOWED_HOSTS: "uaz.interno.example",
      } as never),
    ).toHaveLength(1);
  });
  it("recusa chip repetido, token curto e o token de um chip de venda (lista de hashes)", () => {
    expect(() => validateChips([goodChip, { ...goodChip, id: "chk-2" }], {})).toThrow(
      "check_chips_invalid",
    );
    expect(() => validateChips([goodChip, { ...goodChip }], {})).toThrow("check_chips_invalid");
    expect(() => validateChips([{ ...goodChip, token: "curto" }], {})).toThrow(
      "check_chips_invalid",
    );
    expect(() => validateChips([{ ...goodChip, id: "x y" }], {})).toThrow("check_chips_invalid");
    const hash = createHash("sha256").update(goodChip.token).digest("hex");
    expect(() =>
      validateChips([goodChip], { LEAD_BASE_SALES_TOKEN_SHA256: hash } as never),
    ).toThrow("check_chip_is_sales_chip");
    expect(() => validateChips([], {})).toThrow("check_chips_invalid");
  });
});

describe("ritmo adaptativo", () => {
  const T = 1_000_000;
  it("começa conservador: 50 números por minuto, lotes de 10, um lote a cada ~12 s", () => {
    const pacer = createPacer();
    expect(pacer.state.rate).toBe(50);
    expect(pacer.config.batchSize).toBe(10);
    expect(pacer.delayMs(() => 0.5)).toBe(12_000);
    expect(pacer.delayMs(() => 0)).toBe(9_600);
    expect(pacer.delayMs(() => 1)).toBe(14_400);
  });
  it("sobe devagar: só depois de 20 lotes sem erro, 10%, e no máximo uma vez a cada 10 minutos", () => {
    const pacer = createPacer();
    for (let i = 0; i < 19; i += 1) pacer.ok(T + i);
    expect(pacer.state.rate).toBe(50);
    pacer.ok(T + 20);
    expect(pacer.state.rate).toBe(55);
    for (let i = 0; i < 40; i += 1) pacer.ok(T + 30 + i);
    expect(pacer.state.rate).toBe(55); // ainda dentro dos 10 minutos
    for (let i = 0; i < 20; i += 1) pacer.ok(T + 11 * 60_000 + i);
    expect(pacer.state.rate).toBe(61);
  });
  it("nunca passa do teto configurado", () => {
    const pacer = createPacer({ startPerMin: 100, maxPerMin: 105 });
    let t = T;
    for (let round = 0; round < 10; round += 1) {
      t += 11 * 60_000;
      for (let i = 0; i < 20; i += 1) pacer.ok(t);
    }
    expect(pacer.state.rate).toBe(105);
    expect(createPacer({ startPerMin: 500, maxPerMin: 120 }).state.rate).toBe(120);
  });
  it("429 corta o ritmo pela metade e pausa pelo Retry-After (ou 1 minuto, dobrando)", () => {
    const pacer = createPacer();
    pacer.rateLimited(T, 0);
    expect(pacer.state.rate).toBe(25);
    expect(pacer.state.status).toBe("pausado");
    expect(pacer.state.pausedUntil).toBe(T + 60_000);
    expect(pacer.ready(T + 30_000)).toBe(false);
    expect(pacer.ready(T + 60_000)).toBe(true);
    expect(pacer.state.status).toBe("ativo");
    pacer.rateLimited(T + 70_000, 300);
    expect(pacer.state.pausedUntil).toBe(T + 70_000 + 300_000);
    expect(pacer.state.lastError).toBe("limite_429");
  });
  it("a pausa nunca passa de 30 minutos e o ritmo nunca cai abaixo do mínimo", () => {
    const pacer = createPacer();
    for (let i = 0; i < 10; i += 1) pacer.rateLimited(T, 100_000);
    expect(pacer.state.pausedUntil - T).toBeLessThanOrEqual(30 * 60_000);
    expect(pacer.state.rate).toBe(DEFAULTS.minPerMin);
  });
  it("falha corta 30% e pausa 2 minutos por falha seguida; sucesso zera a sequência", () => {
    const pacer = createPacer();
    pacer.failure(T, "http_500");
    expect(pacer.state.rate).toBe(35);
    expect(pacer.state.pausedUntil).toBe(T + 120_000);
    pacer.failure(T + 200_000, "http_500");
    expect(pacer.state.pausedUntil).toBe(T + 200_000 + 240_000);
    expect(pacer.ready(T + 500_000)).toBe(true);
    pacer.ok(T + 500_000);
    expect(pacer.state.failureStreak).toBe(0);
  });
  it("desconectado vai ao ritmo mínimo e só volta depois que o status confirma", () => {
    const pacer = createPacer();
    pacer.disconnected(T);
    expect(pacer.state).toMatchObject({ status: "desconectado", rate: 10 });
    expect(pacer.ready(T + 5 * 60_000)).toBe(false);
    expect(pacer.ready(T + 10 * 60_000)).toBe(true);
    expect(pacer.state.status).toBe("desconectado");
    pacer.reconnected();
    expect(pacer.state.status).toBe("ativo");
  });
});

describe("cliente da UAZAPI (/chat/check)", () => {
  const json = (status: number, body: unknown, headers: Record<string, string> = {}) =>
    new Response(typeof body === "string" ? body : JSON.stringify(body), { status, headers });
  it("casa o resultado pelo número consultado; sem resposta ou com erro vira falha, não 'sem WhatsApp'", () => {
    const out = parseCheckResponse(
      ["5541999991111", "5541999992222", "5541999993333", "5541999994444"],
      [
        { query: "5541999991111", isInWhatsapp: true, jid: "x" },
        { query: "5541999992222", isInWhatsapp: false },
        { query: "5541999993333", error: "timeout" },
      ],
    );
    expect(out.map((r: { active: boolean | null }) => r.active)).toEqual([true, false, null, null]);
  });
  it("manda o token no cabeçalho, só os números no corpo, e nenhuma mensagem", async () => {
    const fetchImpl = vi.fn(async () =>
      json(200, [{ query: "5541999991111", isInWhatsapp: true }]),
    );
    const out = await uazapiCheck({
      chip,
      numbers: ["5541999991111"],
      fetchImpl: fetchImpl as never,
    });
    expect(out).toMatchObject({ kind: "ok" });
    const [url, init] = fetchImpl.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("https://yatta.uazapi.com/chat/check");
    expect(init.method).toBe("POST");
    expect((init.headers as Record<string, string>).token).toBe("token-do-chip-1");
    expect(JSON.parse(String(init.body))).toEqual({ numbers: ["5541999991111"] });
    expect(init.redirect).toBe("error");
  });
  it("classifica 429 (com Retry-After), desconexão, erro de servidor, resposta ruim e rede", async () => {
    const run = (res: () => Response | Promise<Response>) =>
      uazapiCheck({ chip, numbers: ["5541999991111"], fetchImpl: (async () => res()) as never });
    expect(
      await run(() => json(429, { error: "rate limit exceeded" }, { "retry-after": "7" })),
    ).toEqual({ kind: "rate_limited", retryAfter: 7 });
    expect(await run(() => json(401, { error: "No active session" }))).toEqual({
      kind: "disconnected",
    });
    expect(await run(() => json(500, { error: "WhatsApp client is not connected" }))).toEqual({
      kind: "disconnected",
    });
    expect(await run(() => json(500, { error: "boom" }))).toEqual({
      kind: "error",
      code: "http_500",
    });
    expect(await run(() => json(200, "não é json"))).toEqual({
      kind: "error",
      code: "resposta_invalida",
    });
    expect(await run(() => Promise.reject(new Error("ECONNRESET 10.0.0.5")))).toEqual({
      kind: "error",
      code: "rede_ou_tempo",
    });
  });
  it("confere o status da instância antes de voltar a checar", async () => {
    const ok = async () => json(200, { instance: { status: "connected" } });
    const down = async () => json(200, { instance: { status: "disconnected" } });
    expect(await uazapiConnected({ chip, fetchImpl: ok as never })).toBe(true);
    expect(await uazapiConnected({ chip, fetchImpl: down as never })).toBe(false);
    expect(await uazapiConnected({ chip, fetchImpl: (async () => json(401, {})) as never })).toBe(
      false,
    );
  });
});

function fakeStore(batches: Array<Array<{ id: number; phone: string }>>) {
  const recorded: Array<[number, boolean | null]> = [];
  const released: number[][] = [];
  const saved: Array<{ status: string; rate: number }> = [];
  let next = 0;
  return {
    recorded,
    released,
    saved,
    store: {
      reserve: vi.fn(async () => batches[next++] ?? []),
      record: vi.fn(async (id: number, active: boolean | null) => {
        recorded.push([id, active]);
        return active !== null;
      }),
      release: vi.fn(async (ids: number[]) => {
        released.push(ids);
      }),
      saveChip: vi.fn(
        async (_chip: unknown, pacer: { state: { status: string; rate: number } }) => {
          saved.push({ status: pacer.state.status, rate: pacer.state.rate });
        },
      ),
    },
  };
}
const counters = () => ({ day: "", today: 0, delta: 0 });
const batch10 = Array.from({ length: 10 }, (_, i) => ({
  id: i + 1,
  phone: `55419999${String(10000 + i)}`,
}));

describe("um passo do chip", () => {
  const now = () => Date.parse("2026-10-28T12:00:00Z");
  const okResponse = (rows: Array<{ query: string; isInWhatsapp: boolean }>) =>
    (async () => new Response(JSON.stringify(rows), { status: 200 })) as never;

  it("grava o resultado de cada número e ajusta o ritmo", async () => {
    const { store, recorded } = fakeStore([batch10]);
    const pacer = createPacer();
    const fetchImpl = okResponse(
      batch10.map((b, i) => ({ query: b.phone, isInWhatsapp: i % 2 === 0 })),
    );
    const out = await runChipStep({
      chip,
      pacer,
      store: store as never,
      counters: counters(),
      fetchImpl,
      now,
      random: () => 0.5,
    });
    expect(out).toMatchObject({ outcome: "ok", saved: 10, waitMs: 12_000 });
    expect(recorded.filter(([, a]) => a === true)).toHaveLength(5);
    expect(recorded.filter(([, a]) => a === false)).toHaveLength(5);
  });
  it("429: devolve a reserva, não grava nada e pausa", async () => {
    const { store, recorded, released } = fakeStore([batch10]);
    const pacer = createPacer();
    const fetchImpl = (async () =>
      new Response("{}", { status: 429, headers: { "retry-after": "30" } })) as never;
    const out = await runChipStep({
      chip,
      pacer,
      store: store as never,
      counters: counters(),
      fetchImpl,
      now,
    });
    expect(out.outcome).toBe("429");
    expect(recorded).toHaveLength(0);
    expect(released[0]).toEqual(batch10.map((b) => b.id));
    expect(pacer.state.rate).toBe(25);
    expect(pacer.state.status).toBe("pausado");
    // Pausado: o passo seguinte nem chama o provedor.
    const calls = vi.fn(fetchImpl);
    const again = await runChipStep({
      chip,
      pacer,
      store: store as never,
      counters: counters(),
      fetchImpl: calls as never,
      now,
    });
    expect(again.outcome).toBe("pausado");
    expect(calls).not.toHaveBeenCalled();
  });
  it("desconexão: devolve a reserva e marca o chip como desconectado", async () => {
    const { store, released } = fakeStore([batch10]);
    const pacer = createPacer();
    const fetchImpl = (async () =>
      new Response('{"error":"No active session"}', { status: 401 })) as never;
    const out = await runChipStep({
      chip,
      pacer,
      store: store as never,
      counters: counters(),
      fetchImpl,
      now,
    });
    expect(out.outcome).toBe("desconectado");
    expect(pacer.state.status).toBe("desconectado");
    expect(released).toHaveLength(1);
  });
  it("muitos números sem resposta contam como falha e reduzem o ritmo", async () => {
    const { store, recorded } = fakeStore([batch10]);
    const pacer = createPacer();
    const fetchImpl = okResponse(
      batch10.slice(0, 5).map((b) => ({ query: b.phone, isInWhatsapp: true })),
    );
    await runChipStep({ chip, pacer, store: store as never, counters: counters(), fetchImpl, now });
    expect(recorded.filter(([, a]) => a === null)).toHaveLength(5);
    expect(pacer.state.rate).toBe(35);
    expect(pacer.state.lastError).toBe("numeros_com_erro");
  });
  it("respeita o teto diário do chip", async () => {
    const { store } = fakeStore([batch10]);
    const pacer = createPacer({ maxPerDay: 5 });
    const c = { day: "2026-10-28", today: 5, delta: 0 };
    const fetchImpl = vi.fn();
    const out = await runChipStep({
      chip,
      pacer,
      store: store as never,
      counters: c,
      fetchImpl: fetchImpl as never,
      now,
    });
    expect(out.outcome).toBe("teto_diario");
    expect(fetchImpl).not.toHaveBeenCalled();
    expect(store.reserve).not.toHaveBeenCalled();
  });
  it("sem ninguém na fila não chama o provedor", async () => {
    const { store } = fakeStore([]);
    const fetchImpl = vi.fn();
    const out = await runChipStep({
      chip,
      pacer: createPacer(),
      store: store as never,
      counters: counters(),
      fetchImpl: fetchImpl as never,
      now,
    });
    expect(out.outcome).toBe("sem_fila");
    expect(fetchImpl).not.toHaveBeenCalled();
  });
});

describe("a Receita vence o iFood", () => {
  it("lê somente a validade do e-mail da Receita, sem devolver o endereço", () => {
    expect(RECEITA_BY_CNPJ_SQL).toContain("e.correio_eletronico ~*");
    expect(RECEITA_BY_CNPJ_SQL).toContain("as email_valido");
    expect(RECEITA_BY_CNPJ_SQL).not.toContain("e.correio_eletronico,");
  });
  const row = {
    id: 1,
    name: "Loja iFood",
    cnpj_digits: "11111111000111",
    phone: "(41) 99999-1234",
    city: "Curitiba",
    state_code: "pr",
    base_em: "2024-09-01",
  };
  const receita = {
    cnpj_digits: "11111111000111",
    situacao_cadastral: "02",
    nome_fantasia: "PADARIA RECEITA",
    razao_social: "PADARIA LTDA",
    cnae_fiscal_principal: "5611203",
    uf: "PR",
    cidade: "CURITIBA",
    porte_empresa: "01",
    abertura: "2015-03-10",
    socios: 2,
    mei: false,
    email_valido: true,
    ddd1: "41",
    telefone1: "998887766",
  };
  it("com CNPJ ativo, nome, cidade, UF e atividade vêm da Receita; o iFood é só marca", () => {
    expect(ifoodFicha(row, receita)).toMatchObject({
      nome: "PADARIA RECEITA",
      cidade: "CURITIBA",
      uf: "PR",
      cnae: "5611203",
      temIfood: true,
      situacaoAtiva: true,
      dadosReceita: true,
      ifoodBaseEm: "2024-09-01",
    });
  });
  it("sem correspondência ativa na Receita, a ficha entra inativa (não é checada e cai para P3)", () => {
    const sem = ifoodFicha(row, undefined);
    expect(sem).toMatchObject({
      nome: "Loja iFood",
      situacaoAtiva: false,
      dadosReceita: false,
      temIfood: true,
      cnae: "",
    });
    expect(ifoodFicha(row, { ...receita, situacao_cadastral: "08" })).toMatchObject({
      situacaoAtiva: false,
      nome: "Loja iFood",
    });
  });
  it("sem celular do iFood usa o da Receita, só se estiver ativa", () => {
    const semFone = { ...row, phone: "(41) 3333-4444" };
    expect(ifoodFicha(semFone, receita)?.telefone).toBe("5541998887766");
    expect(ifoodFicha(semFone, undefined)).toBeNull();
  });
  it("porte, abertura e sócios vêm da Receita; CNPJ que ela não conhece mais dá baixa", () => {
    expect(mapPorte(true, "05")).toBe("mei");
    expect(mapPorte(false, "01")).toBe("me");
    expect(mapPorte(false, "03")).toBe("epp");
    expect(mapPorte(false, "05")).toBe("demais");
    expect(mapPorte(false, "00")).toBeNull();
    expect(receitaUpdate("11111111000111", receita)).toMatchObject({
      ativa: true,
      porte: "me",
      abertura: "2015-03-10",
      socios: 2,
      emailValido: true,
    });
    expect(receitaUpdate("11111111000111", { ...receita, situacao_cadastral: "04" }).ativa).toBe(
      false,
    );
    expect(receitaUpdate("11111111000111", undefined)).toMatchObject({ ativa: false, porte: null });
  });
  it("guarda o nome fantasia e o primeiro nome do sócio só nos não-MEI, só com letras", () => {
    expect(receitaUpdate("11111111000111", { ...receita, primeiro_nome: "Marcia" })).toMatchObject({
      nomeFantasia: "PADARIA RECEITA",
      primeiroNome: "Marcia",
    });
    expect(
      receitaUpdate("11111111000111", { ...receita, mei: true, primeiro_nome: "Marcia" }),
    ).toMatchObject({ primeiroNome: null });
    expect(
      receitaUpdate("11111111000111", { ...receita, primeiro_nome: "Jo4o" }).primeiroNome,
    ).toBeNull();
    expect(receitaUpdate("11111111000111", receita).razaoSocial).toBe("PADARIA LTDA");
    expect(SOCIO_ADMIN_SQL).toContain("identificador_socio = '2'");
    expect(SOCIO_ADMIN_SQL).toContain("qualificacao_socio = '49'");
    expect(firstNameOf("MARCIA DE SOUZA")).toBe("Marcia");
    expect(firstNameOf("J0AO SILVA")).toBeNull();
    expect(firstNameOf("")).toBeNull();
  });
  it("busca o sócio-administrador só dos não-MEI e segue sem ele se a consulta falhar", async () => {
    const query = vi.fn(async (sql: string) => {
      if (sql.includes("qualificacao_socio"))
        return { rows: [{ cnpj_basico: "11111111", nome_socio: "MARCIA DE SOUZA" }] };
      return {
        rows: [
          { ...receita, cnpj_basico: "11111111", mei: false },
          { ...receita, cnpj_digits: "22222222000122", cnpj_basico: "22222222", mei: true },
        ],
      };
    });
    const out = await fetchReceita({ query } as never, ["11111111000111", "22222222000122"]);
    expect(out.rows.map((r: { primeiro_nome: string | null }) => r.primeiro_nome)).toEqual([
      "Marcia",
      null,
    ]);
    expect(query.mock.calls[1][1]).toEqual([["11111111"]]);
    const broken = vi.fn(async (sql: string) => {
      if (sql.includes("qualificacao_socio")) throw new Error("coluna inexistente");
      return { rows: [{ ...receita, cnpj_basico: "11111111", mei: false }] };
    });
    const warn = vi.fn();
    const ok = await fetchReceita({ query: broken } as never, ["11111111000111"], warn);
    expect(ok.rows[0].primeiro_nome).toBeNull();
    expect(warn).toHaveBeenCalledTimes(1);
  });
});

describe("manutenção fora do pico", () => {
  it("a janela 22-6 vale na noite, em horário de Brasília, e vira a meia-noite", () => {
    expect(inOffPeak(Date.parse("2026-10-28T01:30:00Z"))).toBe(true); // 22:30 em Brasília
    expect(inOffPeak(Date.parse("2026-10-28T06:00:00Z"))).toBe(true); // 03:00
    expect(inOffPeak(Date.parse("2026-10-28T09:00:00Z"))).toBe(false); // 06:00
    expect(inOffPeak(Date.parse("2026-10-28T15:00:00Z"))).toBe(false); // 12:00
    expect(inOffPeak(Date.parse("2026-10-28T15:00:00Z"), "9-18")).toBe(true);
    expect(inOffPeak(Date.parse("2026-10-28T15:00:00Z"), "lixo")).toBe(false);
  });
  const store = (
    state: Record<string, unknown>,
    products = [{ key: "mobimedical", version: 2 }],
  ) => {
    const saved: Array<[string, Record<string, unknown>]> = [];
    return {
      saved,
      store: {
        activeProducts: vi.fn(async () => products),
        getState: vi.fn(async () => ({ ...state })),
        setState: vi.fn(async (key: string, value: Record<string, unknown>) => {
          saved.push([key, value]);
        }),
        scoreBatch: vi.fn(async (_p: string, after: number, limit: number) => ({
          last: after + limit,
          count: limit,
        })),
      },
    };
  };
  const NOW = Date.parse("2026-10-28T03:00:00Z");
  it("calcula a nota em lote pequeno, a partir do cursor, e guarda o cursor", async () => {
    const { store: s, saved } = store({
      cursor: 1000,
      version: 2,
      startedAt: new Date(NOW - 3600_000).toISOString(),
    });
    const done = await scoreStep({ store: s as never, now: () => NOW, batch: 500 });
    expect(done).toBe(500);
    expect(s.scoreBatch).toHaveBeenCalledWith("mobimedical", 1000, 500);
    expect(saved[0][1]).toMatchObject({ cursor: 1500, version: 2 });
  });
  it("pesos novos (versão nova) recomeçam do início, sempre aos poucos", async () => {
    const { store: s, saved } = store({
      cursor: 90_000,
      version: 1,
      startedAt: new Date(NOW - 3600_000).toISOString(),
    });
    await scoreStep({ store: s as never, now: () => NOW, batch: 500 });
    expect(s.scoreBatch).toHaveBeenCalledWith("mobimedical", 0, 500);
    expect(saved[0][1]).toMatchObject({ cursor: 500, version: 2 });
  });
  it("refaz a nota uma vez por semana e não faz nada quando o lote vem vazio", async () => {
    const old = new Date(NOW - 8 * 24 * 3600_000).toISOString();
    const { store: s } = store({ cursor: 5, version: 2, startedAt: old });
    await scoreStep({ store: s as never, now: () => NOW, batch: 10 });
    expect(s.scoreBatch).toHaveBeenCalledWith("mobimedical", 0, 10);
    const empty = store({ cursor: 5, version: 2, startedAt: new Date(NOW - 1000).toISOString() });
    empty.store.scoreBatch = vi.fn(async (_p: string, after: number) => ({
      last: after,
      count: 0,
    }));
    expect(await scoreStep({ store: empty.store as never, now: () => NOW })).toBe(0);
    expect(empty.saved[0][1]).toMatchObject({ cursor: 5 });
    expect(empty.saved[0][1].finishedAt).toBeTruthy();
  });
  it("a revisão na Receita confere um lote pequeno e dá baixa em quem a Receita não tem mais", async () => {
    const updates: Array<{ cnpj: string; ativa: boolean }> = [];
    const s = {
      listToReview: vi.fn(async () => ["11111111000111", "22222222000122"]),
      updateReceita: vi.fn(async (u: { cnpj: string; ativa: boolean }) => {
        updates.push(u);
      }),
    };
    const roPool = {
      query: vi.fn(async () => ({
        rows: [
          {
            cnpj_digits: "11111111000111",
            situacao_cadastral: "02",
            porte_empresa: "01",
            mei: false,
            socios: 1,
            abertura: "2020-01-01",
          },
        ],
      })),
    };
    expect(await reviewStep({ store: s as never, roPool: roPool as never, batch: 200 })).toBe(2);
    expect(updates).toEqual([
      expect.objectContaining({ cnpj: "11111111000111", ativa: true }),
      expect.objectContaining({ cnpj: "22222222000122", ativa: false }),
    ]);
    s.listToReview.mockResolvedValueOnce([]);
    expect(await reviewStep({ store: s as never, roPool: roPool as never })).toBe(0);
  });
});

describe("o job é desligado por padrão", () => {
  it("sem LEAD_BASE_CHECK_ENABLED ele sai na hora, sem tocar em banco nem em chip", () => {
    const run = spawnSync(process.execPath, [`${dir}/whatsapp-check-job.mjs`], {
      env: {
        PATH: process.env.PATH ?? "",
        LEAD_BASE_DSN: "postgresql://x",
        LEAD_BASE_CHECK_CHIPS_FILE: "/nao/existe",
      },
      encoding: "utf8",
    });
    expect(run.status).toBe(0);
    expect(run.stdout).toContain("lead_base_check_disabled");
  });
  it("ligado sem arquivo de chips válido, recusa e não conecta em nada", () => {
    const run = spawnSync(process.execPath, [`${dir}/whatsapp-check-job.mjs`], {
      env: {
        PATH: process.env.PATH ?? "",
        LEAD_BASE_CHECK_ENABLED: "true",
        LEAD_BASE_CHECK_CHIPS_FILE: "/nao/existe",
      },
      encoding: "utf8",
    });
    expect(run.status).toBe(1);
    expect(run.stdout).toContain("lead_base_check_chips_invalid");
  });
  it("o código nunca envia mensagem nem escreve dado pessoal em log", () => {
    const source = readFileSync(`${dir}/whatsapp-check.mjs`, "utf8");
    const job = readFileSync(`${dir}/whatsapp-check-job.mjs`, "utf8");
    expect(source).not.toMatch(/\/send\/|\/message\/|sendText/i);
    expect(source).toContain("/chat/check");
    expect(source).not.toMatch(/console\./);
    expect(job).not.toMatch(/console\.(log|error|warn)\([^)]*(phone|telefone|token|row)/i);
  });
});
