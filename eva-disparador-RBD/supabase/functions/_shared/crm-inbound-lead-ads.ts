// Sinais de anúncio e aceite LGPD para anúncios recebidos pela API (crm-inbound-lead).
// Lógica pura, sem Deno nem Supabase.
//
// Formatos iguais às travas de private.eva_ads_lead_attribution (20261026320000) e à captação
// (public.eva_lead_intake_ads_signals, 20261027150000): id de clique fora do formato é descartado e
// nunca derruba o lead. O aceite é estrito (validado no schema da Edge): sem ele nada é gravado.

export const CLICK_ID = /^[A-Za-z0-9_-]+$/;
export const FBC = /^fb\.[0-9]\.[0-9]{10,16}\.[A-Za-z0-9_-]+$/;
export const FBP = /^fb\.[0-9]\.[0-9]{10,16}\.[0-9]{5,24}$/;
export const ADS_CONSENT_VERSION = /^[A-Za-z0-9._:-]{1,80}$/;

const CLICK_FIELDS = ["fbclid", "gclid", "gbraid", "wbraid"] as const;
const UTM_FIELDS = ["utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term"] as const;

export type InboundAds = {
  fbclid?: string;
  fbc?: string;
  fbp?: string;
  gclid?: string;
  gbraid?: string;
  wbraid?: string;
  landing_url?: string;
  consent?: { granted: boolean; version: string };
};

export type AdsAttributionCall = {
  signals: Record<string, string>;
  consent: { granted: true; version: string } | { granted: false };
};

function clean(value: unknown): string | null {
  return typeof value === "string" && value.trim() ? value.trim() : null;
}

function clickId(value: unknown): string | null {
  const text = clean(value);
  return text && CLICK_ID.test(text) && text.length >= 8 && text.length <= 500 ? text : null;
}

/**
 * Argumentos de public.eva_ads_lead_attribution_record, ou null quando o site não mandou o aceite
 * de anúncios (nada é gravado). Aceite recusado revoga e não grava nenhum sinal do navegador.
 * fbclid/gclid e UTMs que o site já manda em metadata entram quando ads não traz o próprio.
 */
export function adsAttributionCall(
  ads: InboundAds | undefined,
  metadata: Record<string, unknown>,
): AdsAttributionCall | null {
  const consent = ads?.consent;
  if (!consent) return null;
  if (!consent.granted) return { signals: {}, consent: { granted: false } };

  const signals: Record<string, string> = {};
  for (const field of CLICK_FIELDS) {
    const value = clickId(ads?.[field]) ?? clickId(metadata[field]);
    if (value) signals[field] = value;
  }
  const fbc = clean(ads?.fbc);
  if (fbc && fbc.length <= 540 && FBC.test(fbc)) signals.fbc = fbc;
  const fbp = clean(ads?.fbp);
  if (fbp && FBP.test(fbp)) signals.fbp = fbp;
  for (const field of UTM_FIELDS) {
    const value = clean(metadata[field]);
    if (value) signals[field] = value.slice(0, 200);
  }
  return { signals, consent: { granted: true, version: consent.version } };
}

/** event_id do Lead na Conversions API (fila eva_ads_conversion_jobs): o Pixel usa o mesmo. */
export function leadConversionEventId(leadId: string): string {
  return `lead:lead:${leadId.toLowerCase()}`;
}
