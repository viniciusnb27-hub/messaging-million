import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createServiceClient,
  errorResponse,
  fetchWithTimeout,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  requireInternalOrServiceRoleRequest,
  requirePost,
} from "../_shared/request-security.ts";
import {
  collectContabo,
  collectGithub,
  collectSupabase,
  competenceMonths,
  fetchPtax,
  InfraBillingError,
  sanitizeContaboPrices,
  type Fetcher,
  type RawReading,
  type Reading,
  type SupplierKey,
} from "../_shared/infra-billing.ts";

// Coletor diário do custo de GitHub, Supabase e Contabo para contas a pagar (flag
// eva.infra_billing_sync, padrão OFF). Só o agendador chama (x-eva-scheduler-secret ou service
// role). Nenhum dos três tem API de fatura: lê o custo real que cada um expõe, converte para BRL
// pelo PTAX e entrega ao banco (eva_infra_billing_tick), que só atualiza contas 'pending'.
// Secrets (opcionais; fornecedor sem secret vira erro `secret_missing` no painel, sem falhar os outros):
//   GITHUB_BILLING_TOKEN, SUPABASE_MANAGEMENT_TOKEN,
//   CONTABO_CLIENT_ID, CONTABO_CLIENT_SECRET, CONTABO_API_USER, CONTABO_API_PASSWORD.
// Nunca loga token, senha nem corpo de resposta: só código fixo.
const TIMEOUT_MS = 15_000;
const GITHUB_ORGS = (Deno.env.get("GITHUB_BILLING_ORGS") ?? "yattatecnologia,YattaTecnologiaTI")
  .split(",")
  .map((org) => org.trim())
  .filter(Boolean);
const SUPABASE_ORG = Deno.env.get("SUPABASE_BILLING_ORG")?.trim() || "sgfpbwjxrqedpzgyiedg";

const fetcher: Fetcher = (url, init) => fetchWithTimeout(url, init, TIMEOUT_MS);
const secret = (name: string) => Deno.env.get(name)?.trim() || "";

type EmpresaConfig = {
  empresaId: string;
  suppliers: Record<SupplierKey, { dueDay: number; extra: Record<string, unknown> }>;
};

const errorCode = (error: unknown) =>
  error instanceof InfraBillingError
    ? error.code
    : error instanceof HttpError
      ? error.code
      : "unexpected_error";

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireInternalOrServiceRoleRequest(request);
    const service = createServiceClient();
    const { data, error } = await service.rpc("eva_infra_billing_enabled_empresas");
    if (error) throw new HttpError(503, "infra_billing_config_unavailable", "Indisponível.");
    const empresas = (data ?? []) as EmpresaConfig[];
    if (empresas.length === 0) return jsonResponse(request, 200, { enabled: false, empresas: 0 });

    const now = new Date();
    const months = competenceMonths(now);
    const monthList = [months.previous, months.current];
    const errors: { supplier_key: SupplierKey; code: string }[] = [];

    // Leituras que valem para todas as empresas (a conta é a mesma): uma chamada por fornecedor.
    const github: RawReading[] = [];
    const supabase: RawReading[] = [];
    const githubToken = secret("GITHUB_BILLING_TOKEN");
    if (!githubToken) errors.push({ supplier_key: "infra_github", code: "secret_missing" });
    else {
      try {
        for (const month of monthList)
          github.push(
            await collectGithub({ fetcher, token: githubToken, orgs: GITHUB_ORGS, month }),
          );
      } catch (e) {
        github.length = 0;
        errors.push({ supplier_key: "infra_github", code: errorCode(e) });
      }
    }

    const fxCache = new Map<string, number>();
    const fx = async (currency: "USD" | "EUR") => {
      const cached = fxCache.get(currency);
      if (cached) return cached;
      const rate = await fetchPtax(fetcher, currency, now);
      fxCache.set(currency, rate);
      return rate;
    };
    const withFx = async (raw: RawReading): Promise<Reading> => ({
      ...raw,
      fx_rate: raw.currency === "BRL" ? null : await fx(raw.currency),
    });

    const results: Record<string, unknown> = {};
    for (const empresa of empresas) {
      const empresaErrors = [...errors];
      const readings: Reading[] = [];
      const addAll = async (key: SupplierKey, raws: RawReading[]) => {
        try {
          for (const raw of raws) readings.push(await withFx(raw));
        } catch (e) {
          empresaErrors.push({ supplier_key: key, code: errorCode(e) });
        }
      };
      await addAll("infra_github", github);

      const supabaseToken = secret("SUPABASE_MANAGEMENT_TOKEN");
      if (!supabaseToken)
        empresaErrors.push({ supplier_key: "infra_supabase", code: "secret_missing" });
      else {
        try {
          const planOverride = Number(empresa.suppliers?.infra_supabase?.extra?.supabasePlanUsd);
          const raws: RawReading[] = [];
          for (const month of monthList)
            raws.push(
              await collectSupabase({
                fetcher,
                token: supabaseToken,
                orgSlug: SUPABASE_ORG,
                month,
                planUsdOverride: planOverride > 0 ? planOverride : null,
              }),
            );
          supabase.length = 0;
          supabase.push(...raws);
        } catch (e) {
          empresaErrors.push({ supplier_key: "infra_supabase", code: errorCode(e) });
        }
      }
      await addAll("infra_supabase", supabase);

      const contabo = {
        clientId: secret("CONTABO_CLIENT_ID"),
        clientSecret: secret("CONTABO_CLIENT_SECRET"),
        apiUser: secret("CONTABO_API_USER"),
        apiPassword: secret("CONTABO_API_PASSWORD"),
      };
      if (Object.values(contabo).some((value) => !value)) {
        empresaErrors.push({ supplier_key: "infra_contabo", code: "secret_missing" });
      } else {
        try {
          const prices = sanitizeContaboPrices(
            empresa.suppliers?.infra_contabo?.extra?.contaboPrices,
          );
          const raws: RawReading[] = [];
          for (const month of monthList)
            raws.push(
              await collectContabo({
                fetcher,
                ...contabo,
                prices,
                month,
                requestId: () => crypto.randomUUID(),
              }),
            );
          await addAll("infra_contabo", raws);
        } catch (e) {
          empresaErrors.push({ supplier_key: "infra_contabo", code: errorCode(e) });
        }
      }

      const { data: tick, error: tickError } = await service.rpc("eva_infra_billing_tick", {
        p_empresa_id: empresa.empresaId,
        p_readings: { readings, errors: empresaErrors },
      });
      if (tickError) {
        logEvent("infra_billing_tick_failed", { level: "error", empresa_id: empresa.empresaId });
        results[empresa.empresaId] = "error:tick_failed";
      } else {
        results[empresa.empresaId] = tick;
      }
      for (const failure of empresaErrors)
        logEvent("infra_billing_supplier_failed", {
          level: "warn",
          empresa_id: empresa.empresaId,
          supplier: failure.supplier_key,
          reason_code: failure.code,
        });
    }
    return jsonResponse(request, 200, { enabled: true, results });
  } catch (error) {
    return errorResponse(request, error);
  }
});
