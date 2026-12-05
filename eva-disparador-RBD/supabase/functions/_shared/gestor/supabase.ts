import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";

// Projeto Supabase compartilhado com a EVA: tabelas, views e comandos do
// GestorFlow ficam no schema `gestor` (as funções internas, em gestor_private,
// não são expostas pela API).

export function serviceClient() {
  const url = Deno.env.get("SUPABASE_URL");
  const serviceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceRole) {
    throw new Error("Supabase service credentials are not configured.");
  }
  return createClient(url, serviceRole, {
    db: { schema: "gestor" },
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });
}

export function authenticatedClient(request: Request) {
  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const authorization = request.headers.get("authorization");
  if (!url || !anonKey || !authorization) {
    throw new Error("Authenticated Supabase context is not configured.");
  }

  return createClient(url, anonKey, {
    db: { schema: "gestor" },
    global: {
      headers: {
        authorization,
      },
    },
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });
}
