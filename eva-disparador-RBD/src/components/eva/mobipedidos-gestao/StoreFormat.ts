import type { MobiPedidosPlanCode } from "@/lib/eva/mobipedidos-backoffice";

export const NO_DATA = "sem dado";
export const USAGE_WARN_PCT = 80;

export type Tone = "neutral" | "info" | "success" | "warning" | "danger";

const PLAN_LABELS: Record<MobiPedidosPlanCode, string> = {
  FREE: "Grátis",
  COMPLETO: "Completo",
  IA: "Com IA",
};

export function planLabel(plan: MobiPedidosPlanCode | null | undefined) {
  return plan ? (PLAN_LABELS[plan] ?? plan) : NO_DATA;
}

export function planTone(plan: MobiPedidosPlanCode | null | undefined): Tone {
  if (plan === "IA") return "info";
  if (plan === "COMPLETO") return "success";
  return "neutral";
}

export function provisionLabel(status: string | null) {
  if (status === "applied") return "Aplicado";
  if (status === "pending") return "Pendente";
  if (status === "failed") return "Falhou";
  return status ?? NO_DATA;
}

export function provisionTone(status: string | null): Tone {
  if (status === "applied") return "success";
  if (status === "pending") return "warning";
  if (status === "failed") return "danger";
  return "neutral";
}

export type UsageLevel = "ok" | "warn" | "over" | "none";

/** Uso do mês (igual ao SQL): só o plano FREE alerta; "warn" a partir de 80% do limite, "over" ao atingi-lo. */
export function usageLevel(
  used: number,
  limit: number | null,
  planCode: string | null,
): UsageLevel {
  if (limit === null || limit <= 0) return "none";
  if (planCode !== "FREE") return "ok";
  if (used >= limit) return "over";
  if ((used / limit) * 100 >= USAGE_WARN_PCT) return "warn";
  return "ok";
}

export function usagePercent(used: number, limit: number | null) {
  if (limit === null || limit <= 0) return 0;
  return Math.min(100, Math.round((used / limit) * 100));
}

function parse(value: string | null | undefined) {
  if (!value) return null;
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date;
}

export function formatDateTime(value: string | null | undefined) {
  const date = parse(value);
  if (!date) return NO_DATA;
  return new Intl.DateTimeFormat("pt-BR", {
    dateStyle: "short",
    timeStyle: "short",
    timeZone: "America/Sao_Paulo",
  }).format(date);
}

export function formatDay(value: string | null | undefined) {
  const date = parse(value);
  if (!date) return NO_DATA;
  return new Intl.DateTimeFormat("pt-BR", {
    dateStyle: "short",
    timeZone: "America/Sao_Paulo",
  }).format(date);
}

/** Idade sem prefixo: "5 min", "3 horas", "2 dias". */
export function ageLabel(value: string | null | undefined, now = Date.now()) {
  const date = parse(value);
  if (!date) return NO_DATA;
  const minutes = Math.max(0, Math.floor((now - date.getTime()) / 60_000));
  if (minutes < 1) return "menos de 1 min";
  if (minutes < 60) return `${minutes} min`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return hours === 1 ? "1 hora" : `${hours} horas`;
  const days = Math.floor(hours / 24);
  return days === 1 ? "1 dia" : `${days} dias`;
}

/** "há 3 horas"; sem data → "sem dado". */
export function relativeTime(value: string | null | undefined, now = Date.now()) {
  const age = ageLabel(value, now);
  if (age === NO_DATA) return age;
  return age === "menos de 1 min" ? "agora há pouco" : `há ${age}`;
}

export const WEEKDAYS = ["Domingo", "Segunda", "Terça", "Quarta", "Quinta", "Sexta", "Sábado"];
