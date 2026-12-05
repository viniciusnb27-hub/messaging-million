import { decryptJson, encryptJson } from "../_shared/crypto.ts";
import { buildContractData, parseAgreementId, withoutSecrets } from "./contract-data.ts";

function assertEquals(actual: unknown, expected: unknown) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`Expected ${e}, received ${a}.`);
}

const KEY = "chave-de-teste-apenas-local";

Deno.test("decifra placa, Renavam, chassi, CPF, CNH e devolve o endereço", async () => {
  const rows = {
    agreement: { id: "a1", number: "VDA-1", agreement_type: "VEHICLE_SALE" },
    organization: {
      id: "o1",
      legal_name: "Celomar Veículos Ltda.",
      tax_id_hash: "h",
      encrypted_legal_data: await encryptJson({ taxId: "11222333000181" }, KEY),
    },
    counterparty: {
      id: "c1",
      display_name: "Carlos",
      identifier_type: "CPF",
      identifier_hash: "hash",
      identifier_last4: "8900",
      encrypted_private_data: await encryptJson(
        { identifier: "52998224725", identifierType: "CPF" },
        KEY,
      ),
      billing_contact_ciphertext: await encryptJson({ value: "45999998888", type: "PHONE" }, KEY),
      billing_contact_masked: "*******8888",
      driver_license_hash: "hash-cnh",
      driver_license_last4: "5678",
      driver_license_ciphertext: await encryptJson(
        { value: "12345675678", type: "DRIVER_LICENSE" },
        KEY,
      ),
      postal_code: "85801000",
      street: "Rua Paraná",
      number: "100",
      complement: null,
      district: "Centro",
      city: "Cascavel",
      state: "PR",
    },
    asset: { id: "b1", name: "Onix" },
    vehicle: {
      asset_id: "b1",
      plate_hash: "hash-placa",
      plate_masked: "***1D23",
      renavam_hash: "hash-renavam",
      encrypted_vehicle_data: await encryptJson(
        { plate: "ABC1D23", renavam: "12345678901", chassis: "9BWZZZ377VT004251" },
        KEY,
      ),
    },
    detail: { agreement_id: "a1" },
    plan: { agreement_id: "a1" },
  };

  const data = await buildContractData(rows, (ciphertext) => decryptJson(ciphertext, KEY));

  assertEquals(data.sensitive.vehicle, {
    plate: "ABC1D23",
    renavam: "12345678901",
    chassis: "9BWZZZ377VT004251",
  });
  assertEquals(data.sensitive.counterparty.identifier, "52998224725");
  assertEquals(data.sensitive.counterparty.driverLicenseNumber, "12345675678");
  assertEquals(data.sensitive.counterparty.address, {
    postalCode: "85801000",
    street: "Rua Paraná",
    number: "100",
    complement: null,
    district: "Centro",
    city: "Cascavel",
    state: "PR",
  });
  assertEquals(data.sensitive.organization.taxId, "11222333000181");

  // Nenhuma cifra ou hash sai da função.
  const serialized = JSON.stringify(data);
  for (const forbidden of ["v1.", "hash", "encrypted_", "_ciphertext"]) {
    if (serialized.includes(forbidden)) throw new Error(`Vazou ${forbidden}`);
  }
  assertEquals(data.vehicle?.plate_masked, "***1D23");
  assertEquals(data.counterparty?.driver_license_last4, "5678");
});

Deno.test("cifra ilegível não derruba o contrato", async () => {
  const data = await buildContractData(
    {
      agreement: { id: "a1" },
      organization: null,
      counterparty: { identifier_type: "CNPJ", encrypted_private_data: "v1.invalido.x" },
      asset: null,
      vehicle: { encrypted_vehicle_data: "lixo" },
      detail: {},
      plan: null,
    },
    (ciphertext) => decryptJson(ciphertext, KEY),
  );
  assertEquals(data.sensitive.vehicle, { plate: null, renavam: null, chassis: null });
  assertEquals(data.sensitive.counterparty.identifier, null);
  assertEquals(data.sensitive.counterparty.identifierType, "CNPJ");
  assertEquals(data.sensitive.counterparty.address, null);
});

Deno.test("valida o agreementId e remove colunas secretas", () => {
  assertEquals(
    parseAgreementId(" 0B000000-0000-4000-8000-000000000001 "),
    "0b000000-0000-4000-8000-000000000001",
  );
  let failed = false;
  try {
    parseAgreementId("1; drop table");
  } catch {
    failed = true;
  }
  assertEquals(failed, true);
  assertEquals(withoutSecrets({ a: 1, tax_id_hash: "x", encrypted_legal_data: "y" }), { a: 1 });
});
