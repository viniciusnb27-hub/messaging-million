/**
 * Simulação da carteira da Luto Cruzeiro do Sul: lê as seis planilhas no
 * navegador, confere campos e vínculos e monta a prévia por família.
 * Nada é gravado aqui.
 */
import { CsvParseError, parseCsv } from "../celomar/csv";
import {
  formatCents,
  formatDateBr,
  parseEmail,
  parseInteger,
  parseMoneyCents,
  parsePercentBasisPoints,
  parsePhone,
  todayInSaoPaulo,
  type FieldResult,
} from "../celomar/parsers";
import { maskIdentifier } from "../../../lib/portfolio-profile";
import {
  ageAt,
  formatCompetence,
  normalizeRelationship,
  parseCep,
  parseCompetence,
  parseContractStatus,
  parseDateBr,
  parsePaymentMethod,
  parsePersonCpf,
  parseSellerStatus,
  parseUf,
  parseYesNo,
} from "./fields";
import { lutoFileSpecs } from "./spec";
import {
  lutoFileKinds,
  type LutoContract,
  type LutoContractPreview,
  type LutoDependent,
  type LutoDryRunReport,
  type LutoFamilyPreview,
  type LutoFileKind,
  type LutoFiles,
  type LutoFileSummary,
  type LutoHolder,
  type LutoImportIssue,
  type LutoInstallment,
  type LutoIssueSeverity,
  type LutoParsedPortfolio,
  type LutoPlan,
  type LutoSeller,
} from "./types";

/** Teto legal da multa por atraso em relação de consumo (CDC, art. 52, § 1º): 2%. */
export const LATE_FEE_LEGAL_CAP_BASIS_POINTS = 200;
/** Juros de mora sugeridos (1% ao mês). Acima disso a simulação avisa. */
export const LATE_INTEREST_SUGGESTED_BASIS_POINTS = 100;

export interface LutoDryRunOptions {
  /** Data de referência ISO; padrão: hoje em America/Sao_Paulo. */
  today?: string;
}

type Row = { line: number; values: Record<string, string> };

/** Marca de início (BOM) que o Excel coloca em CSV UTF-8. */
const BOM = new RegExp(`^${String.fromCharCode(0xfeff)}`);

interface IssueLink {
  column?: string;
  family?: string;
  contract?: string;
}

class Issues {
  readonly list: LutoImportIssue[] = [];

  add(
    file: LutoFileKind,
    line: number,
    severity: LutoIssueSeverity,
    message: string,
    link: IssueLink = {},
  ) {
    const issue: LutoImportIssue = { file, line, severity, message };
    if (link.column) issue.column = link.column;
    if (link.family) issue.family = link.family;
    if (link.contract) issue.contract = link.contract;
    this.list.push(issue);
  }

  /** Erros que valem para o arquivo inteiro e bloqueiam todas as famílias. */
  fileErrors = 0;

  fileError(file: LutoFileKind, line: number, message: string, link: IssueLink = {}) {
    this.fileErrors += 1;
    this.add(file, line, "erro", message, link);
  }
}

/** Lê uma linha e registra erros e alertas com arquivo, linha e coluna. */
class RowReader {
  errors = 0;
  link: IssueLink = {};

  constructor(
    private readonly issues: Issues,
    readonly file: LutoFileKind,
    readonly row: Row,
  ) {}

  get line() {
    return this.row.line;
  }

  text(key: string): string {
    return (this.row.values[key] ?? "").trim();
  }

  error(message: string, column?: string) {
    this.errors += 1;
    this.issues.add(this.file, this.row.line, "erro", message, { ...this.link, column });
  }

  warn(message: string, column?: string) {
    this.issues.add(this.file, this.row.line, "alerta", message, { ...this.link, column });
  }

  required(key: string, label: string): string | undefined {
    const value = this.text(key);
    if (!value) this.error(`${label} é obrigatório.`, key);
    return value || undefined;
  }

  /** Campo convertido; erro quando inválido (ou vazio e obrigatório). */
  field<T>(
    key: string,
    label: string,
    parser: (raw: string) => FieldResult<T>,
    required: boolean,
  ): T | undefined {
    const raw = this.text(key);
    if (!raw) {
      if (required) this.error(`${label} é obrigatório.`, key);
      return undefined;
    }
    const result = parser(raw);
    if (!result.ok) {
      this.error(result.message, key);
      return undefined;
    }
    return result.value;
  }

  /** Campo convertido; só alerta quando inválido (dado de contato, endereço). */
  soft<T>(key: string, parser: (raw: string) => FieldResult<T>): T | undefined {
    const raw = this.text(key);
    if (!raw) return undefined;
    const result = parser(raw);
    if (!result.ok) {
      this.warn(`${result.message} O campo será ignorado.`, key);
      return undefined;
    }
    return result.value;
  }
}

/** Uma linha de titulares.csv, aproveitável ou não. */
interface FamilyEntry {
  /** `undefined` quando a linha veio sem codigo_familia. */
  code?: string;
  line: number;
  name?: string;
  /** CPF válido (já com os zeros da frente). */
  cpf?: string;
}

interface LoadedFile {
  received: boolean;
  /** `null` quando o arquivo não pôde ser lido (aspas abertas, coluna faltando). */
  rows: Row[] | null;
}

/** Lê o CSV, troca apelidos de cabeçalho pelo nome do modelo e confere colunas. */
function loadFile(kind: LutoFileKind, content: string | undefined, issues: Issues): LoadedFile {
  const spec = lutoFileSpecs[kind];
  if (content === undefined || content.replace(BOM, "").trim() === "") {
    if (spec.requiredFile) {
      issues.fileError(kind, 1, `Envie ${spec.fileName}. Sem ele não há famílias para conferir.`);
    }
    return { received: content !== undefined, rows: content === undefined ? null : [] };
  }

  let table;
  try {
    table = parseCsv(content);
  } catch (failure) {
    if (failure instanceof CsvParseError) {
      issues.fileError(kind, failure.line, `Não foi possível ler o arquivo: ${failure.message}`);
      return { received: true, rows: null };
    }
    throw failure;
  }

  const lookup = new Map<string, string>();
  for (const column of spec.columns) {
    lookup.set(column.key, column.key);
    for (const alias of column.aliases ?? []) if (!lookup.has(alias)) lookup.set(alias, column.key);
  }

  const mapping = new Map<string, string>();
  const found = new Set<string>();
  table.headers.forEach((header, index) => {
    if (!header) return;
    const key = lookup.get(header);
    if (!key) {
      issues.add(
        kind,
        1,
        "alerta",
        `Coluna "${table.rawHeaders[index] ?? header}" não faz parte do modelo e será ignorada.`,
        { column: table.rawHeaders[index] ?? header },
      );
      return;
    }
    if (found.has(key)) {
      issues.fileError(
        kind,
        1,
        `A coluna ${key} aparece duas vezes (com nomes diferentes). Deixe só uma.`,
        { column: key },
      );
      return;
    }
    found.add(key);
    mapping.set(header, key);
  });

  const missing = spec.columns.filter((column) => column.required && !found.has(column.key));
  for (const column of missing) {
    issues.fileError(kind, 1, `Falta a coluna obrigatória ${column.key} no cabeçalho.`, {
      column: column.key,
    });
  }
  if (missing.length > 0) return { received: true, rows: null };

  return {
    received: true,
    rows: table.rows.map((row) => {
      const values: Record<string, string> = {};
      for (const [header, key] of mapping) values[key] = row.values[header] ?? "";
      return { line: row.line, values };
    }),
  };
}

function notFuture(reader: RowReader, key: string, value: string | undefined, today: string) {
  if (value && value > today) {
    reader.error(`A data ${formatDateBr(value)} está no futuro.`, key);
    return undefined;
  }
  return value;
}

function cpfField(reader: RowReader, key: string, required: boolean) {
  const cpf = reader.field(key, "CPF", parsePersonCpf, required);
  if (cpf?.padded) {
    reader.warn(
      `CPF com menos de 11 dígitos (o Excel costuma apagar o zero da frente). Foi lido como ${maskIdentifier(cpf.value)}; confira.`,
      key,
    );
  }
  return cpf?.value;
}

const positiveInteger = (label: string, min: number, max: number) => (raw: string) => {
  const result = parseInteger(raw, label);
  if (!result.ok) return result;
  if (result.value < min || result.value > max) {
    return { ok: false as const, message: `${label} precisa estar entre ${min} e ${max}.` };
  }
  return result;
};

const nonNegativeMoney = (raw: string): FieldResult<number> => {
  const result = parseMoneyCents(raw);
  if (result.ok && result.value < 0) return { ok: false, message: "Valor negativo não é aceito." };
  return result;
};

export function runLutoDryRun(files: LutoFiles, options: LutoDryRunOptions = {}): LutoDryRunReport {
  return analyzeLutoFiles(files, options).report;
}

/**
 * Simulação e, junto, os dados lidos das planilhas (para a gravação). O
 * relatório continua sem CPF aberto; os dados lidos têm CPF e só vão para a
 * função luto-import (ver api.ts).
 */
export function analyzeLutoFiles(
  files: LutoFiles,
  options: LutoDryRunOptions = {},
): { report: LutoDryRunReport; portfolio: LutoParsedPortfolio } {
  const today = options.today ?? todayInSaoPaulo();
  const issues = new Issues();
  const loaded = Object.fromEntries(
    lutoFileKinds.map((kind) => [kind, loadFile(kind, files[kind], issues)] as const),
  ) as Record<LutoFileKind, LoadedFile>;
  const rowCount = (kind: LutoFileKind) => loaded[kind].rows?.length ?? 0;
  const reader = (kind: LutoFileKind, row: Row) => new RowReader(issues, kind, row);

  // Vendedores ---------------------------------------------------------------
  const sellers = new Map<string, LutoSeller>();
  const sellerCpfs = new Map<string, number>();
  for (const row of loaded.vendedores.rows ?? []) {
    const r = reader("vendedores", row);
    const code = r.required("codigo_vendedor", "Código do vendedor");
    const name = r.required("nome", "Nome do vendedor");
    const cpf = cpfField(r, "cpf", false);
    r.soft("telefone", parsePhone);
    r.soft("email", parseEmail);
    const active = r.field("situacao", "Situação", parseSellerStatus, false) ?? true;
    if (code && sellers.has(code)) {
      r.error(
        `Código de vendedor ${code} repetido (já usado na linha ${sellers.get(code)?.line}).`,
        "codigo_vendedor",
      );
    }
    if (cpf) {
      const previous = sellerCpfs.get(cpf);
      if (previous) r.error(`CPF repetido: já usado na linha ${previous}.`, "cpf");
      else sellerCpfs.set(cpf, row.line);
    }
    if (code && name && !sellers.has(code))
      sellers.set(code, { code, name, active, line: row.line });
  }

  // Planos -------------------------------------------------------------------
  const plans = new Map<string, LutoPlan>();
  for (const row of loaded.planos.rows ?? []) {
    const r = reader("planos", row);
    const code = r.required("codigo_plano", "Código do plano");
    const name = r.required("nome_plano", "Nome do plano");
    const monthlyCents = r.field("valor_mensal", "Valor mensal", nonNegativeMoney, true);
    const adhesionCents = r.field("valor_adesao", "Valor da adesão", nonNegativeMoney, false);
    const adhesionInstallments = r.field(
      "parcelas_adesao",
      "Parcelas da adesão",
      positiveInteger("Parcelas da adesão", 1, 60),
      false,
    );
    const maxDependents = r.field(
      "max_dependentes",
      "Limite de dependentes",
      positiveInteger("Limite de dependentes", 0, 99),
      false,
    );
    const graceDays = r.field(
      "carencia_dias",
      "Carência",
      positiveInteger("Carência em dias", 0, 3650),
      false,
    );
    const includesTelemedicine = r.field(
      "inclui_telemedicina",
      "Inclui telemedicina",
      parseYesNo,
      false,
    );
    if (monthlyCents === 0) {
      r.warn("Valor mensal zerado. Confira o preço do plano.", "valor_mensal");
    }
    if (code && plans.has(code)) {
      r.error(
        `Código de plano ${code} repetido (já usado na linha ${plans.get(code)?.line}).`,
        "codigo_plano",
      );
      continue;
    }
    if (code && name && monthlyCents !== undefined) {
      plans.set(code, {
        code,
        name,
        monthlyCents,
        adhesionCents,
        adhesionInstallments,
        maxDependents,
        graceDays,
        includesTelemedicine,
        line: row.line,
      });
    }
  }

  // Titulares ----------------------------------------------------------------
  const holders = new Map<string, LutoHolder>();
  const holderCpfs = new Map<string, { family: string; line: number }>();
  const familyLines = new Map<string, number>();
  // Toda linha de titulares.csv vira uma família na prévia, mesmo com o
  // titular inválido, para a contagem "prontas X de Y" bater com a planilha.
  const familyEntries: FamilyEntry[] = [];
  for (const row of loaded.titulares.rows ?? []) {
    const r = reader("titulares", row);
    const familyCode = r.required("codigo_familia", "Código da família");
    if (familyCode) r.link = { family: familyCode };
    const name = r.required("nome", "Nome do titular");
    const cpf = cpfField(r, "cpf", true);
    const birthDate = notFuture(
      r,
      "data_nascimento",
      r.field("data_nascimento", "Data de nascimento", parseDateBr, false),
      today,
    );
    if (!r.text("data_nascimento")) {
      r.warn("Data de nascimento em branco. Ela é recomendada para o plano.", "data_nascimento");
    } else if (birthDate && ageAt(birthDate, today) < 18) {
      r.warn("Titular com menos de 18 anos. Confira a data de nascimento.", "data_nascimento");
    }
    const phone = r.soft("telefone", parsePhone);
    const email = r.soft("email", parseEmail);
    const postalCode = r.soft("cep", parseCep);
    const state = r.soft("uf", parseUf);
    const street = r.text("endereco");
    const city = r.text("cidade");
    const address =
      street && city && state
        ? {
            postalCode,
            street,
            number: r.text("numero") || undefined,
            complement: r.text("complemento") || undefined,
            neighborhood: r.text("bairro") || undefined,
            city,
            state,
          }
        : undefined;

    if (familyCode && familyLines.has(familyCode)) {
      r.error(
        `Código de família ${familyCode} repetido (já usado na linha ${familyLines.get(familyCode)}). Cada família tem uma linha só.`,
        "codigo_familia",
      );
      continue;
    }
    if (familyCode) familyLines.set(familyCode, row.line);
    familyEntries.push({ code: familyCode, line: row.line, name, cpf });
    if (cpf) {
      const previous = holderCpfs.get(cpf);
      if (previous) {
        r.error(
          `CPF repetido: já é titular da família ${previous.family} (linha ${previous.line}).`,
          "cpf",
        );
      } else if (familyCode) {
        holderCpfs.set(cpf, { family: familyCode, line: row.line });
      }
    }
    if (familyCode && name && cpf) {
      holders.set(familyCode, {
        familyCode,
        name,
        cpf,
        birthDate,
        phone,
        email,
        address,
        line: row.line,
      });
    }
  }

  const holdersUsable = loaded.titulares.rows !== null;

  // Dependentes --------------------------------------------------------------
  const dependentsByFamily = new Map<string, LutoDependent[]>();
  const dependentCpfs = new Map<string, { family: string; line: number }>();
  for (const row of loaded.dependentes.rows ?? []) {
    const r = reader("dependentes", row);
    const familyCode = r.required("codigo_familia", "Código da família");
    if (familyCode) r.link = { family: familyCode };
    const name = r.required("nome", "Nome do dependente");
    const cpf = cpfField(r, "cpf", false);
    const birthDate = notFuture(
      r,
      "data_nascimento",
      r.field("data_nascimento", "Data de nascimento", parseDateBr, true),
      today,
    );
    const relationshipRaw = r.required("parentesco", "Parentesco");
    const funeralCovered =
      r.field("cobertura_funeral", "Cobertura funeral", parseYesNo, false) ?? true;
    const telemedicineCovered = r.field(
      "cobertura_telemedicina",
      "Cobertura de telemedicina",
      parseYesNo,
      false,
    );
    const includedAt = notFuture(
      r,
      "data_inclusao",
      r.field("data_inclusao", "Data de inclusão", parseDateBr, false),
      today,
    );

    let relationship = relationshipRaw;
    if (relationshipRaw) {
      const known = normalizeRelationship(relationshipRaw);
      if (known) relationship = known;
      else {
        r.warn(
          `Parentesco "${relationshipRaw}" fora da lista do modelo. Confira se este dependente é aceito no plano.`,
          "parentesco",
        );
      }
    }

    if (familyCode && holdersUsable && !familyLines.has(familyCode)) {
      r.error(`A família ${familyCode} não está em titulares.csv.`, "codigo_familia");
    }

    const holder = familyCode ? holders.get(familyCode) : undefined;
    const sameFamily = familyCode ? (dependentsByFamily.get(familyCode) ?? []) : [];
    if (cpf) {
      if (holder?.cpf === cpf) {
        r.error("O CPF do dependente é o mesmo do titular da família.", "cpf");
      }
      const previous = dependentCpfs.get(cpf);
      if (previous && previous.family === familyCode) {
        r.error(`Dependente repetido: mesmo CPF da linha ${previous.line}.`, "cpf");
      } else if (previous) {
        r.warn(
          `Este CPF também é dependente da família ${previous.family} (linha ${previous.line}). Confira se a pessoa está em dois planos.`,
          "cpf",
        );
      } else if (familyCode) {
        dependentCpfs.set(cpf, { family: familyCode, line: row.line });
      }
      const asHolder = holderCpfs.get(cpf);
      if (asHolder && asHolder.family !== familyCode) {
        r.warn(
          `Este CPF é titular da família ${asHolder.family}. Confira se a pessoa está em dois planos.`,
          "cpf",
        );
      }
    } else if (name && birthDate) {
      const twin = sameFamily.find(
        (item) => item.name.toLowerCase() === name.toLowerCase() && item.birthDate === birthDate,
      );
      if (twin) {
        r.error(`Dependente repetido: mesmo nome e nascimento da linha ${twin.line}.`, "nome");
      }
    }
    if (!cpf && telemedicineCovered === true) {
      r.warn("Dependente com telemedicina e sem CPF. A telemedicina costuma exigir CPF.", "cpf");
    }

    if (familyCode && name && birthDate && relationship && r.errors === 0) {
      sameFamily.push({
        familyCode,
        name,
        cpf,
        birthDate,
        relationship,
        funeralCovered,
        telemedicineCovered,
        includedAt,
        line: row.line,
      });
      dependentsByFamily.set(familyCode, sameFamily);
    }
  }

  // Contratos ----------------------------------------------------------------
  const contracts = new Map<string, LutoContract>();
  const contractLines = new Map<string, number>();
  const contractFamilies = new Map<string, string>();
  const plansUsable = loaded.planos.rows !== null && loaded.planos.received;
  const sellersUsable = loaded.vendedores.rows !== null && loaded.vendedores.received;
  if (rowCount("contratos") > 0 && !loaded.planos.received) {
    issues.fileError(
      "planos",
      1,
      "Envie planos.csv: sem ele não dá para conferir o codigo_plano dos contratos.",
    );
  }
  let missingSellerFileWarned = false;
  for (const row of loaded.contratos.rows ?? []) {
    const r = reader("contratos", row);
    const number = r.required("numero_contrato", "Número do contrato");
    const familyCode = r.required("codigo_familia", "Código da família");
    r.link = { family: familyCode, contract: number };
    const planCode = r.required("codigo_plano", "Código do plano");
    const adhesionDate = notFuture(
      r,
      "data_adesao",
      r.field("data_adesao", "Data de adesão", parseDateBr, true),
      today,
    );
    const dueDay = r.field(
      "dia_vencimento",
      "Dia de vencimento",
      positiveInteger("Dia de vencimento", 1, 31),
      true,
    );
    const status = r.field("situacao", "Situação", parseContractStatus, true);
    const cancellationDate = r.field(
      "data_cancelamento",
      "Data de cancelamento",
      parseDateBr,
      false,
    );
    const sellerCode = r.text("codigo_vendedor") || undefined;
    const monthlyCents = r.field("valor_mensal", "Valor mensal", nonNegativeMoney, false);
    const paymentMethod = r.soft("forma_pagamento", parsePaymentMethod);
    const lateFee = r.field("multa_atraso", "Multa por atraso", parsePercentBasisPoints, false);
    const lateInterest = r.field(
      "juros_mora_mensal",
      "Juros de mora",
      parsePercentBasisPoints,
      false,
    );

    if (number && contractLines.has(number)) {
      r.error(
        `Número de contrato ${number} repetido (já usado na linha ${contractLines.get(number)}).`,
        "numero_contrato",
      );
      continue;
    }
    if (number) contractLines.set(number, row.line);
    // Só depois de conferir a repetição: um número repetido em outra família
    // não pode ligar as mensalidades à família errada.
    if (number && familyCode) contractFamilies.set(number, familyCode);

    if (familyCode && holdersUsable && !familyLines.has(familyCode)) {
      r.error(`A família ${familyCode} não está em titulares.csv.`, "codigo_familia");
    }
    const plan = planCode ? plans.get(planCode) : undefined;
    if (planCode && plansUsable && !plan) {
      r.error(`O plano ${planCode} não está em planos.csv.`, "codigo_plano");
    }
    if (sellerCode) {
      if (sellersUsable && !sellers.has(sellerCode)) {
        r.error(`O vendedor ${sellerCode} não está em vendedores.csv.`, "codigo_vendedor");
      } else if (!loaded.vendedores.received && !missingSellerFileWarned) {
        missingSellerFileWarned = true;
        issues.add(
          "vendedores",
          1,
          "alerta",
          "Os contratos citam vendedores, mas vendedores.csv não foi enviado. Os vendedores não foram conferidos.",
        );
      }
    }
    if (status === "CANCELADO" && !cancellationDate && !r.text("data_cancelamento")) {
      r.error("Contrato cancelado precisa da data de cancelamento.", "data_cancelamento");
    }
    if (status && status !== "CANCELADO" && cancellationDate) {
      r.warn(
        "Data de cancelamento preenchida, mas o contrato não está cancelado. A data será ignorada.",
        "data_cancelamento",
      );
    }
    if (cancellationDate && adhesionDate && cancellationDate < adhesionDate) {
      r.error("A data de cancelamento é anterior à data de adesão.", "data_cancelamento");
    }
    if (lateFee !== undefined && lateFee > LATE_FEE_LEGAL_CAP_BASIS_POINTS) {
      r.error(
        "Multa por atraso acima de 2%. O Código de Defesa do Consumidor limita a multa a 2%.",
        "multa_atraso",
      );
    }
    if (lateInterest !== undefined && lateInterest > LATE_INTEREST_SUGGESTED_BASIS_POINTS) {
      r.warn(
        "Juros de mora acima de 1% ao mês. Confira com o jurídico antes de usar.",
        "juros_mora_mensal",
      );
    }
    if (dueDay !== undefined && dueDay > 28) {
      r.warn(
        `Dia de vencimento ${dueDay}: nos meses mais curtos o vencimento cai no último dia do mês.`,
        "dia_vencimento",
      );
    }

    if (r.errors === 0 && number && familyCode && planCode && adhesionDate && dueDay && status) {
      contracts.set(number, {
        number,
        familyCode,
        planCode,
        adhesionDate,
        dueDay,
        status,
        cancellationDate: status === "CANCELADO" ? cancellationDate : undefined,
        sellerCode,
        monthlyCents,
        paymentMethod,
        lateFeeBasisPoints: lateFee,
        lateInterestMonthlyBasisPoints: lateInterest,
        line: row.line,
      });
    }
  }

  // Regras por família que dependem de contrato + dependentes.
  const contractsByFamily = new Map<string, LutoContract[]>();
  for (const contract of contracts.values()) {
    const list = contractsByFamily.get(contract.familyCode) ?? [];
    list.push(contract);
    contractsByFamily.set(contract.familyCode, list);
  }
  for (const [familyCode, list] of contractsByFamily) {
    const current = list.filter((contract) => contract.status !== "CANCELADO");
    if (current.length > 1) {
      for (const contract of current.slice(1)) {
        issues.add(
          "contratos",
          contract.line,
          "alerta",
          `A família ${familyCode} tem mais de um contrato ativo ou suspenso (${current
            .map((item) => item.number)
            .join(", ")}).`,
          { family: familyCode, contract: contract.number, column: "codigo_familia" },
        );
      }
    }
    const dependents = dependentsByFamily.get(familyCode) ?? [];
    for (const contract of current) {
      const plan = plans.get(contract.planCode);
      if (plan?.maxDependents !== undefined && dependents.length > plan.maxDependents) {
        issues.add(
          "contratos",
          contract.line,
          "alerta",
          `A família tem ${dependents.length} dependentes e o plano ${plan.code} aceita até ${plan.maxDependents}.`,
          { family: familyCode, contract: contract.number, column: "codigo_plano" },
        );
      }
      if (plan?.includesTelemedicine === false) {
        for (const dependent of dependents.filter((item) => item.telemedicineCovered === true)) {
          issues.add(
            "dependentes",
            dependent.line,
            "alerta",
            `Telemedicina marcada como SIM, mas o plano ${plan.code} não inclui telemedicina.`,
            { family: familyCode, column: "cobertura_telemedicina" },
          );
        }
      }
    }
  }
  if (loaded.contratos.received && loaded.contratos.rows !== null) {
    const familiesWithContract = new Set(contractFamilies.values());
    for (const [familyCode, line] of familyLines) {
      if (!familiesWithContract.has(familyCode)) {
        issues.add("titulares", line, "alerta", "Família sem contrato em contratos.csv.", {
          family: familyCode,
          column: "codigo_familia",
        });
      }
    }
  }

  // Mensalidades -------------------------------------------------------------
  const installmentsByContract = new Map<string, LutoInstallment[]>();
  const installmentKeys = new Map<string, number>();
  const contractsUsable = loaded.contratos.rows !== null && loaded.contratos.received;
  if (rowCount("mensalidades") > 0 && !loaded.contratos.received) {
    issues.fileError(
      "contratos",
      1,
      "Envie contratos.csv: sem ele não dá para ligar as mensalidades aos contratos.",
    );
  }
  for (const row of loaded.mensalidades.rows ?? []) {
    const r = reader("mensalidades", row);
    const number = r.required("numero_contrato", "Número do contrato");
    const familyCode = number ? contractFamilies.get(number) : undefined;
    r.link = { family: familyCode, contract: number };
    const dueDate = r.field("vencimento", "Vencimento", parseDateBr, true);
    const competence =
      r.field("competencia", "Competência", parseCompetence, false) ?? dueDate?.slice(0, 7);
    const amountCents = r.field("valor", "Valor", nonNegativeMoney, true);
    const paidCents = r.field("valor_pago", "Valor pago", nonNegativeMoney, false) ?? 0;
    const paidAt = notFuture(
      r,
      "data_pagamento",
      r.field("data_pagamento", "Data de pagamento", parseDateBr, false),
      today,
    );
    const installmentPaymentMethod = r.soft("forma_pagamento", parsePaymentMethod);

    if (number && contractsUsable && !contractLines.has(number)) {
      r.error(`O contrato ${number} não está em contratos.csv.`, "numero_contrato");
    }
    if (amountCents === 0) r.warn("Mensalidade com valor zerado.", "valor");
    if (paidCents > 0 && !paidAt && !r.text("data_pagamento")) {
      r.error("Mensalidade com valor pago precisa da data de pagamento.", "data_pagamento");
    }
    if (paidCents === 0 && paidAt) {
      r.warn(
        "Data de pagamento sem valor pago. A mensalidade foi considerada em aberto.",
        "valor_pago",
      );
    }
    if (amountCents !== undefined && paidCents > amountCents) {
      r.warn(
        `Valor pago (${formatCents(paidCents)}) maior que o valor da mensalidade (${formatCents(amountCents)}).`,
        "valor_pago",
      );
    }
    if (amountCents !== undefined && paidCents > 0 && paidCents < amountCents) {
      r.warn(`Pagamento parcial: faltam ${formatCents(amountCents - paidCents)}.`, "valor_pago");
    }
    if (number && competence) {
      const key = `${number}|${competence}`;
      const previous = installmentKeys.get(key);
      if (previous) {
        r.error(
          `Mensalidade repetida: o contrato ${number} já tem a competência ${formatCompetence(competence)} na linha ${previous}.`,
          r.text("competencia") ? "competencia" : "vencimento",
        );
      } else {
        installmentKeys.set(key, row.line);
      }
    }

    const contract = number ? contracts.get(number) : undefined;
    if (contract && dueDate) {
      if (dueDate < contract.adhesionDate) {
        r.warn("Vencimento anterior à data de adesão do contrato.", "vencimento");
      }
      const expected = contract.monthlyCents ?? plans.get(contract.planCode)?.monthlyCents;
      if (expected !== undefined && amountCents !== undefined && amountCents !== expected) {
        r.warn(
          `Valor ${formatCents(amountCents)} diferente da mensalidade do contrato (${formatCents(expected)}).`,
          "valor",
        );
      }
      if (
        contract.status === "CANCELADO" &&
        contract.cancellationDate &&
        dueDate > contract.cancellationDate &&
        paidCents < (amountCents ?? 0)
      ) {
        r.warn(
          "Mensalidade em aberto depois do cancelamento do contrato. Ela não será cobrada.",
          "vencimento",
        );
      }
    }

    if (r.errors === 0 && number && dueDate && competence && amountCents !== undefined) {
      const status =
        paidCents >= amountCents
          ? "PAGA"
          : paidCents > 0
            ? "PARCIAL"
            : dueDate < today
              ? "VENCIDA"
              : "EM_ABERTO";
      const list = installmentsByContract.get(number) ?? [];
      list.push({
        contractNumber: number,
        competence,
        dueDate,
        amountCents,
        paidCents: Math.min(paidCents, amountCents),
        paidAt: paidCents > 0 ? paidAt : undefined,
        paymentMethod: installmentPaymentMethod,
        status,
        line: row.line,
      });
      installmentsByContract.set(number, list);
    }
  }

  // Prévia por família -------------------------------------------------------
  const errorsByFamily = new Map<string, number>();
  const warningsByFamily = new Map<string, number>();
  for (const issue of issues.list) {
    if (!issue.family) continue;
    const target = issue.severity === "erro" ? errorsByFamily : warningsByFamily;
    target.set(issue.family, (target.get(issue.family) ?? 0) + 1);
  }

  const rowIssues = (line: number, severity: LutoIssueSeverity) =>
    issues.list.filter(
      (issue) =>
        issue.file === "titulares" &&
        issue.line === line &&
        issue.severity === severity &&
        !issue.family,
    ).length;

  const families: LutoFamilyPreview[] = familyEntries.map((entry) => {
    const holder = entry.code ? holders.get(entry.code) : undefined;
    const familyKey = entry.code ?? "";
    const dependents = dependentsByFamily.get(familyKey) ?? [];
    const familyContracts = contractsByFamily.get(familyKey) ?? [];
    const contractPreviews: LutoContractPreview[] = familyContracts.map((contract) => {
      const plan = plans.get(contract.planCode);
      return {
        number: contract.number,
        planName: plan?.name ?? contract.planCode,
        status: contract.status,
        monthlyCents: contract.monthlyCents ?? plan?.monthlyCents,
        sellerName: contract.sellerCode
          ? (sellers.get(contract.sellerCode)?.name ?? contract.sellerCode)
          : undefined,
      };
    });
    const active = familyContracts.filter((contract) => contract.status === "ATIVO");
    const telemedicinePlan = active.find(
      (contract) => plans.get(contract.planCode)?.includesTelemedicine === true,
    );
    const telemedicineLives = telemedicinePlan
      ? 1 + dependents.filter((item) => item.telemedicineCovered !== false).length
      : 0;

    let paid = 0;
    let open = 0;
    let overdue = 0;
    let openCents = 0;
    let overdueCents = 0;
    for (const contract of familyContracts) {
      for (const installment of installmentsByContract.get(contract.number) ?? []) {
        if (installment.status === "PAGA") {
          paid += 1;
          continue;
        }
        const remaining = installment.amountCents - installment.paidCents;
        if (
          contract.status === "CANCELADO" &&
          contract.cancellationDate &&
          installment.dueDate > contract.cancellationDate
        ) {
          continue;
        }
        openCents += remaining;
        if (installment.dueDate < today) {
          overdue += 1;
          overdueCents += remaining;
        } else {
          open += 1;
        }
      }
    }

    // Linha sem codigo_familia: os erros dela não têm família ligada.
    const errors = entry.code
      ? (errorsByFamily.get(entry.code) ?? 0)
      : rowIssues(entry.line, "erro");
    const warnings = entry.code
      ? (warningsByFamily.get(entry.code) ?? 0)
      : rowIssues(entry.line, "alerta");
    return {
      code: entry.code ?? `Sem código (linha ${entry.line})`,
      holderName: entry.name ?? "Nome em branco",
      holderCpfMasked: entry.cpf ? maskIdentifier(entry.cpf) : "CPF com erro",
      holderOk: holder !== undefined,
      dependents: dependents.length,
      lives: 1 + dependents.length,
      telemedicineLives,
      contracts: contractPreviews,
      paidInstallments: paid,
      openInstallments: open,
      overdueInstallments: overdue,
      openCents,
      overdueCents,
      errors,
      warnings,
      ready: holder !== undefined && errors === 0 && issues.fileErrors === 0,
    };
  });

  // Resumo -------------------------------------------------------------------
  const errorRows = new Map<LutoFileKind, Set<number>>();
  for (const issue of issues.list) {
    if (issue.severity !== "erro" || issue.line <= 1) continue;
    const set = errorRows.get(issue.file) ?? new Set<number>();
    set.add(issue.line);
    errorRows.set(issue.file, set);
  }
  const summaries = Object.fromEntries(
    lutoFileKinds.map((kind) => {
      const summary: LutoFileSummary = {
        received: loaded[kind].received,
        rows: rowCount(kind),
        rowsWithErrors: errorRows.get(kind)?.size ?? 0,
      };
      return [kind, summary] as const;
    }),
  ) as Record<LutoFileKind, LutoFileSummary>;

  const errorCount = issues.list.filter((issue) => issue.severity === "erro").length;
  const report: LutoDryRunReport = {
    today,
    files: summaries,
    issues: issues.list,
    errorCount,
    warningCount: issues.list.length - errorCount,
    fileErrorCount: issues.fileErrors,
    families,
    totals: {
      families: families.length,
      readyFamilies: families.filter((family) => family.ready).length,
      lives: families.reduce((sum, family) => sum + family.lives, 0),
      telemedicineLives: families.reduce((sum, family) => sum + family.telemedicineLives, 0),
      activeContracts: [...contracts.values()].filter((contract) => contract.status === "ATIVO")
        .length,
      openCents: families.reduce((sum, family) => sum + family.openCents, 0),
      overdueCents: families.reduce((sum, family) => sum + family.overdueCents, 0),
    },
  };
  return {
    report,
    portfolio: {
      holders,
      dependentsByFamily,
      plans,
      contractsByFamily,
      installmentsByContract,
      sellers,
    },
  };
}

/** Relatório de erros em CSV (ponto e vírgula), para devolver a quem preencheu. */
export function issuesToCsv(issues: LutoImportIssue[]): string {
  const escape = (value: string | number | undefined) => {
    // Evita que o Excel trate o texto como fórmula (=, +, -, @).
    const raw = String(value ?? "");
    const text = /^[=+@-]/.test(raw) ? `'${raw}` : raw;
    return /[;"\n\r]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
  };
  const header = "tipo;arquivo;linha;coluna;familia;contrato;mensagem";
  const lines = issues.map((issue) =>
    [
      issue.severity === "erro" ? "ERRO" : "ALERTA",
      lutoFileSpecs[issue.file].fileName,
      issue.line,
      issue.column,
      issue.family,
      issue.contract,
      issue.message,
    ]
      .map(escape)
      .join(";"),
  );
  return [header, ...lines].join("\r\n");
}
