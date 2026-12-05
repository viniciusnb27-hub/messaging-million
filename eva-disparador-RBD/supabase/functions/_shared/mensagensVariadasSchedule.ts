import { formatoPermiteFollowup } from "./mensagensVariadas.ts";

export type JanelaEnvio = { inicio: string; fim: string };

const FUSO_EVA = "America/Sao_Paulo";

function partesLocais(at: Date): {
  ano: number;
  mes: number;
  dia: number;
  hora: number;
  minuto: number;
} {
  const partes = new Intl.DateTimeFormat("en-GB", {
    timeZone: FUSO_EVA,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(at);
  const ler = (tipo: string) => Number(partes.find((parte) => parte.type === tipo)?.value ?? 0);
  return {
    ano: ler("year"),
    mes: ler("month"),
    dia: ler("day"),
    hora: ler("hour"),
    minuto: ler("minute"),
  };
}

function minutoValido(valor: string): number | null {
  const match = /^(\d{2}):(\d{2})$/.exec(valor);
  if (!match) return null;
  const hora = Number(match[1]);
  const minuto = Number(match[2]);
  if (hora < 8 || hora > 20 || minuto > 59 || (hora === 20 && minuto > 0)) return null;
  return hora * 60 + minuto;
}

function janelasValidas(janelas: readonly JanelaEnvio[]): Array<[number, number]> {
  return janelas
    .map((janela): [number, number] | null => {
      const inicio = minutoValido(janela.inicio);
      const fim = minutoValido(janela.fim);
      return inicio !== null && fim !== null && fim > inicio ? [inicio, fim] : null;
    })
    .filter((janela): janela is [number, number] => janela !== null)
    .sort((a, b) => a[0] - b[0]);
}

function deslocamentoFuso(atUtc: Date): number {
  const local = partesLocais(atUtc);
  return Date.UTC(local.ano, local.mes - 1, local.dia, local.hora, local.minuto) - atUtc.getTime();
}

function utcParaHorarioLocal(
  data: { ano: number; mes: number; dia: number },
  minuto: number,
): Date {
  const hora = Math.floor(minuto / 60);
  const resto = minuto % 60;
  const aproximacao = new Date(Date.UTC(data.ano, data.mes - 1, data.dia, hora, resto));
  let utc = new Date(aproximacao.getTime() - deslocamentoFuso(aproximacao));
  const ajuste = deslocamentoFuso(utc);
  if (ajuste !== deslocamentoFuso(aproximacao)) utc = new Date(aproximacao.getTime() - ajuste);
  return utc;
}

/** Devolve agora dentro de uma janela ou o próximo início, sempre no horário de São Paulo. */
export function proximoHorarioDeSegmento(at: Date, janelas: readonly JanelaEnvio[]): Date {
  const validas = janelasValidas(janelas);
  const horarios =
    validas.length > 0 ? validas : janelasValidas([{ inicio: "08:00", fim: "20:00" }]);
  const local = partesLocais(at);
  const minutoAtual = local.hora * 60 + local.minuto;
  const aberta = horarios.find(([inicio, fim]) => minutoAtual >= inicio && minutoAtual < fim);
  if (aberta) return at;
  const proximaHoje = horarios.find(([inicio]) => inicio > minutoAtual);
  if (proximaHoje) return utcParaHorarioLocal(local, proximaHoje[0]);
  const diaUtc = new Date(Date.UTC(local.ano, local.mes - 1, local.dia + 1));
  const diaSeguinte = {
    ano: diaUtc.getUTCFullYear(),
    mes: diaUtc.getUTCMonth() + 1,
    dia: diaUtc.getUTCDate(),
  };
  return utcParaHorarioLocal(diaSeguinte, horarios[0][0]);
}

/** Ajusta uma tentativa proativa à janela geral, útil também para follow-ups de 24h/72h. */
export function proximaJanelaProativa(at: Date, janelas?: readonly JanelaEnvio[]): Date {
  return proximoHorarioDeSegmento(at, janelas ?? []);
}

/**
 * Horário do follow-up de uma abertura variada, ou null quando não há follow-up: no formato 8
 * ("Saudação, depois quem fala"), quem não responde não recebe mais nada.
 */
export function agendarFollowupVariado(
  formato: number | null | undefined,
  enviadoEm: Date,
  horas: 24 | 72,
  janelas?: readonly JanelaEnvio[],
): Date | null {
  if (!formatoPermiteFollowup(formato)) return null;
  return proximaJanelaProativa(new Date(enviadoEm.getTime() + horas * 3_600_000), janelas);
}
