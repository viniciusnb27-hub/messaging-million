import type { PublicDataCapability, SourceClass } from "./types";

export interface CapabilityPolicy {
  capability: PublicDataCapability;
  primarySourceId: string;
  primarySourceClass: SourceClass;
  secondarySources: string[];
  ttlSeconds: number;
  staleAllowed: boolean;
  financialSensitive: boolean;
}

export const CAPABILITY_POLICIES: Record<PublicDataCapability, CapabilityPolicy> = {
  "company.cnpj.lookup": {
    capability: "company.cnpj.lookup",
    primarySourceId: "YATTA_COFRE_CNPJ",
    primarySourceClass: "YATTA_INTERNAL_AUTHORITATIVE",
    secondarySources: ["BRASILAPI"],
    ttlSeconds: 86400,
    staleAllowed: true,
    financialSensitive: false,
  },
  "postal.cep.lookup_v2": {
    capability: "postal.cep.lookup_v2",
    primarySourceId: "BRASILAPI",
    primarySourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    secondarySources: [],
    ttlSeconds: 2592000,
    staleAllowed: true,
    financialSensitive: false,
  },
  "calendar.holidays": {
    capability: "calendar.holidays",
    primarySourceId: "BRASILAPI",
    primarySourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    secondarySources: [],
    ttlSeconds: 2592000,
    staleAllowed: true,
    financialSensitive: false,
  },
  "banking.banks": {
    capability: "banking.banks",
    primarySourceId: "BRASILAPI",
    primarySourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    secondarySources: [],
    ttlSeconds: 604800,
    staleAllowed: true,
    financialSensitive: false,
  },
  "banking.pix_participants": {
    capability: "banking.pix_participants",
    primarySourceId: "BRASILAPI",
    primarySourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    secondarySources: [],
    ttlSeconds: 86400,
    staleAllowed: true,
    financialSensitive: false,
  },
  "geo.ddd": {
    capability: "geo.ddd",
    primarySourceId: "BRASILAPI",
    primarySourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    secondarySources: [],
    ttlSeconds: 2592000,
    staleAllowed: true,
    financialSensitive: false,
  },
  "economic.rates": {
    capability: "economic.rates",
    primarySourceId: "BRASILAPI",
    primarySourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    secondarySources: [],
    ttlSeconds: 3600,
    staleAllowed: false,
    financialSensitive: true,
  },
  "economic.fx": {
    capability: "economic.fx",
    primarySourceId: "BRASILAPI",
    primarySourceClass: "TRUSTED_EXTERNAL_REFERENCE",
    secondarySources: [],
    ttlSeconds: 900,
    staleAllowed: false,
    financialSensitive: true,
  },
};

export const SOURCE_TRUST_REGISTRY = Object.freeze({
  company_cnpj: {
    primary: "YATTA_COFRE_CNPJ",
    secondary: ["BRASILAPI"],
    externalWinsSilently: false,
  },
});
