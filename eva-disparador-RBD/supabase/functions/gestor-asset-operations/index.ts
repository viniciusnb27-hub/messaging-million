import { gestorServe } from "../_shared/gestor/serve.ts";
import { encryptJson, sha256 } from "../_shared/gestor/crypto.ts";
import { normalizeCnpj, validCnpj } from "../_shared/gestor/cnpj.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";

type AssetAction =
  | "upsert-counterparty"
  | "create-vehicle"
  | "create-property"
  | "create-vehicle-sale"
  | "create-property-lease"
  | "create-property-lease-bundle"
  | "create-vehicle-rental"
  | "create-charge"
  | "activate-agreement"
  | "terminate-agreement"
  | "update-mileage"
  | "add-expense";

function requiredString(body: Record<string, unknown>, field: string): string {
  const value = String(body[field] ?? "").trim();
  if (!value) throw new Error(`${field} é obrigatório.`);
  return value;
}

function recordValue(value: unknown): Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function integerField(
  body: Record<string, unknown>,
  field: string,
  min: number,
  max = Number.MAX_SAFE_INTEGER,
): number {
  const raw = body[field];
  const value = typeof raw === "number" ? raw : Number(String(raw ?? ""));
  if (!Number.isSafeInteger(value) || value < min || value > max) {
    throw new Error(`${field} inválido.`);
  }
  return value;
}

function optionalIntegerField(
  body: Record<string, unknown>,
  field: string,
  min: number,
  max: number,
): number | undefined {
  const raw = body[field];
  if (raw === undefined || raw === null) return undefined;
  if (typeof raw === "string" && raw.trim() === "") return undefined;
  if (typeof raw !== "number" && typeof raw !== "string") throw new Error(`${field} inválido.`);
  return integerField(body, field, min, max);
}

type AmortizationMethod = "PRICE" | "LINEAR";

interface ChargeTermsFields {
  financingMonthlyRateBasisPoints?: number;
  amortizationMethod?: AmortizationMethod;
  lateFeeBasisPoints?: number;
  lateInterestMonthlyBasisPoints?: number;
  /** Compatibilidade com contratos e chamadas legadas; a tela usa lateInterestMonthlyBasisPoints. */
  dailyInterestBasisPoints?: number;
  graceDays?: number;
  earlyPaymentDiscountBasisPoints?: number;
}

/**
 * Valida os termos de cobrança de docs/28 seção 2 (mesmos limites de
 * validateChargeTerms em packages/domain/src/financing.ts). O SQL revalida e
 * grava o snapshot no plano de recebíveis.
 * - financing: "SALE" aceita juros de parcelamento só em venda parcelada
 *   mensal; "NONE" (locação) exige 0 e LINEAR; "ANY" (create-charge) só valida
 *   o formato, pois o SQL compara com o plano.
 */
function chargeTermsFields(
  body: Record<string, unknown>,
  financing: "SALE" | "NONE" | "ANY",
  saleFrequency?: string,
): ChargeTermsFields {
  const financingMonthlyRateBasisPoints = optionalIntegerField(
    body,
    "financingMonthlyRateBasisPoints",
    0,
    2_000,
  );
  const rawMethod = String(body.amortizationMethod ?? "")
    .trim()
    .toUpperCase();
  if (rawMethod && rawMethod !== "PRICE" && rawMethod !== "LINEAR") {
    throw new Error("amortizationMethod inválido: use PRICE ou LINEAR.");
  }
  const amortizationMethod = rawMethod ? (rawMethod as AmortizationMethod) : undefined;
  const rate = financingMonthlyRateBasisPoints ?? 0;
  if (rate > 0 && amortizationMethod === "LINEAR") {
    throw new Error(
      "Juros de parcelamento exigem amortizationMethod PRICE (LINEAR inválido com juros).",
    );
  }
  if (financing === "NONE") {
    if (rate !== 0) {
      throw new Error(
        "financingMonthlyRateBasisPoints inválido: locação usa juros de parcelamento 0.",
      );
    }
    if (amortizationMethod === "PRICE") {
      throw new Error("amortizationMethod inválido: locação usa LINEAR.");
    }
  }
  if (financing === "SALE" && rate > 0 && saleFrequency !== "MONTHLY") {
    throw new Error(
      "Juros de parcelamento só valem para venda parcelada mensal (frequency inválida).",
    );
  }

  const lateInterestMonthlyBasisPoints = optionalIntegerField(
    body,
    "lateInterestMonthlyBasisPoints",
    0,
    2_000,
  );
  const dailyInterestBasisPoints = optionalIntegerField(
    body,
    "dailyInterestBasisPoints",
    0,
    10_000,
  );
  if (lateInterestMonthlyBasisPoints !== undefined && (dailyInterestBasisPoints ?? 0) !== 0) {
    throw new Error(
      "dailyInterestBasisPoints incompatível com lateInterestMonthlyBasisPoints; informe só lateInterestMonthlyBasisPoints.",
    );
  }

  const terms: ChargeTermsFields = {
    financingMonthlyRateBasisPoints,
    amortizationMethod,
    lateFeeBasisPoints: optionalIntegerField(body, "lateFeeBasisPoints", 0, 10_000),
    lateInterestMonthlyBasisPoints,
    dailyInterestBasisPoints,
    graceDays: optionalIntegerField(body, "graceDays", 0, 90),
    earlyPaymentDiscountBasisPoints: optionalIntegerField(
      body,
      "earlyPaymentDiscountBasisPoints",
      0,
      10_000,
    ),
  };
  return Object.fromEntries(
    Object.entries(terms).filter(([, value]) => value !== undefined),
  ) as ChargeTermsFields;
}

function dateField(body: Record<string, unknown>, field: string, required: boolean): string {
  const value = String(body[field] ?? "").trim();
  if (!value && !required) return "";
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) throw new Error(`${field} inválida.`);
  const parsed = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== value) {
    throw new Error(`${field} inválida.`);
  }
  return value;
}

function normalizedDigits(value: unknown): string {
  return String(value ?? "").replace(/\D/g, "");
}

function validCpf(value: string): boolean {
  if (!/^\d{11}$/.test(value) || /^([0-9])\1{10}$/.test(value)) return false;
  const digit = (length: number) => {
    const sum = [...value.slice(0, length)].reduce(
      (total, character, index) => total + Number(character) * (length + 1 - index),
      0,
    );
    const remainder = (sum * 10) % 11;
    return remainder === 10 ? 0 : remainder;
  };
  return value[9] === String(digit(9)) && value[10] === String(digit(10));
}

function validBrazilianMobile(value: string): boolean {
  let digits = normalizedDigits(value);
  if (digits.length === 13 && digits.startsWith("55")) digits = digits.slice(2);
  return /^\d{2}9\d{8}$/.test(digits) && !/^([0-9])\1{10}$/.test(digits);
}

function maskPhone(value: string): string {
  if (value.length < 4) return "***";
  return `${"*".repeat(Math.max(value.length - 4, 3))}${value.slice(-4)}`;
}

function maskEmail(value: string): string {
  const [local = "", domain = ""] = value.split("@");
  if (!domain) return "***";
  return `${local.slice(0, 2)}***@${domain}`;
}

function normalizePlate(value: unknown): string {
  return String(value ?? "")
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, "");
}

async function encryptedValue(value: Record<string, unknown>): Promise<string> {
  const key = Deno.env.get("GESTOR_DATA_ENCRYPTION_KEY");
  if (!key) throw new Error("Chave de criptografia não configurada.");
  return encryptJson(value, key);
}

async function securityHash(namespace: string, value: string): Promise<string> {
  const pepper =
    Deno.env.get("GESTOR_PUBLIC_PAYMENT_SECURITY_PEPPER") ??
    Deno.env.get("GESTOR_DATA_ENCRYPTION_KEY");
  if (!pepper) throw new Error("Pepper de segurança não configurado.");
  return sha256(`${pepper}:${namespace}:${value}`);
}

async function resolveOrganizationId(body: Record<string, unknown>): Promise<string> {
  const explicit = String(body.organizationId ?? "").trim();
  if (explicit) return explicit;

  const tenantSlug = String(body.tenantSlug ?? "").trim();
  if (!tenantSlug) throw new Error("tenantSlug é obrigatório.");

  const { data, error } = await serviceClient()
    .from("platform_tenants")
    .select("organization_id")
    .eq("slug", tenantSlug)
    .eq("status", "ACTIVE")
    .single();

  if (error || !data?.organization_id) {
    throw new Error("Tenant não encontrado.");
  }
  return String(data.organization_id);
}

const actionModuleOptions: Partial<Record<AssetAction, readonly string[]>> = {
  "create-vehicle": ["vehicle_sales", "vehicle_rentals"],
  "create-property": ["assets", "property_leases"],
  "create-vehicle-sale": ["vehicle_sales"],
  "create-property-lease": ["property_leases"],
  "create-property-lease-bundle": ["property_leases"],
  "create-vehicle-rental": ["vehicle_rentals"],
  "update-mileage": ["vehicle_sales", "vehicle_rentals"],
  "add-expense": ["asset_expenses"],
};

const dynamicModuleActions = new Set<AssetAction>([
  "create-charge",
  "activate-agreement",
  "terminate-agreement",
]);

function moduleForAgreementType(value: unknown): string {
  switch (
    String(value ?? "")
      .trim()
      .toUpperCase()
  ) {
    case "VEHICLE_SALE":
      return "vehicle_sales";
    case "VEHICLE_RENTAL":
      return "vehicle_rentals";
    case "PROPERTY_LEASE":
      return "property_leases";
    default:
      throw new Error("Permissão negada: tipo de contrato sem módulo operacional.");
  }
}

async function resolveDynamicActionModule(
  action: AssetAction,
  body: Record<string, unknown>,
  organizationId: string,
  service: ReturnType<typeof serviceClient>,
): Promise<string[]> {
  if (action === "activate-agreement" || action === "terminate-agreement") {
    const agreementId = requiredString(body, "agreementId");
    const { data: agreement, error } = await service
      .from("asset_agreements")
      .select("agreement_type")
      .eq("id", agreementId)
      .eq("organization_id", organizationId)
      .maybeSingle();
    if (error) throw new Error("Não foi possível validar o módulo do contrato.");
    if (!agreement) throw new Error("Contrato não encontrado.");
    return [moduleForAgreementType(agreement.agreement_type)];
  }

  if (action === "create-charge") {
    const installmentId = requiredString(body, "installmentId");
    const { data: installment, error: installmentError } = await service
      .from("receivable_installments")
      .select("receivable_plan_id")
      .eq("id", installmentId)
      .eq("organization_id", organizationId)
      .maybeSingle();
    if (installmentError) throw new Error("Não foi possível validar o módulo do recebível.");
    if (!installment) throw new Error("Parcela não encontrada.");

    const { data: plan, error: planError } = await service
      .from("receivable_plans")
      .select("schedule_type")
      .eq("id", installment.receivable_plan_id)
      .eq("organization_id", organizationId)
      .maybeSingle();
    if (planError) throw new Error("Não foi possível validar o módulo do recebível.");
    if (!plan) throw new Error("Cronograma do recebível não encontrado.");

    switch (
      String(plan.schedule_type ?? "")
        .trim()
        .toUpperCase()
    ) {
      case "VEHICLE_SALE":
        return ["vehicle_sales"];
      case "VEHICLE_RENT":
        return ["vehicle_rentals"];
      case "PROPERTY_RENT":
        return ["property_leases"];
      case "STANDALONE_CHARGE":
        // Cobrança avulsa (202610170011), com ou sem contrato: mesmo módulo do
        // guard gestor_private.guard_receivable_module_write.
        return ["receivable_schedules"];
      default:
        throw new Error("Permissão negada: tipo de recebível sem módulo operacional.");
    }
  }

  throw new Error("Permissão negada: ação sem módulo operacional.");
}

async function assertActionModule(
  action: AssetAction,
  tenantSlugValue: unknown,
  organizationId: string,
  body: Record<string, unknown>,
): Promise<void> {
  const staticModuleOptions = actionModuleOptions[action];
  if (!staticModuleOptions && !dynamicModuleActions.has(action)) return;

  const tenantSlug = String(tenantSlugValue ?? "").trim();
  if (!tenantSlug) throw new Error("Tenant é obrigatório para validar o módulo.");

  const service = serviceClient();
  const { data: tenant, error: tenantError } = await service
    .from("platform_tenants")
    .select("id, organization_id")
    .eq("slug", tenantSlug)
    .eq("status", "ACTIVE")
    .single();
  if (tenantError || !tenant || String(tenant.organization_id) !== organizationId) {
    throw new Error("Tenant e organização incompatíveis.");
  }

  const moduleOptions =
    staticModuleOptions ??
    (await resolveDynamicActionModule(action, body, organizationId, service));

  const { data: enabledModules, error: moduleError } = await service
    .from("tenant_module_entitlements")
    .select("module_code")
    .eq("tenant_id", tenant.id)
    .eq("organization_id", organizationId)
    .eq("enabled", true)
    .in("module_code", [...moduleOptions]);
  if (moduleError) throw new Error("Não foi possível validar os módulos deste tenant.");
  if (!enabledModules?.length) {
    throw new Error("Permissão negada: módulo não habilitado para este tenant.");
  }
}

async function executeRpc(request: Request, functionName: string, input: Record<string, unknown>) {
  const client = authenticatedClient(request);
  const { data: authData, error: authError } = await client.auth.getUser();
  if (authError || !authData.user) throw new Error("Sessão inválida.");

  const { data, error } = await client.rpc(functionName, { input });
  if (error) throw new Error(error.message);
  return data;
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  if (request.method !== "POST") {
    return jsonResponse({ error: "Method not allowed." }, 405);
  }

  try {
    const body = (await request.json()) as Record<string, unknown>;
    const action = String(body.action ?? "") as AssetAction;
    let organizationId = await resolveOrganizationId(body);
    const idempotencyKey = String(body.idempotencyKey ?? "").trim() || crypto.randomUUID();

    await assertActionModule(action, body.tenantSlug, organizationId, body);

    if (action === "create-property-lease-bundle") {
      const tenantSlug = requiredString(body, "tenantSlug");
      const tenantOrganizationId = await resolveOrganizationId({ tenantSlug });
      if (tenantOrganizationId !== organizationId) {
        throw new Error("Tenant e organização incompatíveis.");
      }
      organizationId = tenantOrganizationId;
    }

    if (action === "upsert-counterparty") {
      const rawIdentifier = String(body.identifier ?? "").trim();
      const cnpj = normalizeCnpj(rawIdentifier);
      const identifier = cnpj.length === 14 ? cnpj : normalizedDigits(rawIdentifier);
      const identifierType = identifier.length === 11 ? "CPF" : "CNPJ";
      if (
        (identifierType === "CPF" && !validCpf(identifier)) ||
        (identifierType === "CNPJ" && !validCnpj(identifier))
      ) {
        throw new Error("CPF ou CNPJ inválido.");
      }
      const partyType = identifierType === "CPF" ? "PERSON" : "LEGAL_ENTITY";
      const phone = normalizedDigits(body.billingPhone);
      const email = String(body.billingEmail ?? "")
        .trim()
        .toLowerCase();

      if (!phone && !email) {
        throw new Error("Informe telefone ou e-mail para cobrança.");
      }

      // Endereço (texto) e CNH (cifrada, com hash e final), migration 202610170020.
      const postalCode = normalizedDigits(body.postalCode);
      if (postalCode && postalCode.length !== 8) throw new Error("CEP inválido.");
      const addressState = String(body.state ?? "")
        .trim()
        .toUpperCase();
      if (addressState && !/^[A-Z]{2}$/.test(addressState)) throw new Error("UF inválida.");
      const driverLicenseNumber = normalizedDigits(body.driverLicenseNumber);
      if (driverLicenseNumber && driverLicenseNumber.length !== 11) {
        throw new Error("Número da CNH inválido.");
      }

      const result = await executeRpc(request, "command_upsert_counterparty", {
        organizationId,
        idempotencyKey,
        externalReference: String(body.externalReference ?? ""),
        partyType,
        identifierType,
        identifierHash: await securityHash("identifier", identifier),
        identifierLast4: identifier.slice(-4),
        displayName: requiredString(body, "displayName"),
        legalName: String(body.legalName ?? ""),
        tradeName: String(body.tradeName ?? ""),
        encryptedPrivateData: await encryptedValue({
          identifier,
          identifierType,
        }),
        billingContactCiphertext: phone
          ? await encryptedValue({ value: phone, type: "PHONE" })
          : "",
        billingContactHash: phone ? await securityHash("billing-contact", phone) : "",
        billingContactMasked: phone ? maskPhone(phone) : "",
        billingEmailCiphertext: email ? await encryptedValue({ value: email, type: "EMAIL" }) : "",
        billingEmailMasked: email ? maskEmail(email) : "",
        postalCode,
        street: String(body.street ?? "").trim(),
        number: String(body.number ?? "").trim(),
        complement: String(body.complement ?? "").trim(),
        district: String(body.district ?? "").trim(),
        city: String(body.city ?? "").trim(),
        state: addressState,
        driverLicenseHash: driverLicenseNumber
          ? await securityHash("driver-license", driverLicenseNumber)
          : "",
        driverLicenseLast4: driverLicenseNumber ? driverLicenseNumber.slice(-4) : "",
        driverLicenseCiphertext: driverLicenseNumber
          ? await encryptedValue({ value: driverLicenseNumber, type: "DRIVER_LICENSE" })
          : "",
        status: String(body.status ?? "ACTIVE"),
        source: "API",
        metadata: (body.metadata ?? {}) as Record<string, unknown>,
      });
      return jsonResponse({ ok: true, result, requestId: id }, 200);
    }

    if (action === "create-vehicle") {
      const plate = normalizePlate(body.plate);
      const renavam = normalizedDigits(body.renavam);
      const chassis = normalizePlate(body.chassis);
      const result = await executeRpc(request, "command_create_vehicle", {
        organizationId,
        idempotencyKey,
        externalReference: String(body.externalReference ?? ""),
        unitId: String(body.unitId ?? ""),
        code: requiredString(body, "code"),
        name: requiredString(body, "name"),
        status: String(body.status ?? "AVAILABLE"),
        acquisitionDate: String(body.acquisitionDate ?? ""),
        acquisitionCostCents: String(body.acquisitionCostCents ?? ""),
        currentValueCents: String(body.currentValueCents ?? ""),
        notes: String(body.notes ?? ""),
        plateHash: plate ? await securityHash("vehicle-plate", plate) : "",
        plateMasked: plate ? `***${plate.slice(-4)}` : "",
        renavamHash: renavam ? await securityHash("vehicle-renavam", renavam) : "",
        encryptedVehicleData:
          plate || renavam || chassis ? await encryptedValue({ plate, renavam, chassis }) : "",
        chassisLast6: chassis.slice(-6),
        make: requiredString(body, "make"),
        model: requiredString(body, "model"),
        trim: String(body.trim ?? ""),
        manufactureYear: Number(body.manufactureYear),
        modelYear: Number(body.modelYear),
        color: String(body.color ?? ""),
        fuel: String(body.fuel ?? ""),
        category: String(body.category ?? ""),
        usageType: String(body.usageType ?? "STOCK"),
        mileage: Number(body.mileage ?? 0),
        licensedUntil: String(body.licensedUntil ?? ""),
        insuranceUntil: String(body.insuranceUntil ?? ""),
        metadata: (body.metadata ?? {}) as Record<string, unknown>,
      });
      return jsonResponse({ ok: true, result, requestId: id }, 201);
    }

    if (action === "create-property") {
      const registry = String(body.registry ?? "").trim();
      const result = await executeRpc(request, "command_create_property", {
        organizationId,
        idempotencyKey,
        externalReference: String(body.externalReference ?? ""),
        unitId: String(body.unitId ?? ""),
        code: requiredString(body, "code"),
        name: requiredString(body, "name"),
        status: String(body.status ?? "AVAILABLE"),
        acquisitionDate: String(body.acquisitionDate ?? ""),
        acquisitionCostCents: String(body.acquisitionCostCents ?? ""),
        currentValueCents: String(body.currentValueCents ?? ""),
        notes: String(body.notes ?? ""),
        propertyType: requiredString(body, "propertyType"),
        street: requiredString(body, "street"),
        number: String(body.number ?? ""),
        complement: String(body.complement ?? ""),
        neighborhood: String(body.neighborhood ?? ""),
        city: requiredString(body, "city"),
        state: requiredString(body, "state").toUpperCase(),
        postalCode: normalizedDigits(body.postalCode),
        registryHash: registry ? await securityHash("property-registry", registry) : "",
        registryLast4: registry.slice(-4),
        encryptedRegistryData: registry ? await encryptedValue({ registry }) : "",
        areaSquareMeters: String(body.areaSquareMeters ?? ""),
        bedrooms: String(body.bedrooms ?? ""),
        bathrooms: String(body.bathrooms ?? ""),
        parkingSpaces: String(body.parkingSpaces ?? ""),
        furnished: Boolean(body.furnished),
        condominiumName: String(body.condominiumName ?? ""),
        metadata: (body.metadata ?? {}) as Record<string, unknown>,
      });
      return jsonResponse({ ok: true, result, requestId: id }, 201);
    }

    if (action === "create-property-lease-bundle") {
      const propertyInput = recordValue(body.property);
      const counterpartyInput = recordValue(body.counterparty);
      const leaseInput = recordValue(body.lease);
      const propertyMode = String(body.propertyMode ?? (propertyInput.assetId ? "EXISTING" : "NEW"))
        .trim()
        .toUpperCase();
      const counterpartyMode = String(
        body.counterpartyMode ?? (counterpartyInput.counterpartyId ? "EXISTING" : "NEW"),
      )
        .trim()
        .toUpperCase();

      if (!["NEW", "EXISTING"].includes(propertyMode)) {
        throw new Error("Modo do imóvel inválido.");
      }
      if (!["NEW", "EXISTING"].includes(counterpartyMode)) {
        throw new Error("Modo do devedor inválido.");
      }

      const property =
        propertyMode === "EXISTING"
          ? { assetId: requiredString(propertyInput, "assetId") }
          : await (async () => {
              const registry = String(propertyInput.registry ?? "").trim();
              return {
                externalReference: String(propertyInput.externalReference ?? ""),
                unitId: String(propertyInput.unitId ?? ""),
                code: requiredString(propertyInput, "code"),
                name: requiredString(propertyInput, "name"),
                status: "AVAILABLE",
                acquisitionDate: dateField(propertyInput, "acquisitionDate", false),
                acquisitionCostCents: String(propertyInput.acquisitionCostCents ?? ""),
                currentValueCents: String(propertyInput.currentValueCents ?? ""),
                notes: String(propertyInput.notes ?? ""),
                propertyType: requiredString(propertyInput, "propertyType"),
                street: requiredString(propertyInput, "street"),
                number: String(propertyInput.number ?? ""),
                complement: String(propertyInput.complement ?? ""),
                neighborhood: String(propertyInput.neighborhood ?? ""),
                city: requiredString(propertyInput, "city"),
                state: requiredString(propertyInput, "state").toUpperCase(),
                postalCode: normalizedDigits(propertyInput.postalCode),
                registryHash: registry ? await securityHash("property-registry", registry) : "",
                registryLast4: registry.slice(-4),
                encryptedRegistryData: registry ? await encryptedValue({ registry }) : "",
                areaSquareMeters: String(propertyInput.areaSquareMeters ?? ""),
                bedrooms: String(propertyInput.bedrooms ?? ""),
                bathrooms: String(propertyInput.bathrooms ?? ""),
                parkingSpaces: String(propertyInput.parkingSpaces ?? ""),
                furnished: Boolean(propertyInput.furnished),
                condominiumName: String(propertyInput.condominiumName ?? ""),
                metadata: recordValue(propertyInput.metadata),
              };
            })();

      const counterparty =
        counterpartyMode === "EXISTING"
          ? { counterpartyId: requiredString(counterpartyInput, "counterpartyId") }
          : await (async () => {
              const partyType = String(counterpartyInput.partyType ?? "")
                .trim()
                .toUpperCase();
              if (!["PERSON", "LEGAL_ENTITY"].includes(partyType)) {
                throw new Error("Selecione se o devedor é pessoa física ou jurídica.");
              }
              const rawIdentifier = String(counterpartyInput.identifier ?? "").trim();
              const identifier =
                partyType === "PERSON"
                  ? normalizedDigits(rawIdentifier)
                  : normalizeCnpj(rawIdentifier);
              if (
                (partyType === "PERSON" && !validCpf(identifier)) ||
                (partyType === "LEGAL_ENTITY" && !validCnpj(identifier))
              ) {
                throw new Error("CPF/CNPJ incompatível com o tipo de pessoa.");
              }

              const phone = normalizedDigits(counterpartyInput.billingPhone);
              if (!validBrazilianMobile(phone)) {
                throw new Error("Informe um celular válido para o devedor.");
              }
              const email = String(counterpartyInput.billingEmail ?? "")
                .trim()
                .toLowerCase();
              const metadata = recordValue(counterpartyInput.metadata);
              const serializedMetadata = JSON.stringify(metadata) ?? "{}";
              if (serializedMetadata.length > 16_000) {
                throw new Error("Os dados adicionais da empresa excedem o limite permitido.");
              }
              const displayName = requiredString(counterpartyInput, "displayName");
              const legalName = String(counterpartyInput.legalName ?? "").trim();
              const identifierType = partyType === "PERSON" ? "CPF" : "CNPJ";
              return {
                partyType,
                identifierType,
                identifierHash: await securityHash("identifier", identifier),
                identifierLast4: identifier.slice(-4),
                displayName,
                legalName: legalName || (partyType === "LEGAL_ENTITY" ? displayName : ""),
                tradeName: String(counterpartyInput.tradeName ?? ""),
                encryptedPrivateData: await encryptedValue({ identifier, identifierType }),
                billingContactCiphertext: await encryptedValue({ value: phone, type: "PHONE" }),
                billingContactHash: await securityHash("billing-contact", phone),
                billingContactMasked: maskPhone(phone),
                billingEmailCiphertext: email
                  ? await encryptedValue({ value: email, type: "EMAIL" })
                  : "",
                billingEmailMasked: email ? maskEmail(email) : "",
                status: "ACTIVE",
                source: "API",
                metadata,
              };
            })();

      const lease = {
        monthlyRentCents: String(integerField(leaseInput, "monthlyRentCents", 1)),
        securityDepositCents: String(integerField(leaseInput, "securityDepositCents", 0)),
        guaranteeType: String(leaseInput.guaranteeType ?? "NONE")
          .trim()
          .toUpperCase(),
        startsAt: dateField(leaseInput, "startsAt", true),
        endsAt: dateField(leaseInput, "endsAt", false),
        dueDay: integerField(leaseInput, "dueDay", 1, 28),
        firstDueDate: dateField(leaseInput, "firstDueDate", true),
        adjustmentMode: String(leaseInput.adjustmentMode ?? "MANUAL")
          .trim()
          .toUpperCase(),
        adjustmentIndex: String(leaseInput.adjustmentIndex ?? ""),
        // Termos de cobrança (docs/28 seção 2) chegam dentro de lease.
        ...chargeTermsFields(leaseInput, "NONE"),
        correctionMode: String(leaseInput.correctionMode ?? "INDEX")
          .trim()
          .toUpperCase(),
        correctionReference: String(leaseInput.correctionReference ?? ""),
        termsSnapshot: recordValue(leaseInput.termsSnapshot),
      };

      if (!["NONE", "DEPOSIT", "GUARANTOR", "INSURANCE"].includes(lease.guaranteeType)) {
        throw new Error("Tipo de garantia inválido.");
      }
      if (!["FIXED", "INDEX", "MANUAL"].includes(lease.adjustmentMode)) {
        throw new Error("Modo de reajuste inválido.");
      }

      const result = await executeRpc(request, "command_create_property_lease_bundle", {
        organizationId,
        idempotencyKey,
        propertyMode,
        property,
        counterpartyMode,
        counterparty,
        lease,
      });
      return jsonResponse({ ok: true, result, requestId: id }, 201);
    }

    const rpcByAction: Partial<Record<AssetAction, string>> = {
      "create-vehicle-sale": "command_create_vehicle_sale",
      "create-property-lease": "command_create_property_lease",
      "create-vehicle-rental": "command_create_vehicle_rental",
      "create-charge": "command_create_asset_charge",
      "activate-agreement": "command_activate_asset_agreement",
      "terminate-agreement": "command_terminate_asset_agreement",
      "update-mileage": "command_update_vehicle_mileage",
      "add-expense": "command_add_asset_expense",
    };

    const rpc = rpcByAction[action];
    if (!rpc) return jsonResponse({ error: "Ação inválida." }, 422);

    // Termos de cobrança (docs/28 seção 2) chegam na raiz do payload.
    let chargeTerms: ChargeTermsFields = {};
    if (action === "create-vehicle-sale") {
      const saleMode = String(body.saleMode ?? "")
        .trim()
        .toUpperCase();
      const saleFrequency =
        saleMode === "INSTALLMENT"
          ? String(body.frequency ?? "")
              .trim()
              .toUpperCase() || "MONTHLY"
          : "ONCE";
      chargeTerms = chargeTermsFields(body, "SALE", saleFrequency);
    } else if (action === "create-vehicle-rental" || action === "create-property-lease") {
      chargeTerms = chargeTermsFields(body, "NONE");
    } else if (action === "create-charge") {
      chargeTerms = chargeTermsFields(body, "ANY");
    }

    const rpcInput: Record<string, unknown> = {
      ...body,
      ...chargeTerms,
      organizationId,
      idempotencyKey,
    };
    delete rpcInput.action;

    const result = await executeRpc(request, rpc, rpcInput);
    return jsonResponse(
      { ok: true, result, requestId: id },
      action.startsWith("create-") ? 201 : 200,
    );
  } catch (error) {
    const message = error instanceof Error ? error.message : "Falha inesperada.";
    const status = message.includes("Sessão")
      ? 401
      : message.includes("permission") || message.includes("permiss")
        ? 403
        : message.includes("não encontr")
          ? 404
          : message.includes("obrigat") ||
              message.includes("inválid") ||
              message.includes("incompat")
            ? 422
            : 500;
    return errorResponse(error, id, status);
  }
});
