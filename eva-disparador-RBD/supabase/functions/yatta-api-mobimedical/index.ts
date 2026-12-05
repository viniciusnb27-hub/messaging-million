import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { createMemoryRateLimiter } from "../pedidos-order-core/core.ts";
import {
  createMobimedicalHandler,
  type EligibilityResult,
  type IntrospectResult,
  type LifeRow,
  type ListResult,
  type Refusal,
  type WriteResult,
} from "./core.ts";

// verify_jwt = false: quem chama é o parceiro, com o token de yatta-api-token.
// Desligada até EVA_API_MOBIMEDICAL_ENABLED=true. As RPCs eva_api_mm_* ainda não têm migration:
// o desenho está em yatta-api/rascunhos/mobimedical-api-rpcs.sql e precisa entrar antes de ligar.
const limiter = createMemoryRateLimiter(120, 60_000);
const eligibilityLimiter = createMemoryRateLimiter(60, 60_000);

const service = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { auth: { persistSession: false, autoRefreshToken: false } },
);

async function call<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await service.rpc(name, args);
  if (error) throw error;
  return data as T;
}

Deno.serve(
  createMobimedicalHandler({
    enabled: Deno.env.get("EVA_API_MOBIMEDICAL_ENABLED") === "true",
    environment:
      Deno.env.get("EVA_API_MOBIMEDICAL_ENVIRONMENT") === "sandbox" ? "sandbox" : "production",
    allow: (key, bucket) =>
      (bucket === "eligibility" ? eligibilityLimiter : limiter)(key, Date.now()).allowed,
    log: (event) => console.error(JSON.stringify(event)),
    introspect: (tokenHash) =>
      call<IntrospectResult>("eva_api_token_introspect", { p_token_hash: tokenHash }),
    store: {
      listLives: (scope, input) =>
        call<ListResult>("eva_api_mm_lives_list", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_company_id: input.companyId,
          p_limit: input.limit,
          p_cursor: input.cursor,
          p_status: input.status,
          p_external_id: input.externalId,
        }),
      addLife: (scope, input) =>
        call<WriteResult>("eva_api_mm_life_add", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_company_id: input.companyId,
          p_idempotency_key: input.idempotencyKey,
          p_request_hash: input.requestHash,
          p_external_id: input.externalId,
          p_full_name: input.fullName,
          p_cpf: input.cpf,
          p_phone: input.phone,
        }),
      getLife: (scope, lifeId) =>
        call<{ life: LifeRow } | Refusal>("eva_api_mm_life_get", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_life_id: lifeId,
        }),
      cancelLife: (scope, input) =>
        call<WriteResult>("eva_api_mm_life_cancel", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_life_id: input.lifeId,
          p_idempotency_key: input.idempotencyKey,
          p_request_hash: input.requestHash,
          p_reason_code: input.reasonCode,
        }),
      listCompanies: (scope, input) =>
        call("eva_api_mm_companies_list", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_limit: input.limit,
          p_cursor: input.cursor,
        }),
      getCompany: (scope, companyId) =>
        call("eva_api_mm_company_get", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_company_id: companyId,
        }),
      suspendLife: (scope, input) =>
        call<WriteResult>("eva_api_mm_life_suspend", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_life_id: input.lifeId,
          p_idempotency_key: input.idempotencyKey,
          p_request_hash: input.requestHash,
          p_reason_code: input.reasonCode,
        }),
      reactivateLife: (scope, input) =>
        call<WriteResult>("eva_api_mm_life_reactivate", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_life_id: input.lifeId,
          p_idempotency_key: input.idempotencyKey,
          p_request_hash: input.requestHash,
          p_cpf: input.cpf,
        }),
      createBatch: (scope, input) =>
        call("eva_api_mm_life_batch_create", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_company_id: input.companyId,
          p_idempotency_key: input.idempotencyKey,
          p_request_hash: input.requestHash,
          p_items: input.items,
        }),
      getBatch: (scope, batchId) =>
        call("eva_api_mm_life_batch_get", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_batch_id: batchId,
        }),
      getUsage: (scope, input) =>
        call("eva_api_mm_company_usage", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_company_id: input.companyId,
          p_period: input.period,
        }),
      listInvoices: (scope, input) =>
        call("eva_api_mm_company_invoices", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_company_id: input.companyId,
          p_limit: input.limit,
          p_cursor: input.cursor,
        }),
      checkEligibility: (scope, cpf) =>
        call<EligibilityResult>("eva_api_mm_eligibility_check", {
          p_api_client_id: scope.apiClientId,
          p_empresa_id: scope.empresaId,
          p_cpf: cpf,
        }),
    },
  }),
);
