import { useCallback, useSyncExternalStore } from "react";
import { z } from "zod";
import {
  OPEN_LEADS_MAX,
  OPEN_LEADS_STORAGE_KEY,
  VENDER_PRODUCT_CODES,
  type OpenLeadPin,
} from "@/lib/eva/vender/contract";
import { useAuthStore } from "@/stores/authStore";

/**
 * Atendimentos abertos (pins): só no navegador, nunca no servidor. Tudo em try/catch: sem
 * localStorage (janela privada, bloqueado, cheio) a barra continua funcionando na memória.
 */

const pinSchema = z.object({
  leadId: z.string().min(1),
  name: z.string(),
  productCode: z.enum(VENDER_PRODUCT_CODES).nullable(),
  openedAt: z.string(),
});

export type OpenLeadPinInput = Omit<OpenLeadPin, "openedAt"> & { openedAt?: string };

/** Coloca o pin no topo; repetido sobe sem duplicar; passou do limite, sai o mais antigo. */
export function addPin(
  pins: readonly OpenLeadPin[],
  pin: OpenLeadPin,
  max: number = OPEN_LEADS_MAX,
): OpenLeadPin[] {
  const rest = pins.filter((item) => item.leadId !== pin.leadId);
  return [pin, ...rest].slice(0, Math.max(1, max));
}

export function removePin(pins: readonly OpenLeadPin[], leadId: string): OpenLeadPin[] {
  return pins.filter((item) => item.leadId !== leadId);
}

/**
 * Lê e valida o texto salvo ({ userId, pins }); qualquer coisa estranha, ou salva por outro
 * usuário, vira lista vazia.
 */
export function parsePins(
  raw: string | null,
  userId: string | null | undefined,
  max: number = OPEN_LEADS_MAX,
): OpenLeadPin[] {
  if (!raw || !userId) return [];
  try {
    const envelope: unknown = JSON.parse(raw);
    if (!envelope || typeof envelope !== "object" || Array.isArray(envelope)) return [];
    const { userId: owner, pins: data } = envelope as { userId?: unknown; pins?: unknown };
    if (owner !== userId || !Array.isArray(data)) return [];
    const seen = new Set<string>();
    const pins: OpenLeadPin[] = [];
    for (const entry of data) {
      const parsed = pinSchema.safeParse(entry);
      if (!parsed.success || seen.has(parsed.data.leadId)) continue;
      seen.add(parsed.data.leadId);
      pins.push(parsed.data);
    }
    return pins.slice(0, max);
  } catch {
    return [];
  }
}

function getStorage(): Storage | null {
  try {
    return typeof window === "undefined" ? null : window.localStorage;
  } catch {
    return null;
  }
}

const EMPTY: OpenLeadPin[] = [];
let snapshot: OpenLeadPin[] | null = null;
let snapshotUserId: string | null = null;

function currentUserId(): string | null {
  return useAuthStore.getState().user?.id ?? null;
}
const listeners = new Set<() => void>();

function loadFromStorage(): OpenLeadPin[] {
  const storage = getStorage();
  const userId = currentUserId();
  if (!storage || !userId) return EMPTY;
  try {
    const raw = storage.getItem(OPEN_LEADS_STORAGE_KEY);
    const pins = parsePins(raw, userId);
    // Pins de outro usuário (ou formato antigo, sem dono): descarta tudo.
    if (raw && pins.length === 0) storage.removeItem(OPEN_LEADS_STORAGE_KEY);
    return pins;
  } catch {
    return EMPTY;
  }
}

function persist(pins: OpenLeadPin[]) {
  const storage = getStorage();
  const userId = currentUserId();
  if (!storage || !userId) return;
  try {
    storage.setItem(OPEN_LEADS_STORAGE_KEY, JSON.stringify({ userId, pins }));
  } catch {
    // Cheio ou bloqueado: a lista segue na memória desta aba.
  }
}

function emit() {
  for (const listener of listeners) listener();
}

export function getOpenLeads(): OpenLeadPin[] {
  const userId = currentUserId();
  if (snapshot === null || snapshotUserId !== userId) {
    snapshot = loadFromStorage();
    snapshotUserId = userId;
  }
  return snapshot;
}

export function pinOpenLead(pin: OpenLeadPinInput) {
  const next = addPin(
    getOpenLeads(),
    { ...pin, openedAt: pin.openedAt ?? new Date().toISOString() },
    OPEN_LEADS_MAX,
  );
  snapshot = next;
  persist(next);
  emit();
}

export function closeOpenLead(leadId: string) {
  const next = removePin(getOpenLeads(), leadId);
  snapshot = next;
  persist(next);
  emit();
}

/** Zera o cache em memória (testes, ou quando outra aba mudou o storage). */
export function resetOpenLeadsCache() {
  snapshot = null;
  emit();
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  const onStorage = (event: StorageEvent) => {
    if (event.key === null || event.key === OPEN_LEADS_STORAGE_KEY) resetOpenLeadsCache();
  };
  try {
    window.addEventListener("storage", onStorage);
  } catch {
    // Sem window (SSR): nada a ouvir.
  }
  return () => {
    listeners.delete(listener);
    try {
      window.removeEventListener("storage", onStorage);
    } catch {
      // idem
    }
  };
}

/** Pins do vendedor, atualizados entre abas e entre componentes. */
export function useOpenLeads() {
  const pins = useSyncExternalStore(subscribe, getOpenLeads, () => EMPTY);
  const pin = useCallback((input: OpenLeadPinInput) => pinOpenLead(input), []);
  const close = useCallback((leadId: string) => closeOpenLead(leadId), []);
  return { pins, pin, close };
}
