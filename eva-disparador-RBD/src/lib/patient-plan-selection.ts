import { normalizePatientCompanyCnpj } from "@/lib/patient-company-reference";
import { patientPhoneDigits, patientWhatsAppPhone } from "@/lib/patient-phone-format";

export type PatientPlanCode =
  | "INDIVIDUAL"
  | "DUAL"
  | "FAMILY"
  | "FAMILY_PLUS_1"
  | "FAMILY_PLUS_2"
  | "COMPANY_1"
  | "COMPANY_2"
  | "COMPANY_3"
  | "COMPANY_4";

export interface PatientPlanOption {
  readonly name: string;
  readonly label: string;
  readonly planCode: PatientPlanCode;
  readonly amountCents: number;
  readonly totalLives: number;
  readonly dependentSlots: number;
  /** Empresa: billed to a CNPJ; the buyer is life 1, the others are employees. */
  readonly company?: true;
  /** Empresa: preço da tabela nova (flag eva.proposta_empresa_preco_faixa), quando o servidor vende nele. */
  readonly bandAmountCents?: number;
  /** Familiar + pessoa adicional (R$ 19 each), shown only when the server offers it. */
  readonly familyExtra?: true;
}

export const PATIENT_PLAN_OPTIONS: readonly PatientPlanOption[] = [
  {
    name: "Individual",
    label: "Plano individual",
    planCode: "INDIVIDUAL",
    amountCents: 3990,
    totalLives: 1,
    dependentSlots: 0,
  },
  {
    name: "Duplo",
    label: "Plano titular + 1 dependente",
    planCode: "DUAL",
    amountCents: 5990,
    totalLives: 2,
    dependentSlots: 1,
  },
  {
    name: "Familiar",
    label: "Plano titular + até 2 dependentes",
    planCode: "FAMILY",
    amountCents: 8990,
    totalLives: 3,
    dependentSlots: 2,
  },
  ...[1, 2].map((extras) => ({
    name: extras === 1 ? "Familiar + 1 pessoa" : "Familiar + 2 pessoas",
    label: `Plano titular + 2 dependentes + ${extras === 1 ? "1 pessoa adicional" : "2 pessoas adicionais"} (R$ 19,00 cada)`,
    planCode: `FAMILY_PLUS_${extras}` as PatientPlanCode,
    amountCents: 8990 + 1900 * extras,
    totalLives: 3 + extras,
    dependentSlots: 2 + extras,
    familyExtra: true as const,
  })),
  ...[1, 2, 3, 4].map((lives) => ({
    name: lives === 1 ? "Empresa 1 vida" : `Empresa ${lives} vidas`,
    label: "Plano empresa no CNPJ (R$ 39,90 por vida)",
    planCode: `COMPANY_${lives}` as PatientPlanCode,
    amountCents: 3990 * lives,
    // Preço novo (flag eva.proposta_empresa_preco_faixa, 20261031260000); o servidor decide qual vale.
    bandAmountCents: [3990, 5990, 8990, 10890][lives - 1],
    totalLives: lives,
    dependentSlots: lives - 1,
    company: true as const,
  })),
] as const;

export interface PatientPlanCompany {
  readonly cnpj: string;
  readonly name: string;
}

export interface PatientPlanSelection {
  readonly planCode: PatientPlanCode;
  readonly dependentCpfs: readonly string[];
  /** Celular de cada dependente (DDD + 9 dígitos), na mesma ordem dos CPFs. */
  readonly dependentPhones: readonly string[];
  readonly company?: PatientPlanCompany;
}

const DIGITS = /^\d{11}$/;

function normalizeCpfInput(value: unknown, allowBlank: boolean): string | null {
  if (typeof value !== "string") invalid("CPF inválido.");
  const raw = value.trim();
  if (!raw) {
    if (allowBlank) return null;
    invalid("CPF inválido.");
  }
  if (raw.length > 20 || !/^[0-9.\-\s]+$/.test(raw)) invalid("CPF inválido.");
  return raw.replace(/\D/g, "");
}

export function isValidCpf(value: string): boolean {
  if (!DIGITS.test(value) || /^([0-9])\1{10}$/.test(value)) return false;
  let sum = 0;
  for (let index = 0; index < 9; index += 1) sum += Number(value[index]) * (10 - index);
  let check = (sum * 10) % 11;
  if (check === 10) check = 0;
  if (check !== Number(value[9])) return false;
  sum = 0;
  for (let index = 0; index < 10; index += 1) sum += Number(value[index]) * (11 - index);
  check = (sum * 10) % 11;
  if (check === 10) check = 0;
  return check === Number(value[10]);
}

function invalid(message: string): never {
  throw new Error(message);
}

/**
 * Dependente exige celular (28/10/2026). Cada CPF preenchido precisa de um celular válido no mesmo
 * índice; celular sem CPF também é erro. O celular do titular pode ser repetido (menor sem celular).
 */
function normalizeDependentPhones(
  cpfByIndex: readonly (string | null)[],
  phones: readonly unknown[],
): string[] {
  const result: string[] = [];
  for (let index = 0; index < Math.max(cpfByIndex.length, phones.length); index += 1) {
    const raw = phones[index];
    const typed = typeof raw === "string" && patientPhoneDigits(raw).length > 0;
    if (cpfByIndex[index] == null) {
      if (typed) invalid("Informe o CPF do dependente que tem celular preenchido.");
      continue;
    }
    if (typeof raw !== "string" || !typed)
      invalid(
        "Informe o celular do dependente, com DDD. Se for menor sem celular, use o do titular.",
      );
    const phone = patientWhatsAppPhone(raw);
    if (!phone.ok) invalid("Celular do dependente inválido: use DDD e um celular (começa com 9).");
    result.push(phone.national);
  }
  return result;
}

export function normalizePatientPlanSelection(
  planCode: PatientPlanCode,
  cpfs: readonly unknown[],
  holderCpf?: unknown,
  company?: { cnpj: unknown; name: unknown },
  /** Celular de cada vaga, no mesmo índice do CPF. Ausente = só normaliza o CPF (sem cadastrar dependente). */
  phones?: readonly unknown[],
): PatientPlanSelection {
  const option = PATIENT_PLAN_OPTIONS.find((candidate) => candidate.planCode === planCode);
  if (!option) invalid("Plano inválido.");
  if (!Array.isArray(cpfs)) invalid("Quantidade de dependentes inválida para este plano.");

  const normalizedHolder = holderCpf === undefined ? null : normalizeCpfInput(holderCpf, false);
  if (normalizedHolder !== null && !isValidCpf(normalizedHolder))
    invalid("CPF do titular inválido.");

  const cpfByIndex = cpfs.map((value) => normalizeCpfInput(value, true));
  const dependentCpfs = cpfByIndex.filter((cpf): cpf is string => cpf !== null);
  if (dependentCpfs.length > option.dependentSlots)
    invalid("Quantidade de dependentes inválida para este plano.");
  if (dependentCpfs.some((cpf) => !isValidCpf(cpf))) invalid("CPF de dependente inválido.");
  if (new Set(dependentCpfs).size !== dependentCpfs.length) invalid("Dependentes duplicados.");
  if (normalizedHolder !== null && dependentCpfs.includes(normalizedHolder))
    invalid("O titular não pode ser dependente.");
  // CPF first (same order as the database), then the phone of each filled slot.
  const dependentPhones = phones === undefined ? [] : normalizeDependentPhones(cpfByIndex, phones);

  if (!option.company) {
    if (company !== undefined) invalid("Plano inválido.");
    return { planCode: option.planCode, dependentCpfs, dependentPhones };
  }
  // Empresa: every life is paid, so each employee CPF must be filled in.
  if (dependentCpfs.length !== option.dependentSlots) invalid("Informe o CPF de cada funcionário.");
  if (!company || typeof company.cnpj !== "string" || typeof company.name !== "string")
    invalid("Informe o CNPJ e a razão social.");
  let cnpj: string;
  try {
    cnpj = normalizePatientCompanyCnpj(company.cnpj);
  } catch {
    invalid("CNPJ inválido.");
  }
  if (!/^\d{14}$/.test(cnpj)) invalid("CNPJ inválido.");
  const name = company.name.trim();
  if (
    name.length < 3 ||
    name.length > 180 ||
    [...name].some((character) => character.charCodeAt(0) < 32 || character.charCodeAt(0) === 127)
  )
    invalid("Razão social inválida.");
  return { planCode: option.planCode, dependentCpfs, dependentPhones, company: { cnpj, name } };
}
