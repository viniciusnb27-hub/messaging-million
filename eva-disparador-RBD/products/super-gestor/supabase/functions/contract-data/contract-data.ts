// Montagem dos dados completos do contrato de veículo (função contract-data).
//
// Sem dependências de Deno nem do Supabase, para ser testado isolado: recebe
// as linhas lidas do banco e uma função de decifrar, devolve as linhas sem
// cifras/hashes e um bloco `sensitive` com os dados decifrados.

export type Row = Record<string, unknown>;

export type Decrypt = (ciphertext: string) => Promise<Record<string, unknown>>;

export interface ContractRows {
  agreement: Row;
  organization: Row | null;
  counterparty: Row | null;
  asset: Row | null;
  vehicle: Row | null;
  /** `vehicle_sales` ou `vehicle_rentals`, conforme o tipo. */
  detail: Row;
  /** `receivable_plans` do acordo. */
  plan: Row | null;
}

export interface ContractAddress {
  postalCode: string | null;
  street: string | null;
  number: string | null;
  complement: string | null;
  district: string | null;
  city: string | null;
  state: string | null;
}

export interface ContractSensitiveData {
  vehicle: { plate: string | null; renavam: string | null; chassis: string | null };
  counterparty: {
    identifier: string | null;
    identifierType: string | null;
    driverLicenseNumber: string | null;
    address: ContractAddress | null;
  };
  organization: { taxId: string | null };
}

export interface ContractData extends ContractRows {
  sensitive: ContractSensitiveData;
}

/** Colunas que nunca saem da função: cifras, hashes e dados privados. */
const HIDDEN_COLUMN = /(_hash|_ciphertext)$|^encrypted_/;

export function withoutSecrets(row: Row | null): Row | null {
  if (!row) return null;
  return Object.fromEntries(Object.entries(row).filter(([key]) => !HIDDEN_COLUMN.test(key)));
}

function text(value: unknown): string | null {
  if (typeof value === "number" && Number.isFinite(value)) return String(value);
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed ? trimmed : null;
}

async function decryptField(
  decrypt: Decrypt,
  ciphertext: unknown,
): Promise<Record<string, unknown> | null> {
  const value = text(ciphertext);
  if (!value) return null;
  try {
    return await decrypt(value);
  } catch {
    // Cifra antiga, chave trocada ou dado corrompido: o contrato sai com o
    // dado mascarado em vez de falhar inteiro.
    return null;
  }
}

export function addressFromCounterparty(counterparty: Row | null): ContractAddress | null {
  if (!counterparty) return null;
  const address: ContractAddress = {
    postalCode: text(counterparty.postal_code),
    street: text(counterparty.street),
    number: text(counterparty.number),
    complement: text(counterparty.complement),
    district: text(counterparty.district),
    city: text(counterparty.city),
    state: text(counterparty.state),
  };
  return Object.values(address).some((value) => value !== null) ? address : null;
}

/** Decifra placa, Renavam, chassi, CPF/CNPJ, CNH e CNPJ do vendedor. */
export async function buildContractData(
  rows: ContractRows,
  decrypt: Decrypt,
): Promise<ContractData> {
  const [vehicleData, privateData, driverLicense, legalData] = await Promise.all([
    decryptField(decrypt, rows.vehicle?.encrypted_vehicle_data),
    decryptField(decrypt, rows.counterparty?.encrypted_private_data),
    decryptField(decrypt, rows.counterparty?.driver_license_ciphertext),
    decryptField(decrypt, rows.organization?.encrypted_legal_data),
  ]);

  return {
    agreement: withoutSecrets(rows.agreement) ?? {},
    organization: withoutSecrets(rows.organization),
    counterparty: withoutSecrets(rows.counterparty),
    asset: withoutSecrets(rows.asset),
    vehicle: withoutSecrets(rows.vehicle),
    detail: withoutSecrets(rows.detail) ?? {},
    plan: withoutSecrets(rows.plan),
    sensitive: {
      vehicle: {
        plate: text(vehicleData?.plate),
        renavam: text(vehicleData?.renavam),
        chassis: text(vehicleData?.chassis),
      },
      counterparty: {
        identifier: text(privateData?.identifier),
        identifierType:
          text(privateData?.identifierType) ?? text(rows.counterparty?.identifier_type),
        driverLicenseNumber: text(driverLicense?.value),
        address: addressFromCounterparty(rows.counterparty),
      },
      organization: {
        taxId: text(legalData?.taxId) ?? text(legalData?.cnpj),
      },
    },
  };
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function parseAgreementId(value: unknown): string {
  const id = String(value ?? "").trim();
  if (!UUID.test(id)) throw new Error("agreementId inválido.");
  return id.toLowerCase();
}
