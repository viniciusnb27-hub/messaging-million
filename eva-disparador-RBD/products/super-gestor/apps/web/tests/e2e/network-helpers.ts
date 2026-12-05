/**
 * Classifica requisições nas specs que garantem "nenhuma chamada externa".
 *
 * O app roda em qualquer porta local (5173 por padrão, ou PLAYWRIGHT_BASE_URL).
 * Tudo que sai da própria origem do app, ou de um host de loopback, é servido
 * pela máquina (módulos do Vite, como /src/lib/supabase.ts, ou a API mock) e não
 * é chamada a provider. Qualquer outro host conta como externo.
 */
const LOOPBACK_HOSTS = new Set(["127.0.0.1", "localhost", "[::1]"]);

export function appOrigin(baseURL: string | undefined): string {
  return new URL(baseURL ?? "http://127.0.0.1:5173").origin;
}

/** Requisição para a origem do próprio app (página, módulos e assets do dev server). */
export function isAppRequest(url: string, baseURL: string | undefined): boolean {
  try {
    return new URL(url).origin === appOrigin(baseURL);
  } catch {
    return false;
  }
}

/** Requisição que não sai da máquina: origem do app ou host de loopback via http(s). */
export function isLocalRequest(url: string, baseURL: string | undefined): boolean {
  if (isAppRequest(url, baseURL)) return true;
  try {
    const parsed = new URL(url);
    return (
      (parsed.protocol === "http:" || parsed.protocol === "https:") &&
      LOOPBACK_HOSTS.has(parsed.hostname)
    );
  } catch {
    return false;
  }
}
