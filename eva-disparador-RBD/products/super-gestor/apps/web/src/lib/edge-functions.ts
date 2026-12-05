/**
 * Nomes das Edge Functions e buckets do Gestor no projeto Supabase do EVA.
 *
 * O banco do GestorFlow mudou para dentro do EVA: as tabelas, views e comandos
 * ficam no schema `gestor`, as Edge Functions ganharam o prefixo `gestor-`
 * (ex.: `asset-operations` → `gestor-asset-operations`) e os buckets também.
 * O prefixo fica só aqui; o resto do app passa o nome curto da função.
 */

/** Schema do Postgres exposto para o Gestor no projeto do EVA. */
export const GESTOR_DB_SCHEMA = "gestor";

/** Prefixo das Edge Functions e buckets do Gestor no projeto do EVA. */
export const GESTOR_PREFIX = "gestor-";

/** Nome publicado da Edge Function (`asset-operations` → `gestor-asset-operations`). */
export function gestorFunction(name: string): string {
  return `${GESTOR_PREFIX}${name}`;
}

/** URL pública da Edge Function no projeto Supabase informado. */
export function gestorFunctionUrl(supabaseUrl: string, name: string): string {
  return `${supabaseUrl.replace(/\/+$/, "")}/functions/v1/${gestorFunction(name)}`;
}

/** Id do bucket do Gestor no Storage (`vehicle-photos` → `gestor-vehicle-photos`). */
export function gestorBucket(name: string): string {
  return `${GESTOR_PREFIX}${name}`;
}
