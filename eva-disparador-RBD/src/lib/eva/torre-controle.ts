/**
 * Torre de controle (Diretoria → Sistema EVA → Saúde dos sistemas).
 *
 * Interpreta `eva_torre_controle_status()` em elos com estado honesto:
 * funciona · atenção · quebrado · sem dado. Só leitura e só contagens.
 */

export type TorreStatus = "funciona" | "atencao" | "quebrado" | "sem_dado";

export type TorreElo = {
  key: string;
  label: string;
  status: TorreStatus;
  /** Número-chave já formatado, ex.: "3 pendentes". */
  headline: string;
  detail?: string;
  /** Tela que destrava o elo. */
  href?: string;
  action?: string;
};

type Obj = Record<string, unknown>;

const STALE_SECONDS = 15 * 60;

function obj(value: unknown): Obj | null {
  return value && typeof value === "object" && !Array.isArray(value) ? (value as Obj) : null;
}
function num(value: unknown): number {
  const n = Number(value);
  return Number.isFinite(n) ? n : 0;
}
function readable(value: unknown): Obj | null {
  const o = obj(value);
  return o && !("erro" in o) ? o : null;
}

function semDado(key: string, label: string, href?: string, action?: string): TorreElo {
  return { key, label, status: "sem_dado", headline: "Sem leitura", href, action };
}

function age(seconds: unknown): string {
  const s = num(seconds);
  if (s < 60) return `${s} s`;
  if (s < 3600) return `${Math.round(s / 60)} min`;
  if (s < 86_400) return `${Math.round(s / 3600)} h`;
  return `${Math.round(s / 86_400)} d`;
}

function filaStatus(pendentes: number, maisAntigo: number): TorreStatus {
  if (pendentes === 0) return "funciona";
  return maisAntigo > STALE_SECONDS ? "quebrado" : "atencao";
}

/** Linha do WhatsApp transacional nos Ajustes: null = sem leitura. */
export function parseTransactionalTestMode(raw: unknown): boolean | null {
  const w = readable(obj(raw)?.whatsapp_transacional);
  return w && typeof w.test_mode === "boolean" ? w.test_mode : null;
}

export function composeTorre(raw: unknown): TorreElo[] {
  const root = obj(raw) ?? {};
  const elos: TorreElo[] = [];

  const wpp = readable(root.whatsapp_transacional);
  elos.push(
    wpp
      ? {
          key: "whatsapp_transacional",
          label: "WhatsApp transacional",
          status: wpp.test_mode === true ? "atencao" : "funciona",
          headline: wpp.test_mode === true ? "Modo teste ligado" : "Saindo de verdade",
          detail:
            wpp.test_mode === true ? "Cobranças e boas-vindas não saem para clientes." : undefined,
          href: "/sistema/ajustes",
          action: "Abrir Ajustes",
        }
      : semDado(
          "whatsapp_transacional",
          "WhatsApp transacional",
          "/sistema/ajustes",
          "Abrir Ajustes",
        ),
  );

  const avisos = readable(root.avisos);
  elos.push(
    avisos
      ? {
          key: "avisos",
          label: "Avisos internos",
          status: filaStatus(num(avisos.pendentes), num(avisos.mais_antigo_segundos)),
          headline: `${num(avisos.pendentes)} pendentes`,
          detail: num(avisos.pendentes)
            ? `mais antigo há ${age(avisos.mais_antigo_segundos)}`
            : undefined,
          href: "/sistema/ajustes",
          action: "Abrir Ajustes",
        }
      : semDado("avisos", "Avisos internos", "/sistema/ajustes", "Abrir Ajustes"),
  );

  const asaas = readable(root.asaas_inbox);
  elos.push(
    asaas
      ? {
          key: "asaas_inbox",
          label: "Eventos do Asaas",
          status: filaStatus(num(asaas.pendentes), num(asaas.mais_antigo_segundos)),
          headline: `${num(asaas.pendentes)} a processar`,
          detail: num(asaas.pendentes)
            ? `mais antigo há ${age(asaas.mais_antigo_segundos)}`
            : undefined,
          href: "/financeiro",
          action: "Abrir Financeiro",
        }
      : semDado("asaas_inbox", "Eventos do Asaas", "/financeiro", "Abrir Financeiro"),
  );

  const regua = readable(root.cobranca_regua);
  const ultimas = Array.isArray(regua?.ultimas) ? (regua.ultimas as Obj[]) : [];
  elos.push(
    regua
      ? {
          key: "cobranca_regua",
          label: "Régua de cobrança",
          status:
            num(regua.total) === 0
              ? "sem_dado"
              : ultimas.some((u) => u.status === "FAILED")
                ? "quebrado"
                : "funciona",
          headline: num(regua.total) === 0 ? "Nunca rodou" : `${num(regua.total)} mensagens`,
          detail:
            ultimas.map((u) => `${String(u.status)} · venc. ${String(u.vencimento)}`).join("; ") ||
            undefined,
          href: "/financeiro",
          action: "Abrir Financeiro",
        }
      : semDado("cobranca_regua", "Régua de cobrança", "/financeiro", "Abrir Financeiro"),
  );

  const fech = readable(root.fechamento);
  elos.push(
    fech
      ? {
          key: "fechamento",
          label: "Fechamento do mês",
          status: num(fech.fechamentos_mes) === 0 ? "sem_dado" : "funciona",
          headline:
            num(fech.fechamentos_mes) === 0
              ? "Nunca fechado"
              : `${num(fech.fechamentos_mes)} fechamentos`,
          detail: `${num(fech.controles_periodo)} controles de período`,
          href: "/financeiro/fechamento",
          action: "Abrir fechamento",
        }
      : semDado("fechamento", "Fechamento do mês", "/financeiro/fechamento", "Abrir fechamento"),
  );

  const chips = readable(root.chips);
  const conectados = num(chips?.conectados);
  const desconectados = num(chips?.desconectados);
  elos.push(
    chips
      ? {
          key: "chips",
          label: "Chips",
          status:
            conectados === 0
              ? desconectados === 0
                ? "sem_dado"
                : "quebrado"
              : desconectados > 0
                ? "atencao"
                : "funciona",
          headline: `${conectados} conectados · ${desconectados} desconectados`,
          detail: `${num(chips.membros_pool)} no grupo de chips`,
          href: "/devices",
          action: "Abrir Devices",
        }
      : semDado("chips", "Chips", "/devices", "Abrir Devices"),
  );

  const fluxos = readable(root.fluxos);
  elos.push(
    fluxos
      ? {
          key: "fluxos",
          label: "Fluxos",
          status:
            num(fluxos.publicados) === 0
              ? "sem_dado"
              : num(fluxos.execucoes) === 0
                ? "atencao"
                : "funciona",
          headline: `${num(fluxos.publicados)} publicados de ${num(fluxos.total_fluxos)}`,
          detail: `${num(fluxos.execucoes)} execuções`,
          href: "/fluxos",
          action: "Abrir Fluxos",
        }
      : semDado("fluxos", "Fluxos", "/fluxos", "Abrir Fluxos"),
  );

  const sup = readable(root.supervisor);
  elos.push(
    sup
      ? {
          key: "supervisor",
          label: "Supervisor",
          status: !sup.rodou_em ? "sem_dado" : num(sup.erros) > 0 ? "quebrado" : "funciona",
          headline: !sup.rodou_em
            ? "Nunca rodou"
            : `${num(sup.checks_run)} checagens, ${num(sup.erros)} erros`,
          detail: sup.rodou_em
            ? `última rodada ${new Date(String(sup.rodou_em)).toLocaleString("pt-BR")}`
            : undefined,
        }
      : semDado("supervisor", "Supervisor"),
  );

  const camp = readable(root.campanhas);
  elos.push(
    camp
      ? {
          key: "campanhas",
          label: "Campanhas",
          status: camp.politica_global_ligada === true ? "funciona" : "atencao",
          headline: `${num(camp.requested)} pedidas · ${num(camp.approved)} aprovadas · ${num(camp.draft)} rascunho`,
          detail:
            camp.politica_global_ligada === true
              ? "Disparo global liberado"
              : "Disparo global desligado",
          href: "/campaigns",
          action: "Abrir Campanhas",
        }
      : semDado("campanhas", "Campanhas", "/campaigns", "Abrir Campanhas"),
  );

  const flags = readable(root.disparos_flags);
  if (flags) {
    const ligadas = ["eva.disparo_seguro", "eva.queue_kernel"].map((k) => {
      const f = obj(flags[k]);
      return f ? f.padrao === true || num(f.empresas_ligadas) > 0 : false;
    });
    const n = ligadas.filter(Boolean).length;
    elos.push({
      key: "disparos_flags",
      label: "Flags de disparo",
      status: n === 2 ? "funciona" : n === 1 ? "atencao" : "sem_dado",
      headline: `${n} de 2 ligadas`,
      detail: "eva.disparo_seguro e eva.queue_kernel",
      href: "/sistema/ajustes",
      action: "Abrir Ajustes",
    });
  } else {
    elos.push(semDado("disparos_flags", "Flags de disparo", "/sistema/ajustes", "Abrir Ajustes"));
  }
  return elos;
}
