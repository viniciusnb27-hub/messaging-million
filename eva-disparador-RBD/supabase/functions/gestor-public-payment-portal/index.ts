import { gestorServe } from "../_shared/gestor/serve.ts";
import { decryptJson, encryptJson, sha256 } from "../_shared/gestor/crypto.ts";
import { constantTimeEqual } from "../_shared/gestor/hmac.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import {
  normalizeGateway,
  paymentProvider,
  PaymentRoutingError,
  portalPaymentView,
  providerContext,
  type ReceivableSource,
  resolvePaymentGateway,
} from "../_shared/gestor/payment-gateway.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";
import {
  CHALLENGE_MINUTES,
  decoyVerificationMessage,
  demoOtpAllowed,
  isUuid,
  type LookupLimits,
  lookupAcceptedBody,
  lookupLimits,
  RATE_LIMIT_MESSAGE,
  requestIp,
} from "./portal-security.ts";
import {
  type FamilyPortalAction,
  type FamilyPortalClient,
  handleFamilyPortalAction,
  isFamilyPortalAction,
} from "./family-portal.ts";
import {
  maskedPlatesByAsset,
  PUBLIC_RECEIVABLE_COLUMNS,
  publicReceivable,
  type Row,
  vehicleAssetIds,
} from "./receivable-view.ts";

type Action = "request" | "verify" | "list" | "issue" | "status" | FamilyPortalAction;

interface PublicPaymentPortalConfig {
  enabled: boolean;
  requireOtp: boolean;
  lookupIdentifiers: Array<"CPF" | "CNPJ">;
  allowedMethods: Array<"PIX" | "BOLETO">;
  tokenMinutes: number;
  maxAttempts: number;
  lookupLimits: LookupLimits;
}

const noStoreHeaders = {
  "cache-control": "no-store, max-age=0",
  pragma: "no-cache",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
};

function portalConfig(config: Record<string, unknown>): PublicPaymentPortalConfig {
  const raw = (config.publicPaymentPortal ?? {}) as Record<string, unknown>;
  return {
    enabled: raw.enabled === true,
    requireOtp: raw.requireOtp !== false,
    lookupIdentifiers: Array.isArray(raw.lookupIdentifiers)
      ? raw.lookupIdentifiers.filter(
          (value): value is "CPF" | "CNPJ" => value === "CPF" || value === "CNPJ",
        )
      : ["CPF", "CNPJ"],
    allowedMethods: Array.isArray(raw.allowedMethods)
      ? raw.allowedMethods.filter(
          (value): value is "PIX" | "BOLETO" => value === "PIX" || value === "BOLETO",
        )
      : ["PIX", "BOLETO"],
    tokenMinutes: Math.min(Math.max(Number(raw.tokenMinutes ?? 15), 1), 60),
    maxAttempts: Math.min(Math.max(Number(raw.maxAttempts ?? 5), 1), 10),
    lookupLimits: lookupLimits(raw.lookupLimits),
  };
}

const normalizeIdentifier = (value: string) => value.replace(/\D/g, "");
function identifierType(value: string): "CPF" | "CNPJ" {
  if (value.length === 11) return "CPF";
  if (value.length === 14) return "CNPJ";
  throw new Error("CPF ou CNPJ inválido.");
}
function randomDigits(length: number): string {
  const bytes = crypto.getRandomValues(new Uint8Array(length));
  return Array.from(bytes, (value) => String(value % 10)).join("");
}
function randomToken(): string {
  return Array.from(crypto.getRandomValues(new Uint8Array(32)))
    .map((value) => value.toString(16).padStart(2, "0"))
    .join("");
}

async function fingerprint(request: Request) {
  const pepper = Deno.env.get("GESTOR_PUBLIC_PAYMENT_SECURITY_PEPPER") ?? "local-demo";
  const ip = requestIp(request);
  const ua = request.headers.get("user-agent") ?? "unknown";
  return {
    ipHash: await sha256(`${pepper}:ip:${ip}`),
    userAgentHash: await sha256(`${pepper}:ua:${ua}`),
  };
}

async function resolveTenant(client: ReturnType<typeof serviceClient>, tenantSlug: string) {
  const { data, error } = await client
    .from("platform_tenants")
    .select("organization_id,config,status")
    .eq("slug", tenantSlug)
    .eq("status", "ACTIVE")
    .single();
  if (error || !data) throw new Error("Portal não encontrado.");
  return {
    organizationId: String(data.organization_id),
    config: (data.config ?? {}) as Record<string, unknown>,
  };
}

async function validateSession(client: ReturnType<typeof serviceClient>, rawToken: string) {
  const pepper = Deno.env.get("GESTOR_PUBLIC_PAYMENT_SECURITY_PEPPER") ?? "local-demo";
  const tokenHash = await sha256(`${pepper}:session:${rawToken}`);
  const { data, error } = await client
    .from("public_payment_sessions")
    .select(
      "id,organization_id,customer_account_id,counterparty_id,payment_portal_subject_id,status,expires_at",
    )
    .eq("token_hash", tokenHash)
    .single();
  if (
    error ||
    !data ||
    data.status !== "ACTIVE" ||
    new Date(String(data.expires_at)).getTime() <= Date.now()
  ) {
    throw new Error("Sessão expirada ou inválida.");
  }
  await client
    .from("public_payment_sessions")
    .update({ last_used_at: new Date().toISOString() })
    .eq("id", data.id);
  return {
    id: String(data.id),
    organizationId: String(data.organization_id),
    customerAccountId: String(data.customer_account_id),
    counterpartyId: data.counterparty_id ? String(data.counterparty_id) : undefined,
    subjectId: data.payment_portal_subject_id ? String(data.payment_portal_subject_id) : undefined,
  };
}

async function listReceivables(
  client: ReturnType<typeof serviceClient>,
  organizationId: string,
  customerAccountId: string,
  encryptionKey: string,
) {
  const { data, error } = await client
    .from("app_public_payment_directory_v2")
    .select(PUBLIC_RECEIVABLE_COLUMNS)
    .eq("organization_id", organizationId)
    .eq("customer_account_id", customerAccountId)
    .order("due_date");
  if (error) throw error;
  const rows = (data ?? []) as unknown as Row[];

  // Venda e locação de veículo: placa mascarada a partir do dado cifrado.
  let plates = new Map<string, string>();
  const assetIds = vehicleAssetIds(rows);
  if (assetIds.length) {
    const { data: vehicles, error: vehicleError } = await client
      .from("vehicles")
      .select("asset_id,encrypted_vehicle_data")
      .eq("organization_id", organizationId)
      .in("asset_id", assetIds);
    if (vehicleError) throw vehicleError;
    plates = await maskedPlatesByAsset((vehicles ?? []) as Row[], (ciphertext) =>
      decryptJson(ciphertext, encryptionKey),
    );
  }
  return rows.map((row) => publicReceivable(row, plates));
}

// Registra a busca em public_payment_portal_attempts (migration
// 202610190030) se ela couber no limite por IP e por documento. Conta toda
// busca, com ou sem cliente. Devolve o id da tentativa ou null (limite).
async function registerLookup(
  client: ReturnType<typeof serviceClient>,
  input: {
    organizationId: string;
    ipHash: string;
    identifierType: "CPF" | "CNPJ";
    identifierHash: string;
    limits: LookupLimits;
  },
): Promise<string | null> {
  const { data, error } = await client.rpc("public_payment_portal_register_lookup", {
    target_organization_id: input.organizationId,
    target_ip_hash: input.ipHash,
    target_identifier_type: input.identifierType,
    target_identifier_hash: input.identifierHash,
    ip_limit: input.limits.perIp,
    identifier_limit: input.limits.perIdentifier,
    window_minutes: input.limits.windowMinutes,
  });
  if (error) throw error;
  const result = (data ?? {}) as Record<string, unknown>;
  if (result.allowed !== true || typeof result.attemptId !== "string") return null;
  return result.attemptId;
}

// Grava se a busca achou cliente. Sem cliente, arma o desafio isca com o id
// da tentativa. Falha aqui não muda a resposta (senão ela revelaria o caso).
async function finishLookup(
  client: ReturnType<typeof serviceClient>,
  attemptId: string,
  matched: boolean,
  maxAttempts: number,
  expiresAt: string,
) {
  try {
    await client.rpc("public_payment_portal_finish_lookup", {
      target_attempt_id: attemptId,
      target_matched: matched,
      target_max_attempts: maxAttempts,
      target_expires_at: expiresAt,
    });
  } catch {
    // Sem efeito na resposta.
  }
}

async function decodeCharge(
  client: ReturnType<typeof serviceClient>,
  chargeId: string,
  encryptionKey: string,
) {
  const { data, error } = await client
    .from("charges")
    .select(
      "provider,method,status,amount_cents,due_date,payment_url_ciphertext,pix_copy_paste_ciphertext,boleto_barcode_ciphertext,provider_payload",
    )
    .eq("id", chargeId)
    .single();
  if (error || !data) throw new Error("Cobrança não encontrada.");
  async function value(ciphertext: unknown) {
    if (typeof ciphertext !== "string" || !ciphertext) return undefined;
    const result = await decryptJson(ciphertext, encryptionKey);
    return String(result.value ?? "") || undefined;
  }
  const providerPayload = (data.provider_payload ?? {}) as Record<string, unknown>;
  const boletoBarcode = await value(data.boleto_barcode_ciphertext);
  const paymentUrl = await value(data.payment_url_ciphertext);
  // Cobrança emitida por provedor externo: o adapter grava no provider_payload
  // invoiceUrlCiphertext, bankSlipUrlCiphertext, pixQrCodeCiphertext,
  // pixExpiresAt e boletoBarCodeCiphertext (contrato comum dos adapters).
  const external = paymentProvider(data.provider)?.external === true;
  return {
    gateway: normalizeGateway(data.provider),
    external,
    method: data.method as "PIX" | "BOLETO",
    status: String(data.status ?? ""),
    amountCents: String(data.amount_cents ?? 0),
    dueDate: String(data.due_date ?? "").slice(0, 10),
    paymentUrl,
    invoiceUrl: external ? await value(providerPayload.invoiceUrlCiphertext) : paymentUrl,
    bankSlipUrl: external ? await value(providerPayload.bankSlipUrlCiphertext) : undefined,
    pixCopyPaste: await value(data.pix_copy_paste_ciphertext),
    pixQrCodeImage: external ? await value(providerPayload.pixQrCodeCiphertext) : undefined,
    pixExpiresAt:
      external && providerPayload.pixExpiresAt ? String(providerPayload.pixExpiresAt) : undefined,
    boletoBarcode,
    boletoBarCode: external ? await value(providerPayload.boletoBarCodeCiphertext) : undefined,
  };
}

type DecodedCharge = Awaited<ReturnType<typeof decodeCharge>>;

// Resposta de pagamento emitido: campos antigos (tela atual) + formato
// unificado de todo provedor (portalPaymentView) para a nova tela de segunda via.
function paymentResponse(
  charge: DecodedCharge,
  context: {
    requestId: string;
    installmentId: string;
    snapshot: Record<string, unknown>;
    expiresAt?: string | null;
    extra?: Record<string, unknown>;
  },
) {
  return {
    requestId: context.requestId,
    status: charge.status,
    method: charge.method,
    amountCents: charge.amountCents,
    paymentUrl: charge.paymentUrl,
    pixCopyPaste: charge.pixCopyPaste,
    pixQrCodeImage: charge.pixQrCodeImage,
    pixExpiresAt: charge.pixExpiresAt,
    boletoBarcode: charge.boletoBarcode,
    boletoDigitableLine: charge.external ? charge.boletoBarcode : undefined,
    expiresAt: context.expiresAt ?? undefined,
    ...context.extra,
    ...portalPaymentView({
      gateway: charge.gateway,
      installmentId: context.installmentId,
      dueDate: charge.dueDate,
      snapshot: context.snapshot,
      totalCents: charge.amountCents,
      pixPayload: charge.pixCopyPaste,
      pixEncodedImage: charge.pixQrCodeImage,
      pixExpiresAt: charge.pixExpiresAt ?? context.expiresAt ?? undefined,
      boletoIdentificationField: charge.boletoBarcode,
      boletoBarCode: charge.boletoBarCode,
      bankSlipUrl: charge.bankSlipUrl,
      invoiceUrl: charge.invoiceUrl,
    }),
  };
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  if (request.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);

  try {
    const body = (await request.json()) as Record<string, unknown>;
    const action = String(body.action ?? "") as Action;
    const client = serviceClient();
    const pepper =
      Deno.env.get("GESTOR_PUBLIC_PAYMENT_SECURITY_PEPPER") ??
      Deno.env.get("GESTOR_DATA_ENCRYPTION_KEY") ??
      "local-demo";
    const encryptionKey = Deno.env.get("GESTOR_DATA_ENCRYPTION_KEY");
    if (!encryptionKey) throw new Error("Chave de criptografia não configurada.");
    const requestFingerprint = await fingerprint(request);

    if (action === "request") {
      const tenant = await resolveTenant(client, String(body.tenantSlug ?? ""));
      const portal = portalConfig(tenant.config);
      if (!portal.enabled || !portal.requireOtp)
        throw new Error("Portal de pagamentos indisponível.");
      const identifier = normalizeIdentifier(String(body.identifier ?? ""));
      const type = identifierType(identifier);
      if (!portal.lookupIdentifiers.includes(type))
        throw new Error("Tipo de documento não permitido.");
      const identifierHash = await sha256(`${pepper}:identifier:${identifier}`);
      // Limite por IP e por documento, antes de procurar o cliente.
      const attemptId = await registerLookup(client, {
        organizationId: tenant.organizationId,
        ipHash: requestFingerprint.ipHash,
        identifierType: type,
        identifierHash,
        limits: portal.lookupLimits,
      });
      if (!attemptId) {
        return jsonResponse(
          { error: { code: "RATE_LIMITED", message: RATE_LIMIT_MESSAGE, requestId: id } },
          429,
          noStoreHeaders,
        );
      }
      // Mesmo prazo nos dois casos (com ou sem cliente).
      const expiresAt = new Date(Date.now() + CHALLENGE_MINUTES * 60_000).toISOString();

      let { data: subject } = await client
        .from("payment_portal_subjects")
        .select("*")
        .eq("organization_id", tenant.organizationId)
        .eq("identifier_type", type)
        .eq("identifier_hash", identifierHash)
        .eq("status", "ACTIVE")
        .maybeSingle();
      if (!subject) {
        await client.rpc("rebuild_payment_portal_subjects", {
          target_organization_id: tenant.organizationId,
        });
        const retry = await client
          .from("payment_portal_subjects")
          .select("*")
          .eq("organization_id", tenant.organizationId)
          .eq("identifier_type", type)
          .eq("identifier_hash", identifierHash)
          .eq("status", "ACTIVE")
          .maybeSingle();
        subject = retry.data;
      }

      if (!subject) {
        // Sem cliente: mesma resposta, com um desafio isca (o id da tentativa).
        await finishLookup(client, attemptId, false, portal.maxAttempts, expiresAt);
        await client.from("public_payment_access_logs").insert({
          organization_id: tenant.organizationId,
          action: "LOOKUP_REQUESTED",
          success: false,
          request_ip_hash: requestFingerprint.ipHash,
          user_agent_hash: requestFingerprint.userAgentHash,
          metadata: { identifierType: type, noMatch: true },
        });
        return jsonResponse(
          lookupAcceptedBody({ challengeId: attemptId, expiresAt }),
          202,
          noStoreHeaders,
        );
      }

      const otp = randomDigits(6);
      const otpHash = await sha256(`${pepper}:otp:${otp}`);
      const { data: challenge, error } = await client
        .from("public_payment_challenges")
        .insert({
          organization_id: tenant.organizationId,
          customer_account_id: subject.customer_account_id,
          counterparty_id: subject.counterparty_id,
          payment_portal_subject_id: subject.id,
          identifier_type: type,
          identifier_hash: identifierHash,
          delivery_channel: subject.delivery_channel,
          delivery_destination_masked: subject.delivery_destination_masked,
          otp_hash: otpHash,
          max_attempts: portal.maxAttempts,
          status: "PENDING",
          expires_at: expiresAt,
          request_ip_hash: requestFingerprint.ipHash,
          user_agent_hash: requestFingerprint.userAgentHash,
        })
        .select("id")
        .single();
      if (error) throw error;

      const otpCiphertext = await encryptJson(
        { otp, channel: subject.delivery_channel },
        encryptionKey,
      );
      await client.from("integration_outbox").insert({
        organization_id: tenant.organizationId,
        destination: "NOTIFICATIONS",
        event_type: "public_payment.otp.requested.v1",
        aggregate_type: "public_payment_challenge",
        aggregate_id: challenge.id,
        correlation_id: challenge.id,
        payload: {
          challengeId: challenge.id,
          customerAccountId: subject.customer_account_id,
          channel: subject.delivery_channel,
          deliveryDestinationCiphertext: subject.delivery_destination_ciphertext,
          otpCiphertext,
          expiresAt,
        },
      });
      await client.from("public_payment_access_logs").insert({
        organization_id: tenant.organizationId,
        customer_account_id: subject.customer_account_id,
        counterparty_id: subject.counterparty_id,
        payment_portal_subject_id: subject.id,
        challenge_id: challenge.id,
        action: "OTP_SENT",
        success: true,
        request_ip_hash: requestFingerprint.ipHash,
        user_agent_hash: requestFingerprint.userAgentHash,
        metadata: { channel: subject.delivery_channel },
      });
      await finishLookup(client, attemptId, true, portal.maxAttempts, expiresAt);
      // O código só volta na resposta em local/test/development com a flag
      // GESTOR_PUBLIC_PAYMENT_DEMO_OTP=true. Sem GESTOR_APP_ENV conta como produção.
      const showDemoOtp = demoOtpAllowed(
        Deno.env.get("GESTOR_APP_ENV"),
        Deno.env.get("GESTOR_PUBLIC_PAYMENT_DEMO_OTP"),
      );
      return jsonResponse(
        lookupAcceptedBody({
          challengeId: String(challenge.id),
          expiresAt,
          demoOtp: showDemoOtp ? otp : undefined,
        }),
        202,
        noStoreHeaders,
      );
    }

    if (action === "verify") {
      const challengeId = String(body.challengeId ?? "");
      const otp = String(body.otp ?? "").replace(/\D/g, "");
      if (!isUuid(challengeId)) throw new Error("Código inválido.");
      const { data: challenge, error } = await client
        .from("public_payment_challenges")
        .select("*")
        .eq("id", challengeId)
        .maybeSingle();
      if (error) throw error;
      if (!challenge) {
        // Desafio isca (busca sem cliente): nenhum código passa, e as
        // mensagens seguem as do desafio real (inválido, bloqueado, expirado).
        const { data: decoy, error: decoyError } = await client.rpc(
          "public_payment_portal_verify_decoy",
          { target_attempt_id: challengeId },
        );
        if (decoyError) throw decoyError;
        throw new Error(decoyVerificationMessage(decoy));
      }
      if (
        challenge.status !== "PENDING" ||
        new Date(String(challenge.expires_at)).getTime() <= Date.now()
      ) {
        await client
          .from("public_payment_challenges")
          .update({ status: "EXPIRED" })
          .eq("id", challengeId);
        throw new Error("Código expirado.");
      }
      const attempts = Number(challenge.attempts ?? 0) + 1;
      const valid = constantTimeEqual(
        await sha256(`${pepper}:otp:${otp}`),
        String(challenge.otp_hash),
      );
      if (!valid) {
        const blocked = attempts >= Number(challenge.max_attempts ?? 5);
        await client
          .from("public_payment_challenges")
          .update({ attempts, status: blocked ? "BLOCKED" : "PENDING" })
          .eq("id", challengeId);
        throw new Error(
          blocked ? "Acesso bloqueado por excesso de tentativas." : "Código inválido.",
        );
      }
      await client
        .from("public_payment_challenges")
        .update({ attempts, status: "VERIFIED", verified_at: new Date().toISOString() })
        .eq("id", challengeId);
      const { data: tenantRow, error: tenantError } = await client
        .from("platform_tenants")
        .select("config")
        .eq("organization_id", challenge.organization_id)
        .eq("status", "ACTIVE")
        .single();
      if (tenantError || !tenantRow) throw new Error("Configuração do portal indisponível.");
      const rawToken = randomToken();
      const tokenHash = await sha256(`${pepper}:session:${rawToken}`);
      const expiresAt = new Date(
        Date.now() +
          portalConfig((tenantRow.config ?? {}) as Record<string, unknown>).tokenMinutes * 60_000,
      ).toISOString();
      const { data: session, error: sessionError } = await client
        .from("public_payment_sessions")
        .insert({
          organization_id: challenge.organization_id,
          customer_account_id: challenge.customer_account_id,
          counterparty_id: challenge.counterparty_id,
          payment_portal_subject_id: challenge.payment_portal_subject_id,
          challenge_id: challengeId,
          token_hash: tokenHash,
          status: "ACTIVE",
          expires_at: expiresAt,
        })
        .select("id")
        .single();
      if (sessionError) throw sessionError;
      const receivables = await listReceivables(
        client,
        String(challenge.organization_id),
        String(challenge.customer_account_id),
        encryptionKey,
      );
      await client.from("public_payment_access_logs").insert({
        organization_id: challenge.organization_id,
        customer_account_id: challenge.customer_account_id,
        counterparty_id: challenge.counterparty_id,
        payment_portal_subject_id: challenge.payment_portal_subject_id,
        challenge_id: challengeId,
        session_id: session.id,
        action: "OTP_VERIFIED",
        success: true,
        request_ip_hash: requestFingerprint.ipHash,
        user_agent_hash: requestFingerprint.userAgentHash,
      });
      return jsonResponse({ token: rawToken, expiresAt, receivables }, 200, noStoreHeaders);
    }

    // Portal da família (L32): o banco confere sessão, empresa e família.
    if (isFamilyPortalAction(action)) {
      const result = await handleFamilyPortalAction(action, body, {
        client: client as unknown as FamilyPortalClient,
        tokenHash: await sha256(`${pepper}:session:${String(body.token ?? "")}`),
        ipHash: requestFingerprint.ipHash,
        userAgentHash: requestFingerprint.userAgentHash,
        decrypt: (ciphertext) => decryptJson(ciphertext, encryptionKey),
      });
      return jsonResponse(result, 200, noStoreHeaders);
    }

    if (action === "list") {
      const session = await validateSession(client, String(body.token ?? ""));
      const receivables = await listReceivables(
        client,
        session.organizationId,
        session.customerAccountId,
        encryptionKey,
      );
      await client.from("public_payment_access_logs").insert({
        organization_id: session.organizationId,
        customer_account_id: session.customerAccountId,
        counterparty_id: session.counterpartyId,
        payment_portal_subject_id: session.subjectId,
        session_id: session.id,
        action: "RECEIVABLES_VIEWED",
        success: true,
        request_ip_hash: requestFingerprint.ipHash,
        user_agent_hash: requestFingerprint.userAgentHash,
      });
      return jsonResponse({ receivables }, 200, noStoreHeaders);
    }

    if (action === "issue") {
      const session = await validateSession(client, String(body.token ?? ""));
      const receivableId = String(body.installmentId ?? body.receivableId ?? "");
      const method = String(body.method ?? "") as "PIX" | "BOLETO";
      const { data: tenantRow, error: tenantError } = await client
        .from("platform_tenants")
        .select("config")
        .eq("organization_id", session.organizationId)
        .eq("status", "ACTIVE")
        .single();
      if (tenantError || !tenantRow) throw new Error("Configuração do portal indisponível.");
      const portal = portalConfig((tenantRow.config ?? {}) as Record<string, unknown>);
      if (!portal.enabled || !portal.allowedMethods.includes(method))
        throw new Error("Forma de pagamento indisponível.");
      const { data: receivable, error } = await client
        .from("app_public_payment_directory_v2")
        .select("*")
        .eq("organization_id", session.organizationId)
        .eq("customer_account_id", session.customerAccountId)
        .eq("receivable_id", receivableId)
        .single();
      if (error || !receivable) throw new Error("Recebível não encontrado.");
      const updatedAmount = BigInt(String(receivable.updated_amount_cents ?? 0));
      if (updatedAmount <= 0n) throw new Error("Recebível sem saldo aberto.");
      const source = String(receivable.receivable_source);
      const snapshot = {
        calculatedAt: new Date().toISOString(),
        source,
        originalAmountCents: String(receivable.original_amount_cents ?? 0),
        paidAmountCents: String(receivable.paid_amount_cents ?? 0),
        daysLate: Number(receivable.days_late ?? 0),
        discountCents: String(receivable.discount_cents ?? 0),
        lateFeeCents: String(receivable.late_fee_cents ?? 0),
        interestCents: String(receivable.interest_cents ?? 0),
        correctionCents: String(receivable.correction_cents ?? 0),
        updatedAmountCents: updatedAmount.toString(),
      };
      const existingQuery = client
        .from("public_payment_copy_requests")
        .select("id,status,updated_amount_cents,expires_at,replacement_charge_id")
        .eq("session_id", session.id)
        .eq("requested_method", method)
        .in("status", ["REQUESTED", "PROCESSING", "ISSUED"]);
      let { data: existing } =
        source === "UNIVERSAL"
          ? await existingQuery.eq("receivable_obligation_id", receivableId).maybeSingle()
          : await existingQuery.eq("receivable_installment_id", receivableId).maybeSingle();
      if (existing?.status === "ISSUED" && existing.replacement_charge_id) {
        // A cobrança emitida pode ter sido cancelada por uma reemissão (valor ou
        // forma de pagamento mudou): libera uma nova solicitação.
        const { data: issuedCharge } = await client
          .from("charges")
          .select("status")
          .eq("id", existing.replacement_charge_id)
          .maybeSingle();
        if (issuedCharge && ["CANCELLED", "EXPIRED", "FAILED"].includes(issuedCharge.status)) {
          await client
            .from("public_payment_copy_requests")
            .update({ status: "CANCELLED" })
            .eq("id", existing.id);
          existing = null;
        }
      }
      if (existing)
        return jsonResponse(
          {
            requestId: existing.id,
            status: existing.status,
            amountCents: String(existing.updated_amount_cents ?? updatedAmount),
            duplicate: true,
            pollRequired: true,
          },
          existing.status === "ISSUED" ? 200 : 202,
          noStoreHeaders,
        );

      // Sem GESTOR_APP_ENV vale produção: no projeto compartilhado com a EVA a
      // emissão fake só acontece com ambiente de teste declarado.
      const appEnv = Deno.env.get("GESTOR_APP_ENV") ?? "production";
      const today = new Date().toISOString().slice(0, 10);
      const gateway = await resolvePaymentGateway(client, session.organizationId);
      const provider = gateway.provider;
      // Provedor externo só com a credencial do Vault da organização; sem ela,
      // falha fechado em qualquer ambiente (nunca emissão fake nem chave de ambiente).
      if (provider.external && !gateway.ready) {
        throw new Error(
          `Gateway de pagamento indisponível: credencial ${provider.displayName} da organização não cadastrada.`,
        );
      }
      // Sem gateway externo (MANUAL) não há Pix/boleto para emitir em produção.
      if (!provider.external && appEnv === "production") {
        throw new Error("Gateway de pagamento indisponível para emissão online.");
      }
      const issueContext = provider.external
        ? providerContext(gateway, client, encryptionKey)
        : undefined;
      if (issueContext) {
        // Valor mudou (mora do dia): cancela a cobrança anterior da parcela no
        // gateway para o comando SQL criar a nova. Mesmo valor é reaproveitado.
        try {
          await provider.prepareIssue(issueContext, {
            organizationId: session.organizationId,
            receivableSource: source as ReceivableSource,
            receivableId,
            method,
            amountCents: updatedAmount,
          });
        } catch (retireError) {
          if (!(retireError instanceof PaymentRoutingError)) throw retireError;
          return jsonResponse(
            { error: { code: "REQUEST_ERROR", message: retireError.message, requestId: id } },
            422,
            noStoreHeaders,
          );
        }
      }

      const { data: copyRequest, error: copyError } = await client
        .from("public_payment_copy_requests")
        .insert({
          organization_id: session.organizationId,
          session_id: session.id,
          customer_account_id: session.customerAccountId,
          counterparty_id: session.counterpartyId,
          receivable_source: source,
          receivable_installment_id: source === "LEGACY_ASSET" ? receivableId : null,
          receivable_obligation_id: source === "UNIVERSAL" ? receivableId : null,
          requested_method: method,
          updated_amount_cents: updatedAmount.toString(),
          calculation_snapshot: snapshot,
          status: "REQUESTED",
        })
        .select("id")
        .single();
      if (copyError) throw copyError;

      const chargeDueDate = provider.dueDateFor(receivable.due_date, today);
      const command =
        source === "UNIVERSAL" ? "command_create_universal_charge" : "command_create_asset_charge";
      const input =
        source === "UNIVERSAL"
          ? {
              organizationId: session.organizationId,
              receivableObligationId: receivableId,
              method,
              asOfDate: today,
              chargeDueDate,
              idempotencyKey: `public-copy:${copyRequest.id}`,
            }
          : {
              organizationId: session.organizationId,
              installmentId: receivableId,
              method,
              asOfDate: today,
              chargeDueDate,
              idempotencyKey: `public-copy:${copyRequest.id}`,
            };
      const { data: localCharge, error: chargeError } = await client.rpc(command, { input });
      if (chargeError || !localCharge) {
        if (issueContext) {
          await client
            .from("public_payment_copy_requests")
            .update({ status: "FAILED", provider_error: "Não foi possível registrar a cobrança." })
            .eq("id", copyRequest.id);
        }
        throw new Error(chargeError?.message ?? "Não foi possível registrar a cobrança.");
      }
      const local = localCharge as Record<string, unknown>;
      const chargeId = String(local.chargeId ?? "");
      if (!chargeId || String(local.amountCents ?? "") !== updatedAmount.toString())
        throw new Error("A cobrança local divergiu do valor atualizado.");

      const recordIssuedCopy = async (
        expiresAt: string,
        metadata: Record<string, unknown> = {},
      ) => {
        await client
          .from("public_payment_copy_requests")
          .update({
            status: "ISSUED",
            replacement_charge_id: chargeId,
            issued_at: new Date().toISOString(),
            expires_at: expiresAt,
            provider_error: null,
          })
          .eq("id", copyRequest.id);
        const { data: existingReissue } = await client
          .from("charge_reissues")
          .select("id")
          .eq("replacement_charge_id", chargeId)
          .maybeSingle();
        if (!existingReissue) {
          await client.from("charge_reissues").insert({
            organization_id: session.organizationId,
            replacement_charge_id: chargeId,
            receivable_source: source,
            receivable_installment_id: source === "LEGACY_ASSET" ? receivableId : null,
            receivable_obligation_id: source === "UNIVERSAL" ? receivableId : null,
            reason: "SECOND_COPY",
            old_amount_cents: receivable.original_amount_cents,
            new_amount_cents: updatedAmount.toString(),
            calculation_snapshot: snapshot,
          });
        }
        await client.from("public_payment_access_logs").insert({
          organization_id: session.organizationId,
          customer_account_id: session.customerAccountId,
          counterparty_id: session.counterpartyId,
          session_id: session.id,
          action: "SECOND_COPY_ISSUED",
          success: true,
          request_ip_hash: requestFingerprint.ipHash,
          user_agent_hash: requestFingerprint.userAgentHash,
          metadata: { copyRequestId: copyRequest.id, receivableId, source, method, ...metadata },
        });
      };

      if (issueContext) {
        const outboxPayload = {
          copyRequestId: copyRequest.id,
          chargeId,
          receivableId,
          receivableSource: source,
          method,
          amountCents: updatedAmount.toString(),
          idempotencyKey: `public-copy:${copyRequest.id}`,
        };
        try {
          const issued = await provider.issueCharge(issueContext, {
            organizationId: session.organizationId,
            receivableSource: source as ReceivableSource,
            receivableId,
            chargeId,
            method,
            amountCents: updatedAmount,
            dueDate: chargeDueDate,
            idempotencyKey: `public-copy:${copyRequest.id}`,
            lateFeeAlreadyApplied: BigInt(String(receivable.late_fee_cents ?? 0)) > 0n,
            counterpartyId: session.counterpartyId ?? null,
            description: [
              receivable.agreement_number,
              receivable.asset_name,
              `parcela ${String(receivable.sequence ?? 1)}`,
            ]
              .filter(Boolean)
              .join(" — "),
          });
          const expiresAt = new Date(Date.now() + 24 * 60 * 60_000).toISOString();
          await recordIssuedCopy(expiresAt, { gateway: provider.code, reused: issued.reused });
          const issuedCharge = await decodeCharge(client, chargeId, encryptionKey);
          return jsonResponse(
            paymentResponse(issuedCharge, {
              requestId: copyRequest.id,
              installmentId: receivableId,
              snapshot,
              expiresAt,
              extra: { status: "ISSUED", reused: issued.reused },
            }),
            200,
            noStoreHeaders,
          );
        } catch (providerError) {
          if (!provider.isRetryableFailure(providerError)) {
            // Erro de negócio ou recusa definitiva do gateway: sem retry.
            const message =
              providerError instanceof PaymentRoutingError
                ? providerError.message
                : `Não foi possível emitir a cobrança no ${provider.displayName}. Procure o atendimento.`;
            await client
              .from("public_payment_copy_requests")
              .update({ status: "FAILED", provider_error: message })
              .eq("id", copyRequest.id);
            return jsonResponse(
              { error: { code: "REQUEST_ERROR", message, requestId: id } },
              422,
              noStoreHeaders,
            );
          }
          // Falha transitória (rede/gateway): o outbox-worker tenta de novo.
          await client
            .from("public_payment_copy_requests")
            .update({
              status: "PROCESSING",
              replacement_charge_id: chargeId,
              provider_error: `Emissão no ${provider.displayName} em nova tentativa.`,
            })
            .eq("id", copyRequest.id);
          await client.from("integration_outbox").insert({
            organization_id: session.organizationId,
            destination: provider.code,
            event_type: "billing.public_second_copy.requested.v2",
            aggregate_type: "public_payment_copy_request",
            aggregate_id: copyRequest.id,
            correlation_id: copyRequest.id,
            payload: outboxPayload,
          });
          return jsonResponse(
            {
              requestId: copyRequest.id,
              status: "PROCESSING",
              gateway: provider.code,
              amountCents: updatedAmount.toString(),
              pollRequired: true,
            },
            202,
            noStoreHeaders,
          );
        }
      }

      if (appEnv !== "production") {
        const externalId = `fake_second_copy_${copyRequest.id}`;
        const paymentUrl = `https://pagamento.demo.yatta.app.br/${externalId}`;
        const pixCopyPaste = method === "PIX" ? `000201YATTA${externalId}` : undefined;
        const boletoBarcode =
          method === "BOLETO"
            ? `34191${externalId.replace(/\D/g, "").padEnd(39, "0").slice(0, 39)}`
            : undefined;
        await client
          .from("charges")
          .update({
            external_id: externalId,
            status: "PENDING",
            payment_url_ciphertext: await encryptJson({ value: paymentUrl }, encryptionKey),
            pix_copy_paste_ciphertext: pixCopyPaste
              ? await encryptJson({ value: pixCopyPaste }, encryptionKey)
              : null,
            boleto_barcode_ciphertext: boletoBarcode
              ? await encryptJson({ value: boletoBarcode }, encryptionKey)
              : null,
            provider_payload: {
              fake: true,
              source: "PUBLIC_PAYMENT_PORTAL",
              copyRequestId: copyRequest.id,
            },
            updated_at: new Date().toISOString(),
          })
          .eq("id", chargeId);
        const expiresAt = new Date(Date.now() + 24 * 60 * 60_000).toISOString();
        await recordIssuedCopy(expiresAt);
        const fakeCharge = await decodeCharge(client, chargeId, encryptionKey);
        return jsonResponse(
          paymentResponse(fakeCharge, {
            requestId: copyRequest.id,
            installmentId: receivableId,
            snapshot,
            expiresAt,
            extra: { status: "ISSUED" },
          }),
          200,
          noStoreHeaders,
        );
      }

      // Cobrança MANUAL em produção já foi recusada antes de registrar a
      // solicitação (não há gateway externo para emitir Pix/boleto). Defesa extra.
      await client
        .from("public_payment_copy_requests")
        .update({ status: "FAILED", provider_error: "Gateway de pagamento indisponível." })
        .eq("id", copyRequest.id);
      throw new Error("Gateway de pagamento indisponível.");
    }

    if (action === "status") {
      const session = await validateSession(client, String(body.token ?? ""));
      const requestIdValue = String(body.requestId ?? "");
      const { data: copyRequest, error } = await client
        .from("public_payment_copy_requests")
        .select(
          "id,status,updated_amount_cents,replacement_charge_id,provider_error,expires_at,receivable_installment_id,receivable_obligation_id,calculation_snapshot",
        )
        .eq("id", requestIdValue)
        .eq("session_id", session.id)
        .eq("customer_account_id", session.customerAccountId)
        .single();
      if (error || !copyRequest) throw new Error("Solicitação não encontrada.");
      if (copyRequest.status !== "ISSUED" || !copyRequest.replacement_charge_id) {
        return jsonResponse(
          {
            requestId: copyRequest.id,
            status: copyRequest.status,
            amountCents: String(copyRequest.updated_amount_cents ?? 0),
            message: copyRequest.provider_error ?? undefined,
          },
          200,
          noStoreHeaders,
        );
      }
      const charge = await decodeCharge(
        client,
        String(copyRequest.replacement_charge_id),
        encryptionKey,
      );
      return jsonResponse(
        paymentResponse(charge, {
          requestId: copyRequest.id,
          installmentId: String(
            copyRequest.receivable_obligation_id ?? copyRequest.receivable_installment_id ?? "",
          ),
          snapshot: (copyRequest.calculation_snapshot ?? {}) as Record<string, unknown>,
          expiresAt: copyRequest.expires_at,
        }),
        200,
        noStoreHeaders,
      );
    }

    return jsonResponse({ error: "Unsupported action." }, 422);
  } catch (error) {
    return errorResponse(
      error,
      id,
      error instanceof Error &&
        /invalid|inválid|expir|bloque|indisponível|não encontr/i.test(error.message)
        ? 422
        : 500,
    );
  }
});
