const DEFAULT_PUBLIC_URL = "https://academy.yattatecnologia.com";

/** URL publica do Academy. Nunca usa request.url, que atras do proxy vira 0.0.0.0. */
export function academyPublicUrl(path = "/") {
  const base = (process.env.ACADEMY_PUBLIC_URL?.trim() || DEFAULT_PUBLIC_URL).replace(/\/+$/, "");
  return new URL(path, `${base}/`);
}

export const evaLoginUrl = "https://crm.yattatecnologia.com/academy";
