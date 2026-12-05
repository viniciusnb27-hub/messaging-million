import {
  asaasCustomerList,
  asaasCustomerLock,
  resolveAsaasCustomer,
  selectAsaasCustomer,
} from "../_shared/asaas-customer.ts";
import { asaasRuntimeToken } from "../_shared/asaas-runtime-token.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
  fetchWithTimeout,
} from "../_shared/request-security.ts";
import { asaasApiBaseUrl } from "../_shared/asaas-environment.ts";

const MOBIMEDICAL_EMPRESA_ID = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const NOMINAL_AMOUNT_CENTS = 500;

const schema = z
  .object({
    action: z.literal("create_nominal_pix"),
    idempotency_key: z.string().uuid(),
    customer: z
      .object({
        name: z.string().trim().min(3).max(120),
        cpf: z
          .string()
          .trim()
          .regex(/^\d{11}$/),
        mobile_phone: z
          .string()
          .trim()
          .regex(/^\d{10,13}$/),
      })
      .strict(),
    due_date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    acknowledge_external_effect: z.literal(true),
  })
  .strict();

type Input = z.infer<typeof schema>;

function providerError(status: number): HttpError {
  if (status === 400 || status === 404 || status === 422) {
    return new HttpError(424, "asaas_request_rejected", "O Asaas recusou a cobrança de teste.");
  }
  return new HttpError(503, "asaas_unavailable", "O Asaas está indisponível no momento.");
}

async function customerFingerprint(value: string): Promise<string> {
  const pepper = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!pepper) throw new HttpError(500, "missing_configuration", "Configuração indisponível.");
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(pepper),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const digest = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest), (entry) => entry.toString(16).padStart(2, "0")).join(
    "",
  );
}

function isTodayOrTomorrow(value: string): boolean {
  const date = new Date(`${value}T12:00:00-03:00`);
  if (Number.isNaN(date.getTime())) return false;
  const today = new Date();
  const min = new Date(today.getFullYear(), today.getMonth(), today.getDate());
  const max = new Date(min);
  max.setDate(max.getDate() + 2);
  return date >= min && date <= max;
}

function headers(token: string): HeadersInit {
  return {
    accept: "application/json",
    "content-type": "application/json",
    access_token: token,
    "user-agent": "EVA-MobiMedical/nominal-pix-test",
  };
}

async function asaasJson(token: string, path: string, init?: RequestInit): Promise<unknown> {
  const url = `${asaasApiBaseUrl()}${path}`;
  let response: Response;
  try {
    response = await fetchWithTimeout(url, { ...init, headers: headers(token) }, 15_000);
  } catch {
    throw new HttpError(503, "asaas_unavailable", "O Asaas está indisponível no momento.");
  }
  if (!response.ok) throw providerError(response.status);
  try {
    return await response.json();
  } catch {
    throw new HttpError(502, "asaas_invalid_response", "O Asaas retornou uma resposta inválida.");
  }
}

/** Shared customer rule (_shared/asaas-customer.ts) with this function's errors. */
function customerFailure(code: string): never {
  throw new HttpError(
    409,
    `asaas_customer_${code}`,
    code === "customer_busy"
      ? "Outra cobrança deste CPF está em andamento. Tente de novo em um minuto."
      : "Não foi possível identificar o cliente deste CPF no Asaas. Confira no painel do Asaas.",
  );
}

function paymentDetails(
  value: unknown,
): { id: string; status: string; customerId: string | null } | null {
  if (typeof value !== "object" || value === null) return null;
  const item = value as { id?: unknown; status?: unknown; customer?: unknown };
  return typeof item.id === "string" && typeof item.status === "string"
    ? {
        id: item.id,
        status: item.status,
        customerId: typeof item.customer === "string" ? item.customer : null,
      }
    : null;
}

function pixDetails(value: unknown): { payload: string; expirationDate?: string } | null {
  if (typeof value !== "object" || value === null) return null;
  const item = value as { payload?: unknown; expirationDate?: unknown };
  return typeof item.payload === "string" && item.payload.length > 0
    ? {
        payload: item.payload,
        ...(typeof item.expirationDate === "string" ? { expirationDate: item.expirationDate } : {}),
      }
    : null;
}

async function finishUnknown(
  service: ReturnType<typeof createServiceClient>,
  actorId: string,
  idempotencyKey: string,
) {
  await service.rpc("eva_asaas_nominal_pix_finish", {
    p_actor_user_id: actorId,
    p_idempotency_key: idempotencyKey,
    p_status: "UNKNOWN",
    p_error_code: "provider_outcome_unknown",
  });
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input: Input = await readValidatedJson(request, schema);
    if (!isTodayOrTomorrow(input.due_date)) {
      throw new HttpError(
        400,
        "invalid_due_date",
        "O vencimento do teste deve ser hoje ou nos próximos dois dias.",
      );
    }
    const service = createServiceClient();
    const userClient = createUserClient(request);
    // Public service-role wrapper: the private schema is not exposed by PostgREST.
    const { data: owner, error: ownerError } = await service.rpc("eva_service_is_c_level_owner", {
      p_user_id: actor.id,
    });
    if (ownerError || owner !== true) {
      throw new HttpError(
        403,
        "eva_c_level_owner_required",
        "Controle restrito ao proprietário C-Level da EVA.",
      );
    }
    const { data: financeAccess, error: financeAccessError } = await userClient
      .rpc("eva_finance_my_access", { p_empresa_id: MOBIMEDICAL_EMPRESA_ID })
      .maybeSingle();
    if (
      financeAccessError ||
      (financeAccess as { can_govern?: unknown } | null)?.can_govern !== true
    ) {
      throw new HttpError(
        403,
        "finance_governance_required",
        "Governança financeira C-Level obrigatória.",
      );
    }
    const { data: settings, error: settingsError } = await service
      .from("eva_finance_settings")
      .select("gateway_provider,gateway_mode")
      .eq("empresa_id", MOBIMEDICAL_EMPRESA_ID)
      .maybeSingle();
    if (
      settingsError ||
      settings?.gateway_provider !== "asaas" ||
      settings.gateway_mode !== "live"
    ) {
      throw new HttpError(
        409,
        "asaas_production_not_enabled",
        "Asaas em produção ainda não está configurado.",
      );
    }
    const cpfFingerprint = await customerFingerprint(input.customer.cpf);
    const { data: claim, error: claimError } = await service.rpc("eva_asaas_nominal_pix_claim", {
      p_actor_user_id: actor.id,
      p_idempotency_key: input.idempotency_key,
      p_cpf_fingerprint: cpfFingerprint,
      p_amount_cents: NOMINAL_AMOUNT_CENTS,
      p_due_date: input.due_date,
    });
    if (claimError || !claim || typeof claim !== "object") {
      throw new HttpError(
        503,
        "nominal_pix_request_unavailable",
        "Não foi possível reservar a cobrança de teste.",
      );
    }
    const claimResult = claim as {
      outcome?: unknown;
      external_reference?: unknown;
      provider_payment_id?: unknown;
      status?: unknown;
    };
    const externalReference =
      typeof claimResult.external_reference === "string" ? claimResult.external_reference : null;
    if (!externalReference)
      throw new HttpError(
        503,
        "nominal_pix_request_unavailable",
        "Referência de teste indisponível.",
      );
    if (claimResult.outcome === "in_progress")
      throw new HttpError(
        409,
        "nominal_pix_in_progress",
        "A cobrança de teste ainda está sendo processada.",
      );
    if (claimResult.outcome === "failed")
      throw new HttpError(
        424,
        "asaas_request_rejected",
        "A solicitação anterior foi recusada pelo Asaas.",
      );
    const mayCreateProviderPayment = claimResult.outcome === "claimed";

    const { data: token, error: tokenError } = await asaasRuntimeToken(service);
    if (tokenError || typeof token !== "string" || !token.trim()) {
      throw new HttpError(409, "asaas_credential_unavailable", "Credencial Asaas indisponível.");
    }
    const key = token.trim();
    let payment: { id: string; status: string; customerId: string | null } | null =
      typeof claimResult.provider_payment_id === "string"
        ? { id: claimResult.provider_payment_id, status: "PENDING", customerId: null }
        : null;
    let paymentPersisted = claimResult.outcome === "created";
    try {
      if (!payment) {
        const existingPayments = await asaasJson(
          key,
          `/payments?externalReference=${encodeURIComponent(externalReference)}`,
        );
        payment =
          typeof existingPayments === "object" &&
          existingPayments !== null &&
          Array.isArray((existingPayments as { data?: unknown }).data)
            ? paymentDetails((existingPayments as { data: unknown[] }).data[0])
            : null;
      }
      if (!payment && !mayCreateProviderPayment) {
        throw new HttpError(
          409,
          "nominal_pix_outcome_unknown",
          "O resultado da cobrança anterior é indeterminado; reconcilie no Asaas antes de tentar outra.",
        );
      }
      let providerCustomerId: string | null = payment?.customerId ?? null;
      const wanted = {
        document: input.customer.cpf,
        legalName: input.customer.name,
        externalReference,
      };
      const searchCustomers = async () =>
        asaasCustomerList(
          await asaasJson(
            key,
            `/customers?cpfCnpj=${encodeURIComponent(input.customer.cpf)}&limit=100&offset=0`,
          ),
          customerFailure,
        );
      if (payment && !providerCustomerId) {
        providerCustomerId = selectAsaasCustomer(
          await searchCustomers(),
          wanted,
          customerFailure,
        ).customerId;
      }
      if (!payment) {
        // One customer per CPF: deleted ones skipped, duplicates chosen
        // deterministically, and a parallel request never creates another.
        providerCustomerId = (
          await resolveAsaasCustomer({
            wanted,
            fail: customerFailure,
            lock: asaasCustomerLock(service, key, input.customer.cpf),
            search: searchCustomers,
            read: (id) => asaasJson(key, `/customers/${encodeURIComponent(id)}`),
            // Cliente reaproveitado com outro nome no Asaas: manda o nome da EVA uma vez (nunca o CPF).
            rename: (id, name) =>
              asaasJson(key, `/customers/${encodeURIComponent(id)}`, {
                method: "POST",
                body: JSON.stringify({ name }),
              }),
            create: () =>
              asaasJson(key, "/customers", {
                method: "POST",
                body: JSON.stringify({
                  name: input.customer.name,
                  cpfCnpj: input.customer.cpf,
                  mobilePhone: input.customer.mobile_phone,
                  notificationDisabled: true,
                  externalReference,
                }),
              }),
          })
        ).customerId;
        if (!providerCustomerId)
          throw new HttpError(
            502,
            "asaas_invalid_response",
            "O Asaas não retornou o cliente do teste.",
          );
        payment = paymentDetails(
          await asaasJson(key, "/payments", {
            method: "POST",
            body: JSON.stringify({
              customer: providerCustomerId,
              billingType: "PIX",
              value: 5,
              dueDate: input.due_date,
              description: "Teste nominal EVA MobiMedical",
              externalReference,
            }),
          }),
        );
        if (!payment)
          throw new HttpError(
            502,
            "asaas_invalid_response",
            "O Asaas não retornou a cobrança do teste.",
          );
      }
      if (!payment || !providerCustomerId) {
        throw new HttpError(
          502,
          "asaas_invalid_response",
          "O Asaas não retornou os identificadores do teste.",
        );
      }
      if (!paymentPersisted) {
        const { error: finishError } = await service.rpc("eva_asaas_nominal_pix_finish", {
          p_actor_user_id: actor.id,
          p_idempotency_key: input.idempotency_key,
          p_status: "CREATED",
          p_provider_customer_id: providerCustomerId,
          p_provider_payment_id: payment.id,
          p_error_code: null,
        });
        if (finishError)
          throw new HttpError(
            503,
            "nominal_pix_receipt_unavailable",
            "O recibo interno do teste não pôde ser registrado.",
          );
        paymentPersisted = true;
      }
      const pix = pixDetails(
        await asaasJson(key, `/payments/${encodeURIComponent(payment.id)}/pixQrCode`),
      );
      if (!pix)
        throw new HttpError(
          502,
          "asaas_invalid_response",
          "O Asaas não retornou o PIX copia e cola.",
        );
      return jsonResponse(request, 200, {
        ok: true,
        amount_cents: NOMINAL_AMOUNT_CENTS,
        payment_id: payment.id,
        payment_status: payment.status,
        pix_copy_paste: pix.payload,
        ...(pix.expirationDate ? { expires_at: pix.expirationDate } : {}),
      });
    } catch (error) {
      if (
        !paymentPersisted &&
        !(error instanceof HttpError && error.code === "asaas_request_rejected")
      ) {
        await finishUnknown(service, actor.id, input.idempotency_key);
      }
      if (error instanceof HttpError && error.code === "asaas_request_rejected") {
        await service.rpc("eva_asaas_nominal_pix_finish", {
          p_actor_user_id: actor.id,
          p_idempotency_key: input.idempotency_key,
          p_status: "FAILED",
          p_error_code: "provider_request_rejected",
        });
      }
      throw error;
    }
  } catch (error) {
    return errorResponse(request, error);
  }
});
