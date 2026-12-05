// Importação dos contratos em andamento do Celomar (frente 17).
//
// A tela (ImportCenterPage > Importação Celomar) valida os CSVs no navegador
// e envia aqui um contrato por chamada. Esta função confere de novo os dados
// de identificação, calcula os hashes e cifra CPF/CNPJ, placa e contatos com
// os mesmos namespaces de asset-operations, e chama os comandos SQL da
// migration 202610170017 com o JWT do usuário (as permissões valem no banco).
//
// Ações: start, import-agreement, record-failure, finish.
// Nada aqui emite cobrança: parcelas pagas entram liquidadas e as em aberto
// ficam para a régua de cobrança.

import { gestorServe } from "../_shared/gestor/serve.ts";
import { encryptJson, sha256 } from "../_shared/gestor/crypto.ts";
import { normalizeCnpj, validCnpj } from "../_shared/gestor/cnpj.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";

// Presets com gravação habilitada. Outros layouts passam pelo mapeador e pelo dry-run no
// navegador, mas só gravam depois que o comando SQL da entidade existir.
const SUPPORTED_PRESETS = new Set(["celomar"]);

type Action = "start" | "import-agreement" | "record-failure" | "finish";

class RequestError extends Error {}

function record(value: unknown): Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function text(value: unknown): string {
  return typeof value === "string" ? value.trim() : typeof value === "number" ? String(value) : "";
}

function requiredText(source: Record<string, unknown>, field: string, label = field): string {
  const value = text(source[field]);
  if (!value) throw new RequestError(`${label} é obrigatório.`);
  return value;
}

function integer(source: Record<string, unknown>, field: string, min = 0): number {
  const value = Number(source[field]);
  if (!Number.isSafeInteger(value) || value < min) throw new RequestError(`${field} inválido.`);
  return value;
}

function isoDate(source: Record<string, unknown>, field: string, required: boolean): string {
  const value = text(source[field]);
  if (!value && !required) return "";
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) throw new RequestError(`${field} inválida.`);
  const parsed = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== value) {
    throw new RequestError(`${field} inválida.`);
  }
  return value;
}

function validCpf(value: string): boolean {
  if (!/^\d{11}$/.test(value) || /^(\d)\1{10}$/.test(value)) return false;
  const digit = (length: number) => {
    let sum = 0;
    for (let index = 0; index < length; index += 1) {
      sum += Number(value[index]) * (length + 1 - index);
    }
    const remainder = (sum * 10) % 11;
    return remainder === 10 ? 0 : remainder;
  };
  return value[9] === String(digit(9)) && value[10] === String(digit(10));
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

async function encryptedValue(value: Record<string, unknown>): Promise<string> {
  const key = Deno.env.get("GESTOR_DATA_ENCRYPTION_KEY");
  if (!key) throw new Error("Chave de criptografia não configurada.");
  return encryptJson(value, key);
}

// Mesmo cálculo de asset-operations: os hashes precisam bater para que a
// segunda via e o cadastro manual encontrem os clientes importados.
async function securityHash(namespace: string, value: string): Promise<string> {
  const pepper =
    Deno.env.get("GESTOR_PUBLIC_PAYMENT_SECURITY_PEPPER") ??
    Deno.env.get("GESTOR_DATA_ENCRYPTION_KEY");
  if (!pepper) throw new Error("Pepper de segurança não configurado.");
  return sha256(`${pepper}:${namespace}:${value}`);
}

async function partyInput(value: unknown, label: string) {
  const party = record(value);
  const rawDocument = text(party.document);
  const documentType = text(party.documentType);
  const document =
    documentType === "CNPJ" ? normalizeCnpj(rawDocument) : rawDocument.replace(/\D/g, "");
  if (
    (documentType === "CPF" && !validCpf(document)) ||
    (documentType === "CNPJ" && !validCnpj(document)) ||
    (documentType !== "CPF" && documentType !== "CNPJ")
  ) {
    throw new RequestError(`${label}: CPF ou CNPJ inválido.`);
  }
  const name = requiredText(party, "name", `${label}: nome`);
  const phone = text(party.phone).replace(/\D/g, "");
  const email = text(party.email).toLowerCase();

  return {
    externalReference: text(party.code),
    partyType: documentType === "CPF" ? "PERSON" : "LEGAL_ENTITY",
    identifierType: documentType,
    identifierHash: await securityHash("identifier", document),
    identifierLast4: document.slice(-4),
    displayName: name,
    encryptedPrivateData: await encryptedValue({
      identifier: document,
      identifierType: documentType,
    }),
    billingContactCiphertext: phone ? await encryptedValue({ value: phone, type: "PHONE" }) : "",
    billingContactHash: phone ? await securityHash("billing-contact", phone) : "",
    billingContactMasked: phone ? maskPhone(phone) : "",
    billingEmailCiphertext: email ? await encryptedValue({ value: email, type: "EMAIL" }) : "",
    billingEmailMasked: email ? maskEmail(email) : "",
  };
}

async function vehicleInput(value: unknown) {
  const vehicle = record(value);
  const plate = text(vehicle.plate)
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, "");
  if (!/^[A-Z]{3}\d[A-Z0-9]\d{2}$/.test(plate)) throw new RequestError("Placa inválida.");
  const renavam = text(vehicle.renavam).replace(/\D/g, "");
  const chassis = text(vehicle.chassis)
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, "");
  if (renavam && !/^\d{9,11}$/.test(renavam)) throw new RequestError("RENAVAM inválido.");
  if (chassis && !/^[A-HJ-NPR-Z0-9]{17}$/.test(chassis)) throw new RequestError("Chassi inválido.");

  return {
    code: requiredText(vehicle, "code", "Código do veículo"),
    plateHash: await securityHash("vehicle-plate", plate),
    plateMasked: `***${plate.slice(-4)}`,
    renavamHash: renavam ? await securityHash("vehicle-renavam", renavam.padStart(11, "0")) : "",
    encryptedVehicleData: await encryptedValue({ plate, renavam, chassis }),
    chassisLast6: chassis.slice(-6),
    make: requiredText(vehicle, "make", "Marca"),
    model: requiredText(vehicle, "model", "Modelo"),
    trim: text(vehicle.trim),
    manufactureYear: integer(vehicle, "manufactureYear", 1900),
    modelYear: integer(vehicle, "modelYear", 1900),
    color: text(vehicle.color),
    fuel: text(vehicle.fuel),
    mileage: integer({ mileage: vehicle.mileage ?? 0 }, "mileage"),
    acquisitionDate: isoDate(vehicle, "acquisitionDate", false),
    acquisitionCostCents:
      vehicle.acquisitionCostCents === undefined ? "" : integer(vehicle, "acquisitionCostCents"),
  };
}

function installmentsInput(value: unknown) {
  if (!Array.isArray(value)) throw new RequestError("installments precisa ser uma lista.");
  if (value.length > 480) throw new RequestError("Cronograma com mais de 480 parcelas.");
  return value.map((raw) => {
    const item = record(raw);
    const paidAt = isoDate(item, "paidAt", false);
    return {
      sequence: integer(item, "sequence", 1),
      dueDate: isoDate(item, "dueDate", true),
      amountCents: integer(item, "amountCents", 1),
      principalCents: integer(item, "principalCents"),
      interestCents: integer(item, "interestCents"),
      paidAmountCents: integer(item, "paidAmountCents"),
      ...(paidAt ? { paidAt } : {}),
    };
  });
}

async function agreementInput(bundle: Record<string, unknown>) {
  const kind = text(bundle.kind);
  const number = requiredText(bundle, "number", "Número do contrato");
  const terms = record(bundle.terms);
  const base = {
    customer: await partyInput(bundle.customer, "Cliente"),
    vehicle: await vehicleInput(bundle.vehicle),
    terms: {
      financingMonthlyRateBasisPoints: integer(terms, "financingMonthlyRateBasisPoints"),
      amortizationMethod: text(terms.amortizationMethod) || "LINEAR",
      lateFeeBasisPoints: integer(terms, "lateFeeBasisPoints"),
      lateInterestMonthlyBasisPoints: integer(terms, "lateInterestMonthlyBasisPoints"),
      graceDays: integer(terms, "graceDays"),
    },
    installments: installmentsInput(bundle.installments),
    sourceFile: text(bundle.sourceFile),
    sourceLine: Number(bundle.sourceLine) || null,
    scheduleDifferenceCents:
      bundle.scheduleDifferenceCents === undefined ? null : Number(bundle.scheduleDifferenceCents),
  };

  if (kind === "VEHICLE_SALE") {
    const sale = record(bundle.sale);
    return {
      ...base,
      agreement: {
        type: kind,
        number,
        saleDate: isoDate(sale, "saleDate", true),
        salePriceCents: integer(sale, "salePriceCents", 1),
        downPaymentCents: integer(sale, "downPaymentCents"),
        financedPrincipalCents: integer(sale, "financedPrincipalCents", 1),
        declaredInstallmentCount: integer(sale, "declaredInstallmentCount", 1),
        firstDueDate: isoDate(sale, "firstDueDate", true),
        frequency: text(sale.frequency) || "MONTHLY",
      },
    };
  }
  if (kind === "VEHICLE_RENTAL") {
    const rental = record(bundle.rental);
    return {
      ...base,
      ...(bundle.driver ? { driver: await partyInput(bundle.driver, "Motorista") } : {}),
      agreement: {
        type: kind,
        number,
        startsAt: isoDate(rental, "startsAt", true),
        endsAt: isoDate(rental, "endsAt", false),
        weeklyAmountCents: integer(rental, "weeklyAmountCents", 1),
        securityDepositCents: integer(rental, "securityDepositCents"),
        firstDueDate: isoDate(rental, "firstDueDate", true),
        startMileage: integer({ value: rental.startMileage ?? 0 }, "value"),
        platform: text(rental.platform),
      },
    };
  }
  throw new RequestError("Tipo de contrato inválido.");
}

async function resolveTenant(tenantSlug: string) {
  const service = serviceClient();
  const { data: tenant, error } = await service
    .from("platform_tenants")
    .select("id, organization_id")
    .eq("slug", tenantSlug)
    .eq("status", "ACTIVE")
    .single();
  if (error || !tenant?.organization_id) throw new RequestError("Tenant não encontrado.");

  // Desligar a instância no registro central vale também para esta função.
  const { data: open, error: openError } = await service.rpc("tenant_instance_open", {
    target_organization_id: tenant.organization_id,
  });
  if (openError) throw new Error("Não foi possível validar a instância deste tenant.");
  if (open !== true) throw new RequestError("Tenant não encontrado.");

  const { data: modules, error: moduleError } = await service
    .from("tenant_module_entitlements")
    .select("module_code")
    .eq("tenant_id", tenant.id)
    .eq("organization_id", tenant.organization_id)
    .eq("enabled", true)
    .in("module_code", ["vehicle_sales", "vehicle_rentals"]);
  if (moduleError) throw new Error("Não foi possível validar os módulos deste tenant.");

  return {
    organizationId: String(tenant.organization_id),
    modules: new Set((modules ?? []).map((item) => String(item.module_code))),
  };
}

async function rpc(request: Request, functionName: string, input: Record<string, unknown>) {
  const client = authenticatedClient(request);
  const { data: authData, error: authError } = await client.auth.getUser();
  if (authError || !authData.user) throw new RequestError("Sessão inválida.");
  const { data, error } = await client.rpc(functionName, { input });
  if (error) throw new RequestError(error.message);
  return data as unknown;
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  if (request.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);

  try {
    const body = record(await request.json());
    const preset = text(body.preset) || "celomar";
    if (!SUPPORTED_PRESETS.has(preset)) {
      throw new RequestError(`Preset "${preset}" ainda não tem gravação habilitada.`);
    }
    const action = text(body.action) as Action;
    const tenant = await resolveTenant(requiredText(body, "tenantSlug"));
    if (tenant.modules.size === 0) {
      throw new RequestError("Permissão negada: venda e locação de veículos não habilitadas.");
    }
    const organizationId = tenant.organizationId;

    if (action === "start") {
      const result = await rpc(request, "command_start_celomar_import", {
        organizationId,
        fileSha256: requiredText(body, "fileSha256"),
        fileName: text(body.fileName),
        totalRows: integer(body, "totalRows"),
        validRows: integer(body, "validRows"),
        invalidRows: integer(body, "invalidRows"),
        report: { ...record(body.report), preset, mapping: record(body.mapping) },
      });
      return jsonResponse({ ok: true, result, requestId: id }, 200);
    }

    if (action === "import-agreement") {
      const bundle = record(body.bundle);
      const kind = text(bundle.kind);
      const module = kind === "VEHICLE_SALE" ? "vehicle_sales" : "vehicle_rentals";
      if (!tenant.modules.has(module)) {
        throw new RequestError("Permissão negada: módulo não habilitado para este tenant.");
      }
      const input = await agreementInput(bundle);
      const result = await rpc(request, "command_import_celomar_agreement", {
        organizationId,
        importJobId: text(body.importJobId),
        rowNumber: integer(body, "rowNumber", 1),
        ...input,
      });
      return jsonResponse({ ok: true, result, requestId: id }, 200);
    }

    if (action === "record-failure") {
      const result = await rpc(request, "command_record_celomar_import_failure", {
        organizationId,
        importJobId: requiredText(body, "importJobId"),
        rowNumber: integer(body, "rowNumber", 1),
        agreementNumber: text(body.agreementNumber),
        message: text(body.message).slice(0, 500),
      });
      return jsonResponse({ ok: true, result, requestId: id }, 200);
    }

    if (action === "finish") {
      const result = await rpc(request, "command_finish_celomar_import", {
        organizationId,
        importJobId: requiredText(body, "importJobId"),
      });
      return jsonResponse({ ok: true, result, requestId: id }, 200);
    }

    throw new RequestError("Ação inválida.");
  } catch (error) {
    return errorResponse(error, id, error instanceof RequestError ? 400 : 500);
  }
});
