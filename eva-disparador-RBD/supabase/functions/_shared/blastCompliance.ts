// Disparo em massa seguro para os chips (S5). Puro: sem Deno, sem rede, para o blast-processor
// e os testes decidirem igual.
//
// O que está aqui:
//   * spintax {a|b|c} e escolha de variação sem repetir o texto recente do mesmo chip;
//   * primeira mensagem: identificação da empresa, saída fácil ("responda SAIR") e tamanho curto;
//   * ritmo humano: intervalo aleatório entre envios, com pausas de "atenção" ocasionais, e
//     espera mínima por chip (nenhum chip dispara em rajada);
//   * janela dura de 8h às 20h (horário de Brasília), mesmo que a campanha tenha janela maior.
//
// A decisão de pausar um chip por reputação (resposta caiu, descadastro/denúncia subiu) é do
// banco (private.eva_chip_reputation_decide); o processador só consome o resultado.

import { paceSecondsPerMessage } from "./blastDeviceRotation.ts";

export const OPENING_MAX_CHARS = 320;
export const OPT_OUT_FOOTER = "Para não receber mais, responda SAIR.";
export const HARD_WINDOW_START_MINUTES = 8 * 60;
export const HARD_WINDOW_END_MINUTES = 20 * 60;
export const HARD_WINDOW_TIMEZONE = "America/Sao_Paulo";
/** Quantos textos recentes cada chip lembra para não repetir. */
export const RECENT_OPENINGS_PER_CHIP = 6;

export const PAUSE_CODE_MESSAGE_INVALID = "message_invalid";
export const PAUSE_CODE_LGPD_BASIS = "lgpd_basis_missing";
export const MESSAGE_OPENING_INVALID =
  "A mensagem de abertura precisa ser curta (até 320 caracteres) e identificar a empresa. Corrija e retome.";
export const MESSAGE_LGPD_BASIS_MISSING =
  "Falta registrar a base legal (LGPD) desta campanha. Registre e retome.";

type Random = () => number;
type Pick = (options: string[]) => string;

// ── Spintax ──────────────────────────────────────────────────────────────────────────────

const SPINTAX_GROUP = /\{([^{}]*\|[^{}]*)\}/;

/**
 * Expande {a|b|c} (inclusive aninhado) escolhendo uma opção por grupo. Chaves sem barra
 * ({{variavel}}, {texto}) ficam como estão. `pick` é injetável para testes e para medir o
 * texto mais longo possível.
 */
export function expandSpintax(
  text: string,
  pick: Pick = (options) => options[Math.floor(Math.random() * options.length)],
): string {
  let current = text;
  // Teto de segurança: um texto malformado nunca prende o processador.
  for (let guard = 0; guard < 200; guard++) {
    const match = SPINTAX_GROUP.exec(current);
    if (!match) return current;
    const options = match[1].split("|");
    current =
      current.slice(0, match.index) +
      (pick(options) ?? "") +
      current.slice(match.index + match[0].length);
  }
  return current;
}

/** Quantas combinações o texto tem (1 sem spintax). Limitado para não estourar. */
export function spintaxVariantCount(text: string): number {
  const cap = 1_000_000;
  const count = (value: string): number => {
    const match = SPINTAX_GROUP.exec(value);
    if (!match) return 1;
    const options = match[1].split("|");
    let total = 0;
    for (const option of options) {
      total += count(
        value.slice(0, match.index) + option + value.slice(match.index + match[0].length),
      );
      if (total >= cap) return cap;
    }
    return total;
  };
  return count(text);
}

const longestOption: Pick = (options) =>
  options.reduce((best, option) => (option.length > best.length ? option : best), "");

// ── Texto da primeira mensagem ───────────────────────────────────────────────────────────

export function normalizeForMatch(value: string): string {
  return value.toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "").replace(/\s+/g, " ").trim();
}

/** O texto já ensina a sair? Só vale a palavra SAIR (a que o descadastro automático entende). */
export function hasOptOutInstruction(text: string): boolean {
  return /\bsair\b/.test(normalizeForMatch(text));
}

export function mentionsCompany(text: string, companyName: string | null | undefined): boolean {
  const company = normalizeForMatch(companyName ?? "");
  if (!company) return false;
  return normalizeForMatch(text).includes(company);
}

export type OpeningContext = {
  agentName?: string | null;
  companyName?: string | null;
  maxChars?: number;
};

export type OpeningIssue = "empty" | "too_long" | "no_company_identification";

export type ComposedOpening = {
  text: string;
  issues: OpeningIssue[];
  addedIdentification: boolean;
  addedExit: boolean;
};

const GREETING =
  /^(?:oi|ola|olá|bom dia|boa tarde|boa noite|e ai|eai)(?=[\s,!.?]|$)[^.!?\n]*[.!?]?/i;

function identificationLine(agentName: string, companyName: string): string {
  return agentName ? `Aqui é ${agentName}, da ${companyName}.` : `Aqui é da ${companyName}.`;
}

/**
 * Garante o que toda abertura fria precisa: quem está falando (empresa) e como sair. Não
 * mexe no resto do texto. O que não dá para consertar sozinho (vazio, longo, empresa
 * desconhecida) volta em `issues`.
 */
export function composeOpening(raw: string, context: OpeningContext = {}): ComposedOpening {
  const maxChars = context.maxChars ?? OPENING_MAX_CHARS;
  const company = (context.companyName ?? "").trim();
  const agent = (context.agentName ?? "").trim();
  let text = raw
    .replace(/[ \t]+/g, " ")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
  const issues: OpeningIssue[] = [];
  if (!text) return { text, issues: ["empty"], addedIdentification: false, addedExit: false };

  let addedIdentification = false;
  if (!mentionsCompany(text, company)) {
    if (company) {
      const line = identificationLine(agent, company);
      const greeting = GREETING.exec(text);
      text = greeting
        ? `${greeting[0].trim()} ${line} ${text.slice(greeting[0].length).trim()}`.trim()
        : `${line} ${text}`;
      addedIdentification = true;
    } else {
      issues.push("no_company_identification");
    }
  }

  let addedExit = false;
  if (!hasOptOutInstruction(text)) {
    text = `${text}\n\n${OPT_OUT_FOOTER}`;
    addedExit = true;
  }
  if (text.length > maxChars) issues.push("too_long");
  return { text, issues, addedIdentification, addedExit };
}

/** Confere todos os modelos (no pior caso de spintax) antes de a campanha rodar. */
export function lintOpeningTemplates(
  templates: string[],
  context: OpeningContext = {},
): { ok: boolean; issues: OpeningIssue[] } {
  const found = new Set<OpeningIssue>();
  if (templates.length === 0) found.add("empty");
  for (const template of templates) {
    const worst = expandSpintax(substituteVariables(template, context), longestOption);
    for (const issue of composeOpening(worst, context).issues) found.add(issue);
  }
  return { ok: found.size === 0, issues: [...found] };
}

/** Texto usado no lugar de {{cidade}} quando o contato não tem cidade. */
export const CIDADE_PADRAO = "sua região";

/** Cidade do contato em metadata (cidade, municipio ou city); vazio quando não há. */
export function cidadeDoContato(
  metadata: Record<string, unknown> | null | undefined,
): string | null {
  for (const key of ["cidade", "municipio", "city"]) {
    const value = metadata?.[key];
    if (typeof value === "string" && value.trim()) return value.trim();
  }
  return null;
}

export function substituteVariables(
  template: string,
  context: OpeningContext & { contactName?: string | null; cidade?: string | null },
): string {
  return template
    .replace(/\{\{nome_contato\}\}/g, context.contactName?.trim() || "")
    .replace(/\{\{nome_agente\}\}/g, context.agentName?.trim() || "")
    .replace(/\{\{empresa\}\}/g, context.companyName?.trim() || "")
    .replace(/\{\{cidade\}\}/g, context.cidade?.trim() || CIDADE_PADRAO);
}

// ── Variação sem repetir texto idêntico ──────────────────────────────────────────────────

/** Hash simples (FNV-1a 32 bits) do texto normalizado: serve para lembrar, não para segurança. */
export function textFingerprint(text: string): string {
  const value = normalizeForMatch(text);
  let hash = 0x811c9dc5;
  for (let index = 0; index < value.length; index++) {
    hash ^= value.charCodeAt(index);
    hash = Math.imul(hash, 0x01000193);
  }
  return (hash >>> 0).toString(16).padStart(8, "0");
}

export type RenderedOpening = {
  variationIndex: number;
  text: string;
  fingerprint: string;
  issues: OpeningIssue[];
  /** true quando, mesmo depois de tentar de novo, saiu igual a um texto recente do chip. */
  repeated: boolean;
};

/**
 * Escolhe um modelo (preferindo um diferente do último), expande o spintax, completa
 * identificação e saída e confere que o texto final não é igual a um dos recentes do chip.
 */
export function renderOpening(input: {
  templates: string[];
  context: OpeningContext & { contactName?: string | null; cidade?: string | null };
  recentFingerprints?: ReadonlySet<string>;
  lastVariationIndex?: number | null;
  random?: Random;
  attempts?: number;
}): RenderedOpening | null {
  const templates = input.templates.filter((template) => template.trim().length > 0);
  if (templates.length === 0) return null;
  const random = input.random ?? Math.random;
  const recent = input.recentFingerprints ?? new Set<string>();
  const attempts = Math.max(1, input.attempts ?? 8);
  let last: RenderedOpening | null = null;
  for (let attempt = 0; attempt < attempts; attempt++) {
    let variationIndex = Math.floor(random() * templates.length);
    if (
      templates.length > 1 &&
      input.lastVariationIndex !== null &&
      input.lastVariationIndex !== undefined &&
      variationIndex === input.lastVariationIndex
    ) {
      variationIndex =
        (variationIndex + 1 + Math.floor(random() * (templates.length - 1))) % templates.length;
    }
    const expanded = expandSpintax(
      substituteVariables(templates[variationIndex], input.context),
      (options) => options[Math.floor(random() * options.length)],
    );
    const composed = composeOpening(expanded, input.context);
    const fingerprint = textFingerprint(composed.text);
    last = {
      variationIndex,
      text: composed.text,
      fingerprint,
      issues: composed.issues,
      repeated: recent.has(fingerprint),
    };
    if (!last.repeated) return last;
  }
  return last;
}

/** Memória curta por chip (vive o quanto a instância viver; ajuda, não é garantia). */
export function rememberOpening(
  memory: Map<string, string[]>,
  deviceId: string,
  fingerprint: string,
  limit: number = RECENT_OPENINGS_PER_CHIP,
): void {
  const list = memory.get(deviceId) ?? [];
  list.push(fingerprint);
  while (list.length > limit) list.shift();
  memory.set(deviceId, list);
}

// ── Ritmo humano ─────────────────────────────────────────────────────────────────────────

const MAX_PAUSE_MS = 15 * 60_000;

/**
 * Dá cara humana a uma espera base (ms): de 0,6x a 1,7x ao acaso e, em 5% das vezes, uma
 * pausa de "atenção" de 3x a 6x. Nunca abaixo de 5 s, nunca acima de 15 min.
 */
export function humanizeDelayMs(baseMs: number, random: Random = Math.random): number {
  const base = Number.isFinite(baseMs) ? Math.max(0, baseMs) : 45_000;
  const factor = random() < 0.05 ? 3 + random() * 3 : 0.6 + random() * 1.1;
  return Math.min(MAX_PAUSE_MS, Math.max(5_000, Math.round(base * factor)));
}

/** Espera até o próximo envio da campanha: ritmo do dono ÷ chips conectados, humanizado. */
export function humanPaceMs(
  intervalSeconds: number,
  connectedChips: number,
  random: Random = Math.random,
): number {
  return humanizeDelayMs(paceSecondsPerMessage(intervalSeconds, connectedChips) * 1000, random);
}

/**
 * Espera mínima entre dois envios do MESMO chip (ms): de 50% a 100% do intervalo do dono,
 * com piso de 15 s. É o que impede rajada quando o sorteio escolhe o mesmo chip duas vezes.
 */
export function chipCooldownMs(intervalSeconds: number, random: Random = Math.random): number {
  const interval = Number.isFinite(intervalSeconds) ? Math.max(5, intervalSeconds) : 45;
  return Math.max(15_000, Math.round(interval * 1000 * (0.5 + random() * 0.5)));
}

/** Chips que ainda estão no intervalo mínimo e quanto falta para o primeiro voltar (ms). */
export function coolingChips(
  deviceIds: string[],
  lastSentAt: ReadonlyMap<string, number>,
  cooldownMs: number,
  now: number,
): { cooling: Set<string>; nextReadyInMs: number | null } {
  const cooling = new Set<string>();
  let nextReadyInMs: number | null = null;
  for (const id of deviceIds) {
    const last = lastSentAt.get(id);
    if (last === undefined) continue;
    const remaining = last + cooldownMs - now;
    if (remaining > 0) {
      cooling.add(id);
      nextReadyInMs = nextReadyInMs === null ? remaining : Math.min(nextReadyInMs, remaining);
    }
  }
  return { cooling, nextReadyInMs };
}

// ── Janela dura 8h–20h ───────────────────────────────────────────────────────────────────

/** Minutos desde a meia-noite no fuso de Brasília. */
export function minutesInSaoPaulo(at: Date = new Date()): number {
  const parts = new Intl.DateTimeFormat("en-GB", {
    timeZone: HARD_WINDOW_TIMEZONE,
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(at);
  const hour = Number(parts.find((part) => part.type === "hour")?.value ?? "0");
  const minute = Number(parts.find((part) => part.type === "minute")?.value ?? "0");
  return hour * 60 + minute;
}

/** Dentro de 8h às 20h (Brasília)? Vale para toda campanha, qualquer que seja a janela dela. */
export function isInsideHardSendWindow(at: Date = new Date()): boolean {
  const minutes = minutesInSaoPaulo(at);
  return minutes >= HARD_WINDOW_START_MINUTES && minutes < HARD_WINDOW_END_MINUTES;
}

/**
 * Segundos até a janela dura abrir de novo (0 dentro dela). Precisão de minuto: o contato que
 * espera fora da janela volta a partir das 8h de Brasília, nunca antes.
 */
export function secondsUntilHardSendWindow(at: Date = new Date()): number {
  if (isInsideHardSendWindow(at)) return 0;
  const minutes = minutesInSaoPaulo(at);
  const waitMinutes =
    minutes < HARD_WINDOW_START_MINUTES
      ? HARD_WINDOW_START_MINUTES - minutes
      : 24 * 60 - minutes + HARD_WINDOW_START_MINUTES;
  return waitMinutes * 60 - at.getUTCSeconds();
}
