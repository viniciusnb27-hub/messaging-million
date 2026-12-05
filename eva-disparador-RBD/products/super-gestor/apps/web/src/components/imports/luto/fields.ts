/**
 * Conversões de campos próprias da carteira funerária. As regras comuns
 * (valor em reais, percentual, telefone, e-mail, dígito do CPF) vêm de
 * `../celomar/parsers`, que não é alterado aqui.
 */
import { validCpf, type FieldResult } from "../celomar/parsers";
import { normalizeHeader } from "../celomar/csv";
import type { LutoContractStatus } from "./types";

const ok = <T>(value: T): FieldResult<T> => ({ ok: true, value });
const fail = <T>(message: string): FieldResult<T> => ({ ok: false, message });

export interface PersonCpf {
  value: string;
  /** O Excel apagou zeros à esquerda e eles foram recolocados. */
  padded: boolean;
}

/**
 * CPF de pessoa física, com ou sem pontos. CNPJ não é aceito. Quando o Excel
 * transforma o CPF em número e some com os zeros da frente (9 ou 10 dígitos),
 * os zeros são recolocados e a linha recebe um alerta.
 */
export function parsePersonCpf(raw: string): FieldResult<PersonCpf> {
  // As mensagens não repetem o valor digitado: elas aparecem na tela e no
  // relatório baixado, e um CPF real com um dígito errado ficaria aberto.
  const digits = raw.replace(/[.\-\s]/g, "");
  if (!digits) return fail("CPF vazio.");
  const compact = digits.replace(/\//g, "").toUpperCase();
  const ending = finalDigits(compact);
  if (/^[A-Z0-9]{12}\d{2}$/.test(compact)) {
    return fail(`O valor${ending} parece um CNPJ. Aqui só vale CPF de pessoa.`);
  }
  if (!/^\d+$/.test(digits)) return fail("CPF inválido. Use só números, pontos e hífen.");
  if (digits.length > 11 || digits.length < 9) {
    return fail(`CPF inválido${ending}. O CPF tem 11 dígitos.`);
  }
  const value = digits.padStart(11, "0");
  if (!validCpf(value)) return fail(`CPF inválido${ending}. Confira os dígitos verificadores.`);
  return ok({ value, padded: value !== digits });
}

/** " (final 06)": só os 2 últimos caracteres, como no CPF mascarado da prévia. */
function finalDigits(compact: string): string {
  return compact.length >= 2 ? ` (final ${compact.slice(-2)})` : "";
}

function isoFromParts(year: number, month: number, day: number): string | null {
  const date = new Date(Date.UTC(year, month - 1, day));
  if (
    date.getUTCFullYear() !== year ||
    date.getUTCMonth() !== month - 1 ||
    date.getUTCDate() !== day
  ) {
    return null;
  }
  return date.toISOString().slice(0, 10);
}

/**
 * Data `dd/mm/aaaa` (ou `aaaa-mm-dd`). Aceita desde 1900, porque titulares de
 * plano funerário nascidos antes de 1950 são comuns (o leitor do Celomar
 * começa em 1950).
 */
export function parseDateBr(raw: string): FieldResult<string> {
  const text = raw.trim();
  const br = /^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$/.exec(text);
  const isoMatch = /^(\d{4})-(\d{2})-(\d{2})$/.exec(text);
  let iso: string | null;
  if (br) iso = isoFromParts(Number(br[3]), Number(br[2]), Number(br[1]));
  else if (isoMatch)
    iso = isoFromParts(Number(isoMatch[1]), Number(isoMatch[2]), Number(isoMatch[3]));
  else return fail(`Data inválida: "${raw}". Use dd/mm/aaaa.`);
  if (!iso) return fail(`Data inexistente: "${raw}".`);
  if (iso < "1900-01-01" || iso > "2100-12-31") {
    return fail(`Data fora do intervalo aceito: "${raw}".`);
  }
  return ok(iso);
}

/** Competência `mm/aaaa` (ou `aaaa-mm`) para `aaaa-mm`. */
export function parseCompetence(raw: string): FieldResult<string> {
  const text = raw.trim();
  const br = /^(\d{1,2})[/.-](\d{4})$/.exec(text);
  const iso = /^(\d{4})-(\d{1,2})$/.exec(text);
  const year = Number(br ? br[2] : iso?.[1]);
  const month = Number(br ? br[1] : iso?.[2]);
  if ((!br && !iso) || month < 1 || month > 12 || year < 1990 || year > 2100) {
    return fail(`Competência inválida: "${raw}". Use mm/aaaa, por exemplo 10/2026.`);
  }
  return ok(`${year}-${String(month).padStart(2, "0")}`);
}

export function formatCompetence(competence: string): string {
  const [year, month] = competence.split("-");
  return `${month}/${year}`;
}

/** SIM/NÃO, S/N, X, 1/0, true/false. */
export function parseYesNo(raw: string): FieldResult<boolean> {
  const text = normalizeHeader(raw);
  if (["sim", "s", "x", "1", "true", "yes"].includes(text)) return ok(true);
  if (["nao", "n", "0", "false", "no"].includes(text)) return ok(false);
  return fail(`Valor inválido: "${raw}". Use SIM ou NAO.`);
}

const contractStatusAliases: Record<string, LutoContractStatus> = {
  ativo: "ATIVO",
  ativa: "ATIVO",
  vigente: "ATIVO",
  suspenso: "SUSPENSO",
  suspensa: "SUSPENSO",
  cancelado: "CANCELADO",
  cancelada: "CANCELADO",
  encerrado: "CANCELADO",
};

export function parseContractStatus(raw: string): FieldResult<LutoContractStatus> {
  const status = contractStatusAliases[normalizeHeader(raw)];
  return status
    ? ok(status)
    : fail(`Situação inválida: "${raw}". Use ATIVO, SUSPENSO ou CANCELADO.`);
}

export function parseSellerStatus(raw: string): FieldResult<boolean> {
  const text = normalizeHeader(raw);
  if (["ativo", "ativa"].includes(text)) return ok(true);
  if (["inativo", "inativa", "desligado", "desligada"].includes(text)) return ok(false);
  return fail(`Situação inválida: "${raw}". Use ATIVO ou INATIVO.`);
}

const relationships: Record<string, string> = {
  conjuge: "CONJUGE",
  esposo: "CONJUGE",
  esposa: "CONJUGE",
  marido: "CONJUGE",
  mulher: "CONJUGE",
  companheiro: "CONJUGE",
  companheira: "CONJUGE",
  filho: "FILHO",
  filha: "FILHA",
  enteado: "ENTEADO",
  enteada: "ENTEADA",
  pai: "PAI",
  mae: "MAE",
  sogro: "SOGRO",
  sogra: "SOGRA",
  neto: "NETO",
  neta: "NETA",
  irmao: "IRMAO",
  irma: "IRMA",
  avo: "AVO",
  genro: "GENRO",
  nora: "NORA",
  sobrinho: "SOBRINHO",
  sobrinha: "SOBRINHA",
  outro: "OUTRO",
  outra: "OUTRO",
};

/**
 * Parentesco conhecido, já padronizado. Valor desconhecido não é erro: volta
 * `undefined` e a linha recebe um alerta, porque a regra de quem pode ser
 * dependente ainda não foi definida pelo cliente.
 */
export function normalizeRelationship(raw: string): string | undefined {
  return relationships[normalizeHeader(raw)];
}

const paymentMethods: Record<string, string> = {
  pix: "PIX",
  boleto: "BOLETO",
  carne: "CARNE",
  cartao: "CARTAO",
  cartao_de_credito: "CARTAO",
  credito: "CARTAO",
  debito_automatico: "DEBITO_AUTOMATICO",
  debito: "DEBITO_AUTOMATICO",
  dinheiro: "DINHEIRO",
  cobrador: "DINHEIRO",
};

export function parsePaymentMethod(raw: string): FieldResult<string> {
  const method = paymentMethods[normalizeHeader(raw)];
  return method
    ? ok(method)
    : fail(
        `Forma de pagamento desconhecida: "${raw}". Use PIX, BOLETO, CARNE, CARTAO, DEBITO_AUTOMATICO ou DINHEIRO.`,
      );
}

const ufs = new Set(
  "AC AL AM AP BA CE DF ES GO MA MG MS MT PA PB PE PI PR RJ RN RO RR RS SC SE SP TO".split(" "),
);

export function parseUf(raw: string): FieldResult<string> {
  const uf = raw.trim().toUpperCase();
  return ufs.has(uf) ? ok(uf) : fail(`UF inválida: "${raw}". Use a sigla, por exemplo PR.`);
}

export function parseCep(raw: string): FieldResult<string> {
  const digits = raw.replace(/\D/g, "");
  return /^\d{8}$/.test(digits) ? ok(digits) : fail(`CEP inválido: "${raw}". O CEP tem 8 dígitos.`);
}

/** Idade completa em anos numa data de referência. */
export function ageAt(birthDate: string, reference: string): number {
  const [by, bm, bd] = birthDate.split("-").map(Number);
  const [ry, rm, rd] = reference.split("-").map(Number);
  let age = (ry ?? 0) - (by ?? 0);
  if ((rm ?? 0) < (bm ?? 0) || ((rm ?? 0) === (bm ?? 0) && (rd ?? 0) < (bd ?? 0))) age -= 1;
  return age;
}
