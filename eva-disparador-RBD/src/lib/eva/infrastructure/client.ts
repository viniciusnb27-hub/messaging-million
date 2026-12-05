import type { InfraControlSnapshot } from "./adapters";

const INFRASTRUCTURE_SNAPSHOT_PATH = "/api/infrastructure/";

/**
 * Same-origin, read-only query. The route intentionally returns only explicit
 * DEMO data until a separately authorized private collector is introduced.
 */
export async function fetchInfrastructureControlSnapshot() {
  const response = await fetch(INFRASTRUCTURE_SNAPSHOT_PATH, {
    method: "GET",
    headers: { accept: "application/json" },
  });
  if (!response.ok) throw new Error(`infrastructure_snapshot_failed:${response.status}`);
  const snapshot = (await response.json()) as InfraControlSnapshot;
  if (snapshot.externalEffects !== false || snapshot.source !== "LOCAL_DEMO") {
    throw new Error("infrastructure_snapshot_contract_rejected");
  }
  return snapshot;
}
