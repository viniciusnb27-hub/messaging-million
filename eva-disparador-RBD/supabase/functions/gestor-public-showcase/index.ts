// GET /functions/v1/gestor-public-showcase?tenant=<slug>
// Vitrine pública (sem login, verify_jwt = false): veículos disponíveis com
// preço anunciado e URL assinada curta da foto de capa. A função SQL
// gestor.public_vehicle_showcase só é executável pelo service_role e nunca
// devolve placa, Renavam, chassi, custos, margem, preço mínimo ou reserva.
import { gestorServe } from "../_shared/gestor/serve.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";
import {
  handleShowcaseRequest,
  parseAllowedTenants,
  PHOTO_BUCKET,
  type ShowcaseCacheEntry,
  type ShowcaseRow,
} from "./handler.ts";

// Só os tenants listados têm site público (padrão: celomar-patrimonio).
const allowedTenants = parseAllowedTenants(Deno.env.get("GESTOR_PUBLIC_SHOWCASE_TENANTS"));
// Cache por worker: evita refazer a consulta e as URLs assinadas a cada acesso.
const cache = new Map<string, ShowcaseCacheEntry>();

gestorServe((request) =>
  handleShowcaseRequest(request, {
    allowedTenants,
    cache,
    async loadShowcase(slug, maxItems) {
      const { data, error } = await serviceClient().rpc("public_vehicle_showcase", {
        tenant_slug: slug,
        max_items: maxItems,
      });
      if (error) throw new Error(error.message);
      return (data ?? []) as ShowcaseRow[];
    },
    async signPhotos(paths, seconds) {
      const { data, error } = await serviceClient()
        .storage.from(PHOTO_BUCKET)
        .createSignedUrls(paths, seconds);
      if (error) throw new Error(error.message);
      const signed = new Map<string, string>();
      for (const item of data ?? []) {
        if (item.path && item.signedUrl && !item.error) signed.set(item.path, item.signedUrl);
      }
      return signed;
    },
    log(message, detail) {
      console.error(message, JSON.stringify(detail));
    },
  }),
);
