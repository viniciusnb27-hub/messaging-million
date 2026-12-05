import { createClient } from "@supabase/supabase-js";
import { GESTOR_DB_SCHEMA } from "./edge-functions";
import { env } from "./env";

// O Gestor roda no projeto Supabase do EVA: tabelas, views e comandos ficam no schema `gestor`.
export const supabase = createClient(env.supabaseUrl, env.supabaseAnonKey, {
  db: { schema: GESTOR_DB_SCHEMA },
  auth: {
    persistSession: true,
    autoRefreshToken: true,
    detectSessionInUrl: true,
  },
});
