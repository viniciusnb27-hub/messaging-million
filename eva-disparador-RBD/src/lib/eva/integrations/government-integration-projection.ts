import type { GovernmentIntegrationInventoryItem } from "./government-integration-inventory";

export type GovernmentIntegrationRuntimeFact = {
  id: string;
  persisted: boolean;
  runtimeProven: boolean;
  integrated: boolean;
  lastReceiptAt: string | null;
  freshUntil: string | null;
  freshness: "fresh" | "stale" | "unknown";
  evidence: string;
};

export type GovernmentIntegrationsRuntime = {
  readModelAvailable: boolean;
  items: GovernmentIntegrationRuntimeFact[];
};

export type ProjectedGovernmentIntegration = GovernmentIntegrationInventoryItem & {
  lastReceiptAt: string | null;
  freshUntil: string | null;
  freshness: "fresh" | "stale" | "unknown";
  runtimeEvidence: string;
};

export function projectGovernmentIntegrationInventory(
  inventory: readonly GovernmentIntegrationInventoryItem[],
  runtime?: GovernmentIntegrationsRuntime,
): ProjectedGovernmentIntegration[] {
  const runtimeItems = (runtime as { items?: unknown } | undefined)?.items;
  if (runtime?.readModelAvailable !== true || !Array.isArray(runtimeItems)) {
    return inventory.map((item) => ({
      ...item,
      persisted: false,
      runtimeProven: false,
      integrated: false,
      lastReceiptAt: null,
      freshUntil: null,
      freshness: "unknown",
      runtimeEvidence: "Read model governamental indisponível.",
    }));
  }

  const counts = new Map<string, number>();
  for (const candidate of runtimeItems) {
    if (!candidate || typeof candidate !== "object") continue;
    const id = (candidate as { id?: unknown }).id;
    if (typeof id === "string") counts.set(id, (counts.get(id) ?? 0) + 1);
  }
  const facts = new Map(
    runtimeItems
      .filter(
        (candidate): candidate is GovernmentIntegrationRuntimeFact =>
          Boolean(candidate) &&
          typeof candidate === "object" &&
          typeof (candidate as { id?: unknown }).id === "string" &&
          counts.get((candidate as { id: string }).id) === 1,
      )
      .map((fact) => [fact.id, fact] as const),
  );

  return inventory.map((item) => {
    const fact = facts.get(item.id);
    const receiptAtMs =
      typeof fact?.lastReceiptAt === "string" ? Date.parse(fact.lastReceiptAt) : NaN;
    const freshUntilMs =
      typeof fact?.freshUntil === "string" ? Date.parse(fact.freshUntil) : Number.NaN;
    const validFreshness =
      fact?.freshness === "unknown"
        ? fact.freshUntil === null || Number.isFinite(freshUntilMs)
        : fact?.freshness === "fresh"
          ? Number.isFinite(freshUntilMs) && freshUntilMs > Date.now()
          : fact?.freshness === "stale"
            ? Number.isFinite(freshUntilMs) && freshUntilMs <= Date.now()
            : false;
    const coherentProof = Boolean(
      fact?.persisted === true &&
      fact.runtimeProven === true &&
      Number.isFinite(receiptAtMs) &&
      typeof fact.evidence === "string" &&
      fact.evidence.trim() &&
      validFreshness,
    );
    return {
      ...item,
      persisted: coherentProof,
      runtimeProven: coherentProof,
      integrated: coherentProof && fact?.integrated === true,
      lastReceiptAt: coherentProof ? (fact?.lastReceiptAt ?? null) : null,
      freshUntil: coherentProof ? (fact?.freshUntil ?? null) : null,
      freshness: coherentProof ? (fact?.freshness ?? "unknown") : "unknown",
      runtimeEvidence: coherentProof
        ? (fact?.evidence ?? "Recibo redigido disponível.")
        : "Sem recibo persistido e coerente.",
    };
  });
}
