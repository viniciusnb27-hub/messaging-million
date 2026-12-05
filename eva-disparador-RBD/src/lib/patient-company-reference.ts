import { normalizeCnpj } from "../../supabase/functions/_shared/public-data/normalize.ts";

export type PatientCompanyReference = {
  cnpj: string;
  companyName: string;
  tradeName: string | null;
  address: string | null;
  municipality: string | null;
  uf: string | null;
  cep: string | null;
  source: "YATTA_COFRE_CNPJ";
  referenceOnly: true;
};

export type PatientCompanyDeclaration = Pick<
  PatientCompanyReference,
  "companyName" | "tradeName" | "address" | "municipality" | "uf" | "cep"
>;

type JsonObject = Record<string, unknown>;

function asObject(value: unknown): JsonObject | null {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as JsonObject)
    : null;
}

function readText(source: JsonObject, keys: string[], maxLength: number): string | null {
  for (const key of keys) {
    const value = source[key];
    if (value === undefined || value === null || value === "") continue;
    if (typeof value !== "string") throw new Error("invalid_company_reference_shape");
    const text = value.trim();
    if (!text) continue;
    if (
      text.length > maxLength ||
      [...text].some((character) => character.charCodeAt(0) < 32 || character.charCodeAt(0) === 127)
    ) {
      throw new Error("invalid_company_reference_shape");
    }
    return text;
  }
  return null;
}

/** Validate patient-confirmed company details without assigning authority or source. */
export function normalizePatientCompanyDeclaration(input: unknown): PatientCompanyDeclaration {
  const declaration = asObject(input);
  const allowedKeys = new Set(["companyName", "tradeName", "address", "municipality", "uf", "cep"]);
  if (!declaration || Object.keys(declaration).some((key) => !allowedKeys.has(key))) {
    throw new Error("invalid_company_declaration");
  }

  const read = (key: string, maxLength: number) => {
    try {
      return readText(declaration, [key], maxLength);
    } catch {
      throw new Error("invalid_company_declaration");
    }
  };
  const companyName = read("companyName", 180);
  if (!companyName || companyName.length < 3) throw new Error("invalid_company_declaration");
  const tradeName = read("tradeName", 140);
  const address = read("address", 180);
  const municipality = read("municipality", 100);
  const uf = read("uf", 2);
  const cepRaw = read("cep", 9);

  if (
    (uf !== null && !/^[A-Z]{2}$/.test(uf)) ||
    (cepRaw !== null && !/^(?:\d{8}|\d{5}-\d{3})$/.test(cepRaw))
  ) {
    throw new Error("invalid_company_declaration");
  }

  return {
    companyName,
    tradeName,
    address,
    municipality,
    uf,
    cep: cepRaw?.replace("-", "") ?? null,
  };
}

/** Normalize numeric or Receita Federal alphanumeric CNPJ with EVA's canonical validator. */
export function normalizePatientCompanyCnpj(value: string): string {
  if (typeof value !== "string" || value.length > 32) throw new Error("invalid_cnpj");
  const normalized = normalizeCnpj(value);
  if (/^0{14}$/.test(normalized)) throw new Error("invalid_cnpj");
  return normalized;
}

/** Reduce raw Cofre data to non-authoritative company identity and basic location fields. */
export function reduceCofreCompanyReference(
  requestedCnpj: string,
  payload: unknown,
): PatientCompanyReference {
  const cnpj = normalizePatientCompanyCnpj(requestedCnpj);
  const root = asObject(payload);
  const basic = asObject(root?.basic);
  if (!root || !basic) throw new Error("invalid_company_reference_shape");

  const rootCnpj = readText(root, ["cnpj", "CNPJ"], 32);
  const basicCnpj = readText(basic, ["cnpj", "CNPJ"], 32);
  if (!rootCnpj && !basicCnpj) throw new Error("missing_company_reference_cnpj");
  for (const reportedCnpj of [rootCnpj, basicCnpj]) {
    if (reportedCnpj && normalizePatientCompanyCnpj(reportedCnpj) !== cnpj) {
      throw new Error("company_reference_cnpj_mismatch");
    }
  }

  const companyName = readText(basic, ["razaoSocial", "razao_social", "nome"], 180);
  if (!companyName) throw new Error("invalid_company_reference_shape");
  const addressSource =
    root.address === undefined || root.address === null ? {} : asObject(root.address);
  if (!addressSource) throw new Error("invalid_company_reference_shape");

  const uf = readText(addressSource, ["uf", "state"], 2)?.toUpperCase() ?? null;
  if (uf !== null && !/^[A-Z]{2}$/.test(uf)) {
    throw new Error("invalid_company_reference_shape");
  }
  const cepRaw = readText(addressSource, ["cep", "zipCode", "zip_code"], 16);
  if (cepRaw !== null && !/^(?:\d{8}|\d{5}-\d{3})$/.test(cepRaw)) {
    throw new Error("invalid_company_reference_shape");
  }
  const cep = cepRaw?.replace("-", "") ?? null;

  return {
    cnpj,
    companyName,
    tradeName: readText(basic, ["nomeFantasia", "nome_fantasia", "fantasia"], 140),
    address: readText(addressSource, ["logradouro", "address", "street"], 180),
    municipality: readText(addressSource, ["municipio", "municipality", "cidade", "city"], 100),
    uf,
    cep,
    source: "YATTA_COFRE_CNPJ",
    referenceOnly: true,
  };
}
