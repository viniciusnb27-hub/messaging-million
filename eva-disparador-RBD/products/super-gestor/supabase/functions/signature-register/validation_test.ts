import {
  assertContractAwaitingSignature,
  assertPdfBytes,
  buildDocumentPath,
  byteSizeField,
  documentPathBelongsTo,
  isSignatureRegisterAction,
  looksLikePdf,
  MAX_PDF_BYTES,
  parseCreateUploadInput,
  parseRegisterInput,
  parseSignedAt,
  safeFileName,
  sha256Hex,
  statusForError,
  ValidationError,
} from "./validation.ts";

const ORG = "00000000-0000-4000-8000-000000000001";
const OTHER_ORG = "00000000-0000-4000-8000-000000000002";
const CONTRACT = "00000000-0000-4000-8000-0000000000a1";
const FILE = "00000000-0000-4000-8000-0000000000f1";
const NOW = new Date("2026-10-17T15:00:00.000Z");

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

function assertEquals(actual: unknown, expected: unknown, label = "valor") {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${label}: esperado ${e}, veio ${a}`);
}

function assertThrows(fn: () => unknown, includes: string) {
  try {
    fn();
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    assert(message.includes(includes), `mensagem "${message}" não contém "${includes}"`);
    return;
  }
  throw new Error(`esperava erro com "${includes}"`);
}

const encoder = new TextEncoder();
const fakePdf = encoder.encode("%PDF-1.4\n% termo de teste fictício\n%%EOF\n");

Deno.test("ações aceitas", () => {
  assert(isSignatureRegisterAction("create-upload"), "create-upload");
  assert(isSignatureRegisterAction("register"), "register");
  assert(!isSignatureRegisterAction("delete"), "delete não existe");
  assert(!isSignatureRegisterAction(undefined), "vazio");
});

Deno.test("caminho do documento amarra empresa e contrato", () => {
  const path = buildDocumentPath(ORG, CONTRACT, FILE);
  assertEquals(path, `${ORG}/${CONTRACT}/${FILE}.pdf`, "caminho");
  assert(documentPathBelongsTo(path, ORG, CONTRACT), "pertence");
  assert(!documentPathBelongsTo(path, OTHER_ORG, CONTRACT), "outra empresa");
  assert(!documentPathBelongsTo(`${ORG}/${CONTRACT}/../x.pdf`, ORG, CONTRACT), "subida de pasta");
  assert(!documentPathBelongsTo(`${ORG}/${CONTRACT}/termo.exe`, ORG, CONTRACT), "extensão");
  assertThrows(() => buildDocumentPath("x", CONTRACT, FILE), "organizationId inválido");
});

Deno.test("data da assinatura", () => {
  assertEquals(parseSignedAt("", NOW), NOW.toISOString(), "vazio usa agora");
  assertEquals(
    parseSignedAt("2026-10-16", NOW),
    "2026-10-16T15:00:00.000Z",
    "data vira meio-dia SP",
  );
  assertEquals(
    parseSignedAt("2026-10-16T10:30:00-03:00", NOW),
    "2026-10-16T13:30:00.000Z",
    "data e hora com fuso",
  );
  assertThrows(() => parseSignedAt("2026-10-20", NOW), "futuro");
  assertThrows(() => parseSignedAt("2026-02-30", NOW), "signedAt inválida");
  assertThrows(() => parseSignedAt("16/10/2026", NOW), "signedAt inválida");
  assertThrows(() => parseSignedAt("1999-12-31", NOW), "signedAt inválida");
  assertThrows(() => parseSignedAt(20261016, NOW), "signedAt inválida");
});

Deno.test("tamanho e tipo do PDF", () => {
  assertEquals(byteSizeField({ byteSize: 2048 }), 2048, "número");
  assertEquals(byteSizeField({ byteSize: "2048" }), 2048, "texto");
  assertThrows(() => byteSizeField({ byteSize: 0 }), "byteSize inválido");
  assertThrows(() => byteSizeField({ byteSize: MAX_PDF_BYTES + 1 }), "muito grande");
  assertThrows(
    () => parseCreateUploadInput({ contractId: CONTRACT, byteSize: 10, mimeType: "image/png" }),
    "PDF",
  );
  assertEquals(
    parseCreateUploadInput({
      contractId: CONTRACT,
      byteSize: 10,
      mimeType: "Application/PDF",
      fileName: "../a/b.pdf",
    }),
    { contractId: CONTRACT, byteSize: 10, mimeType: "application/pdf", fileName: "b.pdf" },
    "entrada de upload",
  );
});

Deno.test("conteúdo precisa ser PDF", () => {
  assert(looksLikePdf(fakePdf), "cabeçalho %PDF-");
  assert(!looksLikePdf(encoder.encode("GIF89a....")), "não é PDF");
  assertThrows(() => assertPdfBytes(new Uint8Array()), "vazio");
  assertThrows(() => assertPdfBytes(encoder.encode("<html></html>")), "PDF");
  assertPdfBytes(fakePdf);
});

Deno.test("SHA-256 calculado no servidor", async () => {
  assertEquals(
    await sha256Hex(encoder.encode("abc")),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    "vetor conhecido",
  );
  const hash = await sha256Hex(fakePdf);
  assert(/^[0-9a-f]{64}$/.test(hash), "formato hexadecimal");
});

Deno.test("registro de PDF já enviado", () => {
  const input = parseRegisterInput(
    {
      contractId: CONTRACT,
      objectPath: `${ORG}/${CONTRACT}/${FILE}.pdf`,
      signedAt: "2026-10-16",
      notes: " ok ",
    },
    ORG,
    NOW,
  );
  assertEquals(input.objectPath, `${ORG}/${CONTRACT}/${FILE}.pdf`, "caminho");
  assertEquals(input.fileName, `${FILE}.pdf`, "nome padrão do caminho");
  assertEquals(input.notes, "ok", "observação");
  assertThrows(
    () =>
      parseRegisterInput(
        { contractId: CONTRACT, objectPath: `${OTHER_ORG}/${CONTRACT}/${FILE}.pdf` },
        ORG,
        NOW,
      ),
    "objectPath inválido",
  );
  assertThrows(
    () =>
      parseRegisterInput(
        {
          contractId: CONTRACT,
          objectPath: `${ORG}/${CONTRACT}/${FILE}.pdf`,
          notes: "x".repeat(501),
        },
        ORG,
        NOW,
      ),
    "muito longo",
  );
});

Deno.test("contrato precisa estar aguardando assinatura", () => {
  assertContractAwaitingSignature({ status: "AWAITING_SIGNATURE", order_id: "x" });
  assertThrows(() => assertContractAwaitingSignature(null), "não encontrado");
  assertThrows(
    () => assertContractAwaitingSignature({ status: "SIGNED", order_id: "x" }),
    "não está aguardando",
  );
  assertThrows(
    () => assertContractAwaitingSignature({ status: "AWAITING_SIGNATURE", order_id: null }),
    "ativos",
  );
});

Deno.test("nome de arquivo seguro", () => {
  assertEquals(safeFileName("C:\\pasta\\termo.pdf"), "termo.pdf", "sem pasta");
  assertEquals(safeFileName(""), "termo-assinado.pdf", "padrão");
  assertEquals(safeFileName("a\u0000b.pdf"), "ab.pdf", "sem controle");
});

Deno.test("status HTTP por erro", () => {
  assertEquals(statusForError(new ValidationError("x")), 422, "validação");
  assertEquals(statusForError(new Error("Sessão inválida.")), 401, "sessão");
  assertEquals(
    statusForError(new Error("permissão negada para registrar contrato assinado.")),
    403,
    "permissão",
  );
  assertEquals(
    statusForError(new Error("Permissão negada: módulo de planos não habilitado.")),
    403,
    "módulo",
  );
  assertEquals(statusForError(new Error("contrato não encontrado.")), 404, "não encontrado");
  assertEquals(
    statusForError(new Error("contrato já tem termo assinado registrado.")),
    422,
    "duplicado",
  );
  assertEquals(
    statusForError(new Error("tamanho informado diferente do arquivo guardado.")),
    422,
    "tamanho",
  );
  assertEquals(statusForError(new Error("boom")), 500, "inesperado");
});
