import * as mobmedical from "./mobmedical.ts";
import {
  liveSpecialtiesCache,
  normalizeDoctors,
  normalizeSlots,
  normalizeSpecialties,
} from "./clinic-catalog.ts";
import { HttpError } from "./request-security.ts";

/** Dias com agenda por especialidade: 60 s por instância da Edge (sem dado do paciente). */
export const BUSINESS_DAYS_CACHE_MS = 60_000;

/**
 * Cache curto dos dias com agenda (a chamada mais lenta da LSX, ~8 s). Só a lista de dias:
 * horários, médicos e a conferência antes de confirmar/cobrar continuam ao vivo. Lista vazia ou
 * erro não ficam em cache; pedidos iguais em paralelo esperam a mesma chamada.
 */
export function createBusinessDaysCache(ttlMs = BUSINESS_DAYS_CACHE_MS, now = () => Date.now()) {
  const entries = new Map<string, { at: number; value: string[] }>();
  const pending = new Map<string, Promise<string[]>>();
  return {
    async get(key: string, load: () => Promise<unknown>): Promise<string[]> {
      const hit = entries.get(key);
      if (hit && now() - hit.at < ttlMs) return hit.value;
      const running = pending.get(key);
      if (running) return running;
      const promise = (async () => {
        try {
          const value = normalizeSlots(await load());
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

export const liveBusinessDaysCache = createBusinessDaysCache();

export type ClinicCatalogInput = {
  empresa_id: string;
  product_id: string;
  beneficiary_client_id?: string | null;
  action: "specialties" | "business_days" | "available_times" | "doctors";
  specialty?: string;
  date?: string;
  time?: string;
};

type AuthorizedSnapshot = {
  empresaId?: string;
  productId?: string;
  beneficiaryClientId?: string;
};

type ProviderConfig = {
  provider_key?: string;
  enabled?: boolean;
  default_agent_id?: string | null;
  base_url?: string | null;
};

export type ClinicCatalogDependencies = {
  snapshot: (input: ClinicCatalogInput) => Promise<AuthorizedSnapshot | null>;
  provider: (input: ClinicCatalogInput) => Promise<ProviderConfig | null>;
  agentAllowed: (empresaId: string, agentId: string) => Promise<boolean>;
  catalog?: Pick<
    typeof mobmedical,
    "listSpecialties" | "listBusinessDays" | "listAvailableTimes" | "listDoctors"
  >;
};

const safeString = (value: unknown, max = 160) =>
  typeof value === "string" ? value.trim().slice(0, max) : "";

function requireCatalogInput(input: ClinicCatalogInput) {
  if (
    !/^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(input.empresa_id) ||
    !/^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(input.product_id)
  ) {
    throw new HttpError(400, "invalid_payload", "Payload de catálogo inválido.");
  }
  if (
    input.beneficiary_client_id &&
    !/^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(input.beneficiary_client_id)
  ) {
    throw new HttpError(400, "invalid_payload", "Payload de catálogo inválido.");
  }
  if (input.action !== "specialties") {
    if (!safeString(input.specialty, 64))
      throw new HttpError(400, "invalid_payload", "Payload de catálogo inválido.");
  }
  if (input.action === "available_times" || input.action === "doctors") {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(String(input.date ?? ""))) {
      throw new HttpError(400, "invalid_payload", "Payload de catálogo inválido.");
    }
  }
  if (input.action === "doctors" && !/^([01]\d|2[0-3]):[0-5]\d$/.test(String(input.time ?? ""))) {
    throw new HttpError(400, "invalid_payload", "Payload de catálogo inválido.");
  }
}

export async function readClinicCatalog(
  input: ClinicCatalogInput,
  dependencies: ClinicCatalogDependencies,
) {
  requireCatalogInput(input);
  const snapshot = await dependencies.snapshot(input);
  if (
    !snapshot ||
    snapshot.empresaId !== input.empresa_id ||
    snapshot.productId !== input.product_id ||
    !snapshot.beneficiaryClientId ||
    (input.beneficiary_client_id !== undefined &&
      input.beneficiary_client_id !== null &&
      snapshot.beneficiaryClientId !== input.beneficiary_client_id)
  ) {
    throw new HttpError(403, "clinic_catalog_forbidden", "Catálogo clínico não autorizado.");
  }
  const provider = await dependencies.provider(input);
  if (
    !provider ||
    provider.provider_key !== "MOBIMEDICAL" ||
    provider.enabled !== true ||
    !provider.default_agent_id ||
    !provider.base_url
  ) {
    throw new HttpError(409, "clinic_provider_not_ready", "Catálogo clínico indisponível.");
  }
  if (!(await dependencies.agentAllowed(input.empresa_id, provider.default_agent_id))) {
    throw new HttpError(409, "clinic_provider_not_ready", "Catálogo clínico indisponível.");
  }
  let cfg: mobmedical.MedicalConfig;
  try {
    cfg = mobmedical.getMedicalConfigFromEnv(provider.base_url);
  } catch {
    throw new HttpError(409, "clinic_provider_not_ready", "Catálogo clínico indisponível.");
  }
  const catalog = dependencies.catalog ?? mobmedical;
  try {
    switch (input.action) {
      case "specialties":
        return {
          action: input.action,
          // An injected catalog (tests) skips the shared cache; the live LSX list
          // is cached for five minutes per provider origin (no patient data).
          result: dependencies.catalog
            ? normalizeSpecialties(await catalog.listSpecialties(cfg))
            : await liveSpecialtiesCache.get(cfg.base, () => catalog.listSpecialties(cfg)),
          externalEffects: false,
        };
      case "business_days":
        return {
          action: input.action,
          // Injected catalog (tests) skips the shared cache, like the specialties.
          result: dependencies.catalog
            ? normalizeSlots(
                await catalog.listBusinessDays({ specialty: safeString(input.specialty, 64) }, cfg),
              )
            : await liveBusinessDaysCache.get(
                `${cfg.base}\u0000${safeString(input.specialty, 64)}`,
                () => catalog.listBusinessDays({ specialty: safeString(input.specialty, 64) }, cfg),
              ),
          externalEffects: false,
        };
      case "available_times":
        return {
          action: input.action,
          result: normalizeSlots(
            await catalog.listAvailableTimes(
              { specialty: safeString(input.specialty, 64), date: String(input.date) },
              cfg,
            ),
          ),
          externalEffects: false,
        };
      case "doctors":
        return {
          action: input.action,
          result: normalizeDoctors(
            await catalog.listDoctors(
              {
                specialty: safeString(input.specialty, 64),
                date: String(input.date),
                time: String(input.time),
              },
              cfg,
            ),
          ),
          externalEffects: false,
        };
    }
  } catch (error) {
    if (error instanceof HttpError) throw error;
    throw new HttpError(503, "clinic_catalog_unavailable", "Catálogo clínico indisponível.");
  }
}
