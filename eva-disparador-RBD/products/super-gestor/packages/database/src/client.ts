import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "./database.types.js";

/**
 * Schema do Gestor no projeto Supabase do EVA. Tabelas, views e comandos
 * ficam em `gestor`; as funções internas ficam em `gestor_private` (não exposto).
 */
export const GESTOR_DB_SCHEMA = "gestor";

export type GestorDatabaseClient = SupabaseClient<Database, typeof GESTOR_DB_SCHEMA>;

export function createBrowserDatabaseClient(url: string, anonKey: string): GestorDatabaseClient {
  return createClient<Database, typeof GESTOR_DB_SCHEMA>(url, anonKey, {
    db: { schema: GESTOR_DB_SCHEMA },
    auth: {
      persistSession: true,
      autoRefreshToken: true,
      detectSessionInUrl: true,
    },
  });
}

export function createServerDatabaseClient(
  url: string,
  serviceRoleKey: string,
): GestorDatabaseClient {
  return createClient<Database, typeof GESTOR_DB_SCHEMA>(url, serviceRoleKey, {
    db: { schema: GESTOR_DB_SCHEMA },
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });
}
