// Fonte única de especialidades, médicos, dias, horários e preço de consulta
// com especialista. Biblioteca pura (Deno e navegador): não chama a LSX sozinha.
//
// Regra: nenhuma lista de especialidades existe no código. A lista é sempre a
// que a LSX (MobiMedical) devolve ao vivo pela Edge eva-clinic-catalog, e todo
// ponto da Eva (portal, Clínica, agente de IA, simulador) passa por aqui para
// normalizar a resposta e calcular o preço. O teste
// tests/unit/clinic-catalog-single-source.test.ts falha se surgir lista fixa.

/** Preço da consulta avulsa. Fonte aprovada: eden/09-consultas.md (D5, D7, D8). */
export const CONSULTATION_PRICE_RULES = Object.freeze({
  ESPECIALISTA: Object.freeze({
    label: "Consulta com especialista",
    nonSubscriberCents: 14990,
    subscriberCents: 9990,
  }),
  PSICOLOGIA_NUTRICAO: Object.freeze({
    label: "Psicologia e Nutrição",
    nonSubscriberCents: 7500,
    subscriberCents: 4990,
  }),
});

export type ConsultationPriceRule = keyof typeof CONSULTATION_PRICE_RULES;

export type CatalogSpecialty = {
  id: string | number;
  name: string;
  priceRule: ConsultationPriceRule;
  nonSubscriberCents: number;
  subscriberCents: number;
};

export type CatalogDoctor = { id: string | number; name: string; is_real?: boolean };

/** Teto de segurança por resposta; a LSX hoje devolve bem menos que isso. */
export const MAX_SPECIALTIES = 300;
export const MAX_DOCTORS = 200;
export const MAX_SLOTS = 400;
/** Cache curto das especialidades dentro da Edge (a lista quase não muda; não tem dado do paciente). */
export const SPECIALTIES_CACHE_MS = 5 * 60_000;

const WRAPPER_KEYS = ["results", "data", "items", "specialties", "doctors", "days", "times"];

/** A LSX pode devolver a lista pura ou embrulhada (paginação DRF, {data: [...]}). */
export function unwrapProviderList(value: unknown): unknown[] {
  if (Array.isArray(value)) return value;
  if (value && typeof value === "object") {
    const source = value as Record<string, unknown>;
    for (const key of WRAPPER_KEYS) {
      if (Array.isArray(source[key])) return source[key] as unknown[];
    }
  }
  return [];
}

const clean = (value: unknown, max = 160) =>
  typeof value === "string" ? value.replace(/\s+/g, " ").trim().slice(0, max) : "";

const firstId = (source: Record<string, unknown>) => {
  for (const key of ["id", "specialty_id", "pk", "code"]) {
    const value = source[key];
    if (typeof value === "number" && Number.isFinite(value)) return value;
    if (typeof value === "string" && value.trim()) return value.trim().slice(0, 64);
  }
  return null;
};

const firstName = (source: Record<string, unknown>) => {
  for (const key of ["name", "nome", "title", "specialty", "description"]) {
    const value = clean(source[key]);
    if (value) return value;
  }
  return "";
};

const plainName = (name: string) =>
  name
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLowerCase();

/** Psicologia e Nutrição têm preço próprio; as demais especialidades, o de especialista. */
export function consultationPriceRule(name: string): ConsultationPriceRule {
  return /psico|nutri/.test(plainName(name)) ? "PSICOLOGIA_NUTRICAO" : "ESPECIALISTA";
}

/** Psicologia, adulta ou infantil: o acompanhamento segue com o mesmo profissional. */
export function isPsychologySpecialty(name: string) {
  return /psicolog|psicoter/.test(plainName(name));
}

/**
 * Área Saúde mental do portal. Só organiza a tela: o preço segue consultationPriceRule. Pega toda
 * a família "psi", para Psicopedagogia (preço de Psicologia) não cair em Consultas. O carrinho de
 * sessões vale para toda a área; o mesmo profissional, só para isPsychologySpecialty.
 */
export function isMentalHealthSpecialty(name: string) {
  return /psico|psican|psiquiat|saude mental/.test(plainName(name));
}

export function consultationPrice(name: string) {
  const rule = consultationPriceRule(name);
  return { priceRule: rule, ...CONSULTATION_PRICE_RULES[rule] };
}

export function normalizeSpecialties(value: unknown): CatalogSpecialty[] {
  const seen = new Set<string>();
  const out: CatalogSpecialty[] = [];
  for (const row of unwrapProviderList(value)) {
    if (out.length >= MAX_SPECIALTIES) break;
    if (!row || typeof row !== "object") continue;
    const source = row as Record<string, unknown>;
    if (source.active === false || source.is_active === false) continue;
    const id = firstId(source);
    const name = firstName(source);
    if (id === null || !name || seen.has(String(id))) continue;
    seen.add(String(id));
    const price = consultationPrice(name);
    out.push({
      id,
      name,
      priceRule: price.priceRule,
      nonSubscriberCents: price.nonSubscriberCents,
      subscriberCents: price.subscriberCents,
    });
  }
  return out.sort((a, b) => a.name.localeCompare(b.name, "pt-BR"));
}

export function normalizeSlots(value: unknown): string[] {
  const out: string[] = [];
  for (const item of unwrapProviderList(value)) {
    if (out.length >= MAX_SLOTS) break;
    const raw =
      typeof item === "string"
        ? item
        : item && typeof item === "object"
          ? ((item as Record<string, unknown>).date ??
            (item as Record<string, unknown>).time ??
            (item as Record<string, unknown>).value)
          : null;
    const slot = clean(raw, 16);
    if (slot && !out.includes(slot)) out.push(slot);
  }
  return out;
}

export function normalizeDoctors(value: unknown): CatalogDoctor[] {
  const out: CatalogDoctor[] = [];
  for (const row of unwrapProviderList(value)) {
    if (out.length >= MAX_DOCTORS) break;
    if (!row || typeof row !== "object") continue;
    const source = row as Record<string, unknown>;
    const id = typeof source.id === "number" || typeof source.id === "string" ? source.id : null;
    const name = clean(source.name) || clean(source.nome);
    if (id === null || id === "" || !name) continue;
    out.push({
      id,
      name,
      ...(typeof source.is_real === "boolean" ? { is_real: source.is_real } : {}),
    });
  }
  return out;
}

/** Cache curto em memória (por instância da Edge) da lista ao vivo da LSX. */
export function createSpecialtiesCache(ttlMs = SPECIALTIES_CACHE_MS, now = () => Date.now()) {
  const entries = new Map<string, { at: number; value: CatalogSpecialty[] }>();
  const pending = new Map<string, Promise<CatalogSpecialty[]>>();
  return {
    async get(key: string, load: () => Promise<unknown>): Promise<CatalogSpecialty[]> {
      const hit = entries.get(key);
      if (hit && now() - hit.at < ttlMs) return hit.value;
      const running = pending.get(key);
      if (running) return running;
      const promise = (async () => {
        try {
          const value = normalizeSpecialties(await load());
          // Uma lista vazia não fica em cache: pode ser falha passageira da LSX.
          if (value.length) entries.set(key, { at: now(), value });
          return value;
        } finally {
          pending.delete(key);
        }
      })();
      pending.set(key, promise);
      return promise;
    },
    clear() {
      entries.clear();
    },
  };
}

export const liveSpecialtiesCache = createSpecialtiesCache();

export function formatCents(cents: number): string {
  return `R$${(cents / 100).toFixed(2).replace(".", ",")}`;
}

export function formatSpecialtyPrice(
  item: Pick<CatalogSpecialty, "nonSubscriberCents" | "subscriberCents">,
) {
  return `${formatCents(item.nonSubscriberCents)}; assinante: ${formatCents(item.subscriberCents)}`;
}

/** Linhas que o agente de IA recebe depois do marcador GET_SPECIALTIES. */
export function formatSpecialtiesForAgent(specialties: CatalogSpecialty[]): string {
  return specialties
    .map((item) => `- id=${item.id} · ${item.name} · ${formatSpecialtyPrice(item)}`)
    .join("\n");
}

/** Tabela de preço para o prompt do agente (mesma regra do portal). */
export function formatConsultationPriceList(): string {
  return Object.values(CONSULTATION_PRICE_RULES)
    .map((rule) => `- ${rule.label}: ${formatSpecialtyPrice(rule)}`)
    .join("\n");
}

/** Nome da especialidade para exibir; cai no id quando a lista não tem o item. */
export function specialtyLabel(
  specialties: Array<Pick<CatalogSpecialty, "id" | "name">> | null | undefined,
  id: unknown,
): string {
  const key = String(id ?? "").trim();
  if (!key) return "";
  return specialties?.find((item) => String(item.id) === key)?.name ?? key;
}

/**
 * Carrinho de sessões: os horários trazem o id da especialidade na LSX e o pacote traz o nome que
 * o paciente viu. Devolve o nome da LSX quando todos os horários têm o mesmo id, o id existe no
 * catálogo e o nome bate com o do pacote (sem acento e sem caixa); senão null, e nada é cobrado.
 */
export function sessionPackageSpecialtyName(
  specialties: Array<Pick<CatalogSpecialty, "id" | "name">> | null | undefined,
  slots: Array<{ specialty: unknown }>,
  requestedName: string,
): string | null {
  const ids = new Set(slots.map((slot) => String(slot.specialty ?? "").trim()));
  if (ids.size !== 1) return null;
  const [id] = ids;
  if (!id) return null;
  const name = specialtyLabel(specialties, id);
  if (!name || name === id) return null;
  const squash = (value: string) => plainName(value).replace(/\s+/g, " ").trim();
  return squash(name) === squash(requestedName) ? name : null;
}
