import type { PublicDataCapability, SourceClass } from "./provider.ts";

export const POLICIES: Record<
  PublicDataCapability,
  { primary: string; sourceClass: SourceClass; ttl: number; staleAllowed: boolean }
> = {
  "company.cnpj.lookup": {
    primary: "YATTA_COFRE_CNPJ",
    sourceClass: "YATTA_INTERNAL_AUTHORITATIVE",
    ttl: 86400,
    staleAllowed: true,
  },
  "postal.cep.lookup_v2": {
    primary: "BRASILAPI",
    sourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    ttl: 2592000,
    staleAllowed: true,
  },
  "calendar.holidays": {
    primary: "BRASILAPI",
    sourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    ttl: 2592000,
    staleAllowed: true,
  },
  "banking.banks": {
    primary: "BRASILAPI",
    sourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    ttl: 604800,
    staleAllowed: true,
  },
  "banking.pix_participants": {
    primary: "BRASILAPI",
    sourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    ttl: 86400,
    staleAllowed: true,
  },
  "geo.ddd": {
    primary: "BRASILAPI",
    sourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    ttl: 2592000,
    staleAllowed: true,
  },
  "economic.rates": {
    primary: "BRASILAPI",
    sourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    ttl: 3600,
    staleAllowed: false,
  },
  "economic.fx": {
    primary: "BRASILAPI",
    sourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    ttl: 900,
    staleAllowed: false,
  },
};

export function assertCapability(capability: string): asserts capability is PublicDataCapability {
  if (!(capability in POLICIES)) throw new Error("capability_not_allowed");
}

export function resolveConflict(
  primary: Record<string, unknown>,
  secondary: Record<string, unknown>,
) {
  const fields = [...new Set([...Object.keys(primary), ...Object.keys(secondary)])];
  const conflicts = fields.flatMap((field) =>
    primary[field] != null &&
    secondary[field] != null &&
    JSON.stringify(primary[field]) !== JSON.stringify(secondary[field])
      ? [{ field, primary: primary[field], secondary: secondary[field], action: "KEEP_PRIMARY" }]
      : [],
  );
  return {
    state: conflicts.length
      ? conflicts.length > 2
        ? "MAJOR_CONFLICT"
        : "FIELD_CONFLICT"
      : "MATCH",
    conflicts,
  } as const;
}
