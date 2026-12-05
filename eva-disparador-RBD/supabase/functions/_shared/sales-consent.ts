import { sha256Hex } from "./hash.ts";
import { canonicalPhone } from "./phone.ts";

export type SalesConsentStatus = "revoked" | "not_revoked" | "unknown";

type SupabaseLike = any;

/** Reads the canonical empresa-scoped inbound opt-out projection without logging the destination. */
export async function resolveSalesConsentStatus(
  supabase: SupabaseLike,
  empresaId: string | null | undefined,
  destination: string | null | undefined,
): Promise<SalesConsentStatus> {
  if (!empresaId || !destination) return "unknown";
  const canonical = canonicalPhone(destination);
  if (canonical.length < 10 || canonical.length > 15) return "unknown";

  const destinationHash = await sha256Hex(canonical);
  try {
    const { data, error } = await supabase
      .from("crm_contact_suppressions")
      .select("id")
      .eq("empresa_id", empresaId)
      .eq("active", true)
      .in("channel", ["all", "whatsapp"])
      .eq("destination_hash", destinationHash)
      .limit(1)
      .maybeSingle();

    if (error) return "unknown";
    return data ? "revoked" : "not_revoked";
  } catch {
    return "unknown";
  }
}
