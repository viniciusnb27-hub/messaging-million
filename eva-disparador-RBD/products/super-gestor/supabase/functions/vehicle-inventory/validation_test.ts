import {
  addDays,
  buildPhotoPath,
  centsField,
  isInventoryAction,
  parsePriceInput,
  parseRegisterPhotoInput,
  parseReserveInput,
  photoExtension,
  photoPathBelongsTo,
  safeFileName,
  statusForError,
  todayInSaoPaulo,
  ValidationError,
} from "./validation.ts";

const ORG = "00000000-0000-4000-8000-000000000001";
const ASSET = "00000000-0000-4000-8000-0000000000a1";
const OTHER = "00000000-0000-4000-8000-0000000000b2";
const FILE = "00000000-0000-4000-8000-0000000000f1";
const CUSTOMER = "00000000-0000-4000-8000-0000000000c1";
const TODAY = "2026-10-17";

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

function assertEquals(actual: unknown, expected: unknown, label = "valor") {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${label}: esperado ${e}, recebido ${a}.`);
}

function assertValidation(run: () => unknown, contains: string) {
  try {
    run();
  } catch (error) {
    assert(error instanceof ValidationError, `erro inesperado: ${String(error)}`);
    assert(error.message.includes(contains), `mensagem "${error.message}" sem "${contains}"`);
    return;
  }
  throw new Error(`esperava erro com "${contains}"`);
}

Deno.test("reconhece só as ações do estoque", () => {
  assert(isInventoryAction("reserve"), "reserve");
  assert(isInventoryAction("create-photo-upload"), "create-photo-upload");
  assert(!isInventoryAction("create-vehicle"), "create-vehicle não é do estoque");
});

Deno.test("centavos aceitam inteiro ou string de dígitos", () => {
  assertEquals(centsField({ v: 4590000 }, "v", { required: true, positive: true }), "4590000");
  assertEquals(centsField({ v: "4590000" }, "v", { required: true, positive: true }), "4590000");
  assertEquals(centsField({}, "v", { required: false, positive: true }), null);
  assertEquals(centsField({ v: 0 }, "v", { required: true, positive: false }), "0");
  assertValidation(() => centsField({ v: 0 }, "v", { required: true, positive: true }), "inválido");
  assertValidation(
    () => centsField({ v: 10.5 }, "v", { required: true, positive: true }),
    "inválido",
  );
  assertValidation(
    () => centsField({ v: "-1" }, "v", { required: true, positive: false }),
    "inválido",
  );
  assertValidation(() => centsField({}, "v", { required: true, positive: true }), "obrigatório");
});

Deno.test("preço: mínimo não passa do anunciado e entrada não é futura", () => {
  const price = parsePriceInput(
    { assetId: ASSET, listedPriceCents: 7490000, minimumPriceCents: "7100000" },
    TODAY,
  );
  assertEquals(price.minimumPriceCents, "7100000");
  assertEquals(price.provided, { minimumPriceCents: true, purchasePriceCents: false });
  assertValidation(
    () => parsePriceInput({ assetId: ASSET, listedPriceCents: 100, minimumPriceCents: 101 }, TODAY),
    "mínimo",
  );
  assertValidation(
    () =>
      parsePriceInput(
        { assetId: ASSET, listedPriceCents: 100, stockEntryDate: "2026-10-18" },
        TODAY,
      ),
    "stockEntryDate",
  );
  assertValidation(
    () => parsePriceInput({ assetId: "x", listedPriceCents: 100 }, TODAY),
    "assetId",
  );
});

Deno.test("reserva: validade de hoje até 30 dias", () => {
  const ok = parseReserveInput(
    { assetId: ASSET, counterpartyId: CUSTOMER, reservedUntil: addDays(TODAY, 30) },
    TODAY,
  );
  assertEquals(ok.reservedUntil, "2026-11-16");
  assertValidation(
    () =>
      parseReserveInput(
        { assetId: ASSET, counterpartyId: CUSTOMER, reservedUntil: "2026-11-17" },
        TODAY,
      ),
    "reservedUntil",
  );
  assertValidation(
    () =>
      parseReserveInput(
        { assetId: ASSET, counterpartyId: CUSTOMER, reservedUntil: "2026-10-16" },
        TODAY,
      ),
    "reservedUntil",
  );
  assertValidation(
    () =>
      parseReserveInput(
        { assetId: ASSET, counterpartyId: CUSTOMER, reservedUntil: "2026-02-30" },
        TODAY,
      ),
    "reservedUntil",
  );
});

Deno.test("caminho da foto amarra organização e veículo", () => {
  const path = buildPhotoPath(ORG, ASSET, FILE, photoExtension("image/jpeg"));
  assertEquals(path, `${ORG}/${ASSET}/${FILE}.jpg`);
  assert(photoPathBelongsTo(path, ORG, ASSET), "caminho próprio");
  assert(!photoPathBelongsTo(path, ORG, OTHER), "outro veículo");
  assert(!photoPathBelongsTo(path, OTHER, ASSET), "outra organização");
  assert(!photoPathBelongsTo(`${ORG}/${ASSET}/../x.jpg`, ORG, ASSET), "travessia");
  assert(!photoPathBelongsTo(`${ORG}/${ASSET}/x.gif`, ORG, ASSET), "extensão");
  assertValidation(() => photoExtension("image/gif"), "mimeType");
});

Deno.test("registro de foto valida caminho, tipo e tamanho", () => {
  const path = `${ORG}/${ASSET}/${FILE}.webp`;
  const photo = parseRegisterPhotoInput(
    {
      assetId: ASSET,
      objectPath: path,
      mimeType: "image/webp",
      byteSize: 2048,
      fileName: "C:\\fotos\\frente.webp",
      isCover: true,
    },
    ORG,
  );
  assertEquals(photo.fileName, "frente.webp");
  assertEquals(photo.isCover, true);
  assertValidation(
    () =>
      parseRegisterPhotoInput(
        { assetId: OTHER, objectPath: path, mimeType: "image/webp", byteSize: 1 },
        ORG,
      ),
    "objectPath",
  );
  assertValidation(
    () =>
      parseRegisterPhotoInput(
        { assetId: ASSET, objectPath: path, mimeType: "image/webp", byteSize: 11 * 1024 * 1024 },
        ORG,
      ),
    "byteSize",
  );
  assertEquals(safeFileName("\u0007"), "foto");
});

Deno.test("status HTTP segue a mensagem do banco", () => {
  assertEquals(statusForError(new ValidationError("x")), 422);
  assertEquals(statusForError(new Error("Asset write permission required")), 403);
  assertEquals(
    statusForError(new Error("Tenant vertical module is not enabled for this operation")),
    403,
  );
  assertEquals(statusForError(new Error("veículo não encontrado.")), 404);
  assertEquals(statusForError(new Error("veículo não está disponível para reserva.")), 422);
  assertEquals(statusForError(new Error("Sessão inválida.")), 401);
  assertEquals(statusForError(new Error("boom")), 500);
});

Deno.test("hoje em São Paulo", () => {
  assertEquals(todayInSaoPaulo(new Date("2026-10-18T02:30:00Z")), "2026-10-17");
});
