import type { FieldPosition } from "@/lib/eva/vender/campo-client";
import type { FieldLeadNoteResult } from "@/lib/eva/vender/campo-client";
import type { VisitStatus } from "@/lib/eva/vender/contract";

export const AVISO_POSICAO = "Usamos sua posição só durante a missão.";

/** Pede a posição ao aparelho; qualquer falha ou recusa vira `null` (o check-in segue sem ela). */
export function requestPosition(timeoutMs = 8000): Promise<FieldPosition | null> {
  return new Promise((resolve) => {
    if (typeof navigator === "undefined" || !navigator.geolocation) return resolve(null);
    navigator.geolocation.getCurrentPosition(
      (pos) => resolve({ lat: pos.coords.latitude, lng: pos.coords.longitude }),
      () => resolve(null),
      { enableHighAccuracy: false, timeout: timeoutMs, maximumAge: 60_000 },
    );
  });
}

/** Status que o vendedor marca em um toque ("Agendada" é só o ponto de partida). */
export const VISIT_STATUS_ACTIONS: readonly VisitStatus[] = [
  "done",
  "no_answer",
  "sold",
  "rescheduled",
];

const timeFormat = new Intl.DateTimeFormat("pt-BR", {
  hour: "2-digit",
  minute: "2-digit",
  timeZone: "America/Sao_Paulo",
});

export function visitWindowLabel(start: string | null, end: string | null): string | null {
  const fmt = (value: string | null) => {
    if (!value) return null;
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? null : timeFormat.format(date);
  };
  const a = fmt(start);
  const b = fmt(end);
  if (a && b) return `${a} às ${b}`;
  return a ?? b;
}

export const CONTACT_NOTE_MESSAGES: Record<FieldLeadNoteResult, string> = {
  criado: "Contato anotado. A Eva segue pelo WhatsApp.",
  ja_existe: "Esse cliente já existe na Eva.",
  bloqueado: "Este número pediu para não receber mensagens. Não dá para anotar.",
  invalido: "Confira o WhatsApp: use DDD e número.",
};

/** Cartão do modo vendedor (DESIGN-V1): superfície plana, borda de 1 px, sem sombra nem blur. */
export const CARD_CLASS =
  "rounded-[1.35rem] border border-eva-v-border bg-eva-v-surface-raised p-3 sm:p-4";
/** Anel de foco do modo vendedor. */
export const FOCUS_CLASS =
  "focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface";
/** Botão secundário (só um botão por área usa a cor de ação). */
export const SECONDARY_BTN = `min-h-11 ${FOCUS_CLASS}`;
/** Opção escolhida: fundo suave, borda de ação e check (nunca só cor). */
export const SELECTED_CLASS = "border-eva-v-action bg-eva-v-action-soft text-foreground";
