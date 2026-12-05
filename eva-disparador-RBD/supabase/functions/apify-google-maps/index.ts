import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  consumeUserRateLimit,
  createServiceClient,
  errorResponse,
  fetchWithTimeout,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const requestSchema = z
  .object({
    searchQuery: z.string().trim().min(2).max(120),
    city: z.string().trim().min(2).max(120),
    maxResults: z.number().int().min(1).max(200).default(50),
  })
  .strict();

type ApifyPlace = {
  title?: unknown;
  name?: unknown;
  phone?: unknown;
  address?: unknown;
  street?: unknown;
  categoryName?: unknown;
};

function asText(value: unknown, maxLength: number): string {
  return typeof value === "string" ? value.trim().slice(0, maxLength) : "";
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, requestSchema);
    const service = createServiceClient();
    await consumeUserRateLimit(service, user.id, "apify-google-maps", 8, 60);

    const token = Deno.env.get("APIFY_API_TOKEN")?.trim();
    if (!token) {
      throw new HttpError(500, "missing_configuration", "A prospecção não está configurada.");
    }

    const response = await fetchWithTimeout(
      `https://api.apify.com/v2/acts/compass~crawler-google-places/run-sync-get-dataset-items?token=${encodeURIComponent(token)}`,
      {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          searchStringsArray: [`${input.searchQuery} em ${input.city}`],
          locationQuery: input.city,
          maxCrawledPlacesPerSearch: input.maxResults,
          language: "pt-BR",
          deeperCityScrape: false,
          skipClosedPlaces: true,
        }),
      },
      60_000,
    );

    if (!response.ok) {
      logEvent("apify_google_maps_failed", { status: response.status, user_id: user.id });
      throw new HttpError(
        502,
        "provider_unavailable",
        "A prospecção está indisponível no momento.",
      );
    }

    const rawResults: unknown = await response.json();
    const records = Array.isArray(rawResults) ? rawResults : [];
    const contacts = records
      .map((record) => {
        const place = record as ApifyPlace;
        const phone = asText(place.phone, 32);
        return phone
          ? {
              name: asText(place.title ?? place.name, 160),
              phone,
              address: asText(place.address ?? place.street, 240),
              category: asText(place.categoryName, 120),
            }
          : null;
      })
      .filter((contact): contact is NonNullable<typeof contact> => contact !== null);

    logEvent("apify_google_maps_completed", {
      user_id: user.id,
      result_count: records.length,
      contact_count: contacts.length,
    });
    return jsonResponse(request, 200, { ok: true, contacts, totalRaw: records.length });
  } catch (error) {
    return errorResponse(request, error);
  }
});
