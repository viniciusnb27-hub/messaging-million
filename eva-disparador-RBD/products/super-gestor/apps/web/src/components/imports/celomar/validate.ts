import { buildInstallmentSchedule } from "@yatta/domain";
import { CsvParseError, parseCsv, type CsvTable } from "./csv";
import {
  addDaysIso,
  formatCents,
  formatDateBr,
  parseChassis,
  parseDate,
  parseDocument,
  parseEmail,
  parseInteger,
  parseMoneyCents,
  parsePercentBasisPoints,
  parsePhone,
  parsePlate,
  parseRenavam,
  todayInSaoPaulo,
  type FieldResult,
} from "./parsers";
import { celomarFileSpecs } from "./spec";
import {
  celomarFileKinds,
  type AgreementSituation,
  type CelomarAgreementBundle,
  type CelomarAgreementPreview,
  type CelomarChargeTerms,
  type CelomarDryRunReport,
  type CelomarFileKind,
  type CelomarFiles,
  type CelomarFileSummary,
  type CelomarInstallment,
  type CelomarParty,
  type CelomarVehicle,
  type ImportIssue,
  type IssueSeverity,
} from "./types";

/** Limites iguais aos de app.resolve_charge_terms (migration 202610170003). */
export const CHARGE_TERM_LIMITS = {
  financingMonthlyRateBasisPoints: 2000,
  lateFeeBasisPoints: 10000,
  lateInterestMonthlyBasisPoints: 2000,
  graceDays: 90,
} as const;

export const MAX_INSTALLMENTS = 480;

/** Diferença aceita como arredondamento: 1 centavo por parcela. */
export function roundingToleranceCents(installmentCount: number): number {
  return Math.max(1, installmentCount);
}

export interface DryRunOptions {
  /** Data de referência ISO; padrão: hoje em America/Sao_Paulo. */
  today?: string;
}

type Row = { line: number; values: Record<string, string> };

class IssueCollector {
  readonly issues: ImportIssue[] = [];
  private readonly errorLines = new Set<string>();

  add(
    file: CelomarFileKind,
    line: number,
    severity: IssueSeverity,
    message: string,
    extra: { column?: string; contract?: string } = {},
  ) {
    this.issues.push({ file, line, severity, message, ...extra });
    if (severity === "erro") this.errorLines.add(`${file}:${line}`);
  }

  rowsWithErrors(file: CelomarFileKind): number {
    let count = 0;
    for (const key of this.errorLines) {
      const [kind, line] = key.split(":");
      if (kind === file && line !== "1") count += 1;
    }
    return count;
  }
}

/** Contexto de uma linha: lê colunas e registra erros com arquivo e linha. */
class RowReader {
  errors = 0;

  constructor(
    private readonly collector: IssueCollector,
    readonly file: CelomarFileKind,
    readonly row: Row,
    private readonly contract?: string,
  ) {}

  get line() {
    return this.row.line;
  }

  text(key: string): string {
    return (this.row.values[key] ?? "").trim();
  }

  error(message: string, column?: string) {
    this.errors += 1;
    this.collector.add(this.file, this.row.line, "erro", message, {
      column,
      contract: this.contract,
    });
  }

  warn(message: string, column?: string) {
    this.collector.add(this.file, this.row.line, "alerta", message, {
      column,
      contract: this.contract,
    });
  }

  required(key: string, label: string): string | undefined {
    const value = this.text(key);
    if (!value) {
      this.error(`${label} é obrigatório.`, key);
      return undefined;
    }
    return value;
  }

  field<T>(key: string, label: string, parser: (raw: string) => FieldResult<T>, required: boolean) {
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
}

function normalizeCode(value: string): string {
  return value.trim().toUpperCase();
}

interface ParsedTable {
  rows: Row[];
}

function loadTable(
  kind: CelomarFileKind,
  content: string | undefined,
  collector: IssueCollector,
): ParsedTable | undefined {
  if (content === undefined) return undefined;
  const spec = celomarFileSpecs[kind];
  let table: CsvTable;
  try {
    table = parseCsv(content);
  } catch (error) {
    const line = error instanceof CsvParseError ? error.line : 1;
    const message = error instanceof Error ? error.message : "Arquivo ilegível.";
    collector.add(kind, line, "erro", `${spec.fileName}: ${message}`);
    return { rows: [] };
  }

  const resolved = new Map<string, string>();
  const used = new Set<string>();
  for (const column of spec.columns) {
    const header = [column.key, ...(column.aliases ?? [])].find((name) =>
      table.headers.includes(name),
    );
    if (header) {
      resolved.set(column.key, header);
      used.add(header);
    }
  }

  const missing = spec.columns.filter((column) => column.required && !resolved.has(column.key));
  if (missing.length > 0) {
    collector.add(
      kind,
      1,
      "erro",
      `${spec.fileName}: faltam as colunas obrigatórias ${missing.map((column) => column.key).join(", ")}. Use o cabeçalho do modelo.`,
    );
    return { rows: [] };
  }

  table.headers.forEach((header, index) => {
    if (header && !used.has(header)) {
      collector.add(
        kind,
        1,
        "alerta",
        `${spec.fileName}: coluna "${table.rawHeaders[index]}" não faz parte do modelo e será ignorada.`,
      );
    }
  });

  if (table.rows.length === 0) {
    collector.add(kind, 1, "alerta", `${spec.fileName}: arquivo sem linhas de dados.`);
  }

  return {
    rows: table.rows.map((row) => ({
      line: row.line,
      values: Object.fromEntries(
        [...resolved.entries()].map(([key, header]) => [key, row.values[header] ?? ""] as const),
      ),
    })),
  };
}

interface PartyRecord {
  line: number;
  party?: CelomarParty;
  hasError: boolean;
  referenced: boolean;
}

interface VehicleRecord {
  line: number;
  vehicle?: CelomarVehicle;
  hasError: boolean;
  usedBy?: string;
}

interface InstallmentRecord {
  line: number;
  sequence?: number;
  dueDate?: string;
  amountCents?: number;
  paidAmountCents: number;
  paidAt?: string;
  hasError: boolean;
}

function parseClients(table: ParsedTable | undefined, collector: IssueCollector) {
  const clients = new Map<string, PartyRecord>();
  const documents = new Map<string, string>();
  for (const row of table?.rows ?? []) {
    const reader = new RowReader(collector, "clientes", row);
    const rawCode = reader.required("codigo_cliente", "codigo_cliente");
    const code = rawCode ? normalizeCode(rawCode) : undefined;
    const name = reader.required("nome", "nome");
    if (name && name.length < 3) reader.error("nome precisa ter ao menos 3 caracteres.", "nome");
    const document = reader.field("cpf_cnpj", "cpf_cnpj", parseDocument, true);
    const phone = reader.field("telefone", "telefone", parsePhone, false);
    const email = reader.field("email", "email", parseEmail, false);
    if (!reader.text("telefone") && !reader.text("email")) {
      reader.warn("Sem telefone e sem e-mail: a régua de cobrança não terá como avisar o cliente.");
    }

    if (code && clients.has(code)) {
      reader.error(
        `codigo_cliente ${code} repetido (já aparece na linha ${clients.get(code)?.line}).`,
        "codigo_cliente",
      );
      continue;
    }
    if (document) {
      const key = `${document.type}:${document.value}`;
      const other = documents.get(key);
      if (other) {
        reader.error(`${document.type} repetido: já usado pelo cliente ${other}.`, "cpf_cnpj");
      } else if (code) {
        documents.set(key, code);
      }
    }
    if (!code) continue;

    clients.set(code, {
      line: row.line,
      hasError: reader.errors > 0,
      referenced: false,
      party:
        reader.errors > 0 || !name || !document
          ? undefined
          : {
              code,
              name,
              documentType: document.type,
              document: document.value,
              ...(phone ? { phone } : {}),
              ...(email ? { email } : {}),
            },
    });
  }
  return clients;
}

function parseVehicles(table: ParsedTable | undefined, collector: IssueCollector, today: string) {
  const vehicles = new Map<string, VehicleRecord>();
  const unique = {
    placa: new Map<string, string>(),
    renavam: new Map<string, string>(),
    chassi: new Map<string, string>(),
  };
  const maxYear = Number(today.slice(0, 4)) + 1;

  for (const row of table?.rows ?? []) {
    const reader = new RowReader(collector, "veiculos", row);
    const rawCode = reader.required("codigo_veiculo", "codigo_veiculo");
    const code = rawCode ? normalizeCode(rawCode) : undefined;
    const plate = reader.field("placa", "placa", parsePlate, true);
    const renavam = reader.field("renavam", "renavam", parseRenavam, false);
    const chassis = reader.field("chassi", "chassi", parseChassis, false);
    const make = reader.required("marca", "marca");
    const model = reader.required("modelo", "modelo");
    const year = (key: string) => {
      const value = reader.field(key, key, (raw) => parseInteger(raw, key), true);
      if (value !== undefined && (value < 1950 || value > maxYear)) {
        reader.error(`${key} fora do intervalo 1950 a ${maxYear}.`, key);
        return undefined;
      }
      return value;
    };
    const manufactureYear = year("ano_fabricacao");
    const modelYear = year("ano_modelo");
    if (
      manufactureYear !== undefined &&
      modelYear !== undefined &&
      (modelYear < manufactureYear || modelYear > manufactureYear + 1)
    ) {
      reader.warn("ano_modelo costuma ser igual ou um ano depois de ano_fabricacao.", "ano_modelo");
    }
    const mileage = reader.field(
      "quilometragem",
      "quilometragem",
      (raw) => parseInteger(raw, "quilometragem"),
      false,
    );
    const acquisitionCostCents = reader.field(
      "valor_compra",
      "valor_compra",
      parseMoneyCents,
      false,
    );
    if (acquisitionCostCents !== undefined && acquisitionCostCents < 0) {
      reader.error("valor_compra não pode ser negativo.", "valor_compra");
    }
    const acquisitionDate = reader.field("data_compra", "data_compra", parseDate, false);
    if (acquisitionDate && acquisitionDate > today) {
      reader.error("data_compra não pode ser futura.", "data_compra");
    }

    if (code && vehicles.has(code)) {
      reader.error(
        `codigo_veiculo ${code} repetido (já aparece na linha ${vehicles.get(code)?.line}).`,
        "codigo_veiculo",
      );
      continue;
    }
    for (const [column, value] of [
      ["placa", plate],
      ["renavam", renavam],
      ["chassi", chassis],
    ] as const) {
      if (!value) continue;
      const other = unique[column].get(value);
      if (other) reader.error(`${column} repetido: já usado pelo veículo ${other}.`, column);
      else if (code) unique[column].set(value, code);
    }
    if (!code) continue;

    const valid =
      reader.errors === 0 &&
      plate &&
      make &&
      model &&
      manufactureYear !== undefined &&
      modelYear !== undefined;
    vehicles.set(code, {
      line: row.line,
      hasError: reader.errors > 0,
      vehicle: valid
        ? {
            code,
            plate,
            make,
            model,
            manufactureYear,
            modelYear,
            mileage: mileage ?? 0,
            ...(renavam ? { renavam } : {}),
            ...(chassis ? { chassis } : {}),
            ...(reader.text("versao") ? { trim: reader.text("versao") } : {}),
            ...(reader.text("cor") ? { color: reader.text("cor") } : {}),
            ...(reader.text("combustivel")
              ? { fuel: reader.text("combustivel").toUpperCase() }
              : {}),
            ...(acquisitionCostCents !== undefined ? { acquisitionCostCents } : {}),
            ...(acquisitionDate ? { acquisitionDate } : {}),
          }
        : undefined,
    });
  }
  return vehicles;
}

function parseInstallments(
  table: ParsedTable | undefined,
  collector: IssueCollector,
  today: string,
) {
  const byContract = new Map<string, InstallmentRecord[]>();
  const firstLine = new Map<string, number>();
  for (const row of table?.rows ?? []) {
    const rawContract = (row.values.numero_contrato ?? "").trim();
    const contract = rawContract ? normalizeCode(rawContract) : undefined;
    const reader = new RowReader(collector, "parcelas", row, contract);
    if (!contract) reader.error("numero_contrato é obrigatório.", "numero_contrato");
    const sequence = reader.field(
      "numero_parcela",
      "numero_parcela",
      (raw) => parseInteger(raw, "numero_parcela"),
      true,
    );
    if (sequence !== undefined && (sequence < 1 || sequence > MAX_INSTALLMENTS)) {
      reader.error(`numero_parcela precisa estar entre 1 e ${MAX_INSTALLMENTS}.`, "numero_parcela");
    }
    const dueDate = reader.field("vencimento", "vencimento", parseDate, true);
    const amountCents = reader.field("valor", "valor", parseMoneyCents, true);
    if (amountCents !== undefined && amountCents <= 0) {
      reader.error("valor da parcela precisa ser maior que zero.", "valor");
    }
    const paid = reader.field("valor_pago", "valor_pago", parseMoneyCents, false) ?? 0;
    if (paid < 0) reader.error("valor_pago não pode ser negativo.", "valor_pago");
    const paidAt = reader.field("data_pagamento", "data_pagamento", parseDate, false);
    if (paid > 0 && !paidAt && !reader.text("data_pagamento")) {
      reader.error("Informe data_pagamento para a parcela com valor pago.", "data_pagamento");
    }
    if (paidAt && paid === 0 && !reader.text("valor_pago")) {
      reader.error(
        "Informe valor_pago: há data de pagamento, mas não o valor recebido.",
        "valor_pago",
      );
    }
    if (paidAt && paidAt > today) {
      reader.error(`data_pagamento ${formatDateBr(paidAt)} é futura.`, "data_pagamento");
    }

    if (!contract) continue;
    const list = byContract.get(contract) ?? [];
    if (sequence !== undefined && list.some((item) => item.sequence === sequence)) {
      const other = list.find((item) => item.sequence === sequence);
      reader.error(
        `Parcela ${sequence} do contrato ${contract} repetida (já aparece na linha ${other?.line}).`,
        "numero_parcela",
      );
    }
    if (!firstLine.has(contract)) firstLine.set(contract, row.line);
    list.push({
      line: row.line,
      sequence,
      dueDate,
      amountCents,
      paidAmountCents: Math.max(paid, 0),
      ...(paidAt && paid > 0 ? { paidAt } : {}),
      hasError: reader.errors > 0,
    });
    byContract.set(contract, list);
  }
  return byContract;
}

function parseTerms(reader: RowReader, allowFinancing: boolean): CelomarChargeTerms | undefined {
  const bp = (key: string, label: string, max: number) => {
    const value = reader.field(key, label, parsePercentBasisPoints, false) ?? 0;
    if (value > max) {
      reader.error(`${label} acima do limite de ${max / 100}%.`, key);
      return undefined;
    }
    return value;
  };
  const rate = allowFinancing
    ? bp(
        "taxa_juros_mensal",
        "taxa_juros_mensal",
        CHARGE_TERM_LIMITS.financingMonthlyRateBasisPoints,
      )
    : 0;
  const lateFee = bp("multa_atraso", "multa_atraso", CHARGE_TERM_LIMITS.lateFeeBasisPoints);
  if (lateFee !== undefined && lateFee > 200) {
    reader.warn(
      "multa_atraso acima de 2%: o CDC limita a multa em contratos de consumo.",
      "multa_atraso",
    );
  }
  const lateInterest = bp(
    "juros_mora_mensal",
    "juros_mora_mensal",
    CHARGE_TERM_LIMITS.lateInterestMonthlyBasisPoints,
  );
  const graceDays =
    reader.field(
      "carencia_dias",
      "carencia_dias",
      (raw) => parseInteger(raw, "carencia_dias"),
      false,
    ) ?? 0;
  if (graceDays > CHARGE_TERM_LIMITS.graceDays) {
    reader.error(`carencia_dias acima de ${CHARGE_TERM_LIMITS.graceDays}.`, "carencia_dias");
    return undefined;
  }
  if (rate === undefined || lateFee === undefined || lateInterest === undefined) return undefined;
  return {
    financingMonthlyRateBasisPoints: rate,
    amortizationMethod: rate > 0 ? "PRICE" : "LINEAR",
    lateFeeBasisPoints: lateFee,
    lateInterestMonthlyBasisPoints: lateInterest,
    graceDays,
  };
}

/**
 * Divide cada parcela histórica em amortização e juros do parcelamento sem
 * alterar o valor: juros = saldo devedor x taxa (Tabela Price), limitado ao
 * valor da parcela; a última parcela amortiza o saldo restante. Sem juros,
 * a parcela é toda amortização.
 */
export function splitHistoricalSchedule(
  financedPrincipalCents: number,
  monthlyRateBasisPoints: number,
  rows: Array<Omit<CelomarInstallment, "principalCents" | "interestCents">>,
): CelomarInstallment[] {
  const ordered = [...rows].sort((left, right) => left.sequence - right.sequence);
  if (monthlyRateBasisPoints <= 0) {
    return ordered.map((row) => ({ ...row, principalCents: row.amountCents, interestCents: 0 }));
  }
  let balance = BigInt(financedPrincipalCents);
  const rate = BigInt(monthlyRateBasisPoints);
  return ordered.map((row, index) => {
    const amount = BigInt(row.amountCents);
    const positive = balance > 0n ? balance : 0n;
    let interest = (positive * rate * 2n + 10_000n) / 20_000n; // meio para cima
    if (interest > amount) interest = amount;
    let principal = amount - interest;
    if (index === ordered.length - 1) {
      principal = positive < amount ? positive : amount;
      interest = amount - principal;
    }
    balance -= principal;
    return { ...row, principalCents: Number(principal), interestCents: Number(interest) };
  });
}

function expectedScheduleTotal(
  financedPrincipalCents: number,
  count: number,
  rateBp: number,
  firstDueDate: string,
  frequency: "MONTHLY" | "WEEKLY",
): number {
  if (rateBp === 0) return financedPrincipalCents;
  const schedule = buildInstallmentSchedule({
    principalCents: BigInt(financedPrincipalCents),
    installmentCount: count,
    firstDueDate,
    frequency,
    financingMonthlyRateBasisPoints: rateBp,
    amortizationMethod: "PRICE",
  });
  return Number(schedule.reduce((total, item) => total + item.amountCents, 0n));
}

interface ContractContext {
  number: string;
  reader: RowReader;
  clients: Map<string, PartyRecord>;
  vehicles: Map<string, VehicleRecord>;
}

function resolveParty(
  context: ContractContext,
  key: "codigo_cliente" | "codigo_motorista",
  label: string,
): CelomarParty | undefined {
  const raw = context.reader.text(key);
  if (!raw) return undefined;
  const code = normalizeCode(raw);
  const record = context.clients.get(code);
  if (!record) {
    context.reader.error(`${label} ${code} não está em clientes.csv.`, key);
    return undefined;
  }
  record.referenced = true;
  if (!record.party) {
    context.reader.error(
      `${label} ${code} tem erro em clientes.csv (linha ${record.line}); corrija o cliente.`,
      key,
    );
    return undefined;
  }
  return record.party;
}

function resolveVehicle(context: ContractContext): CelomarVehicle | undefined {
  const raw = context.reader.text("codigo_veiculo");
  if (!raw) return undefined;
  const code = normalizeCode(raw);
  const record = context.vehicles.get(code);
  if (!record) {
    context.reader.error(`Veículo ${code} não está em veiculos.csv.`, "codigo_veiculo");
    return undefined;
  }
  if (record.usedBy) {
    context.reader.error(
      `Veículo ${code} já está no contrato ${record.usedBy}; cada veículo entra em um contrato.`,
      "codigo_veiculo",
    );
    return undefined;
  }
  record.usedBy = context.number;
  if (!record.vehicle) {
    context.reader.error(
      `Veículo ${code} tem erro em veiculos.csv (linha ${record.line}); corrija o veículo.`,
      "codigo_veiculo",
    );
    return undefined;
  }
  return record.vehicle;
}

function checkHistory(
  reader: RowReader,
  history: InstallmentRecord[] | undefined,
): Array<Omit<CelomarInstallment, "principalCents" | "interestCents">> | undefined {
  if (!history || history.length === 0) return [];
  const broken = history.filter((item) => item.hasError);
  if (broken.length > 0) {
    reader.error(
      `Parcelas com erro em parcelas.csv (linhas ${broken.map((item) => item.line).join(", ")}).`,
    );
    return undefined;
  }
  const rows = history
    .map((item) => ({
      sequence: item.sequence ?? 0,
      dueDate: item.dueDate ?? "",
      amountCents: item.amountCents ?? 0,
      paidAmountCents: item.paidAmountCents,
      ...(item.paidAt ? { paidAt: item.paidAt } : {}),
    }))
    .sort((left, right) => left.sequence - right.sequence);

  const gaps: number[] = [];
  rows.forEach((row, index) => {
    if (row.sequence !== index + 1) gaps.push(index + 1);
  });
  if (gaps.length > 0) {
    reader.warn(
      `Numeração das parcelas não é 1, 2, 3...: falta a parcela ${gaps[0]}. O cronograma será importado como está.`,
    );
  }
  for (let index = 1; index < rows.length; index += 1) {
    if ((rows[index]?.dueDate ?? "") <= (rows[index - 1]?.dueDate ?? "")) {
      reader.warn(
        `Vencimento da parcela ${rows[index]?.sequence} não é posterior ao da parcela ${rows[index - 1]?.sequence}.`,
      );
      break;
    }
  }
  return rows;
}

function parseSales(
  table: ParsedTable | undefined,
  collector: IssueCollector,
  today: string,
  clients: Map<string, PartyRecord>,
  vehicles: Map<string, VehicleRecord>,
  installments: Map<string, InstallmentRecord[]>,
  numbers: Map<string, { file: CelomarFileKind; line: number }>,
) {
  const results: Array<{ bundle?: CelomarAgreementBundle; reader: RowReader; number?: string }> =
    [];
  for (const row of table?.rows ?? []) {
    const rawNumber = (row.values.numero_contrato ?? "").trim();
    const number = rawNumber ? normalizeCode(rawNumber) : undefined;
    const reader = new RowReader(collector, "vendas", row, number);
    results.push({ reader, number });
    if (!number) {
      reader.error("numero_contrato é obrigatório.", "numero_contrato");
      continue;
    }
    const duplicate = numbers.get(number);
    if (duplicate) {
      reader.error(
        `numero_contrato ${number} repetido (${celomarFileSpecs[duplicate.file].fileName}, linha ${duplicate.line}).`,
        "numero_contrato",
      );
      continue;
    }
    numbers.set(number, { file: "vendas", line: row.line });

    const context: ContractContext = { number, reader, clients, vehicles };
    if (!reader.text("codigo_cliente"))
      reader.error("codigo_cliente é obrigatório.", "codigo_cliente");
    if (!reader.text("codigo_veiculo"))
      reader.error("codigo_veiculo é obrigatório.", "codigo_veiculo");
    const customer = resolveParty(context, "codigo_cliente", "Cliente");
    const vehicle = resolveVehicle(context);

    const saleDate = reader.field("data_venda", "data_venda", parseDate, true);
    if (saleDate && saleDate > today) reader.error("data_venda não pode ser futura.", "data_venda");
    const salePrice = reader.field("valor_venda", "valor_venda", parseMoneyCents, true);
    if (salePrice !== undefined && salePrice <= 0) {
      reader.error("valor_venda precisa ser maior que zero.", "valor_venda");
    }
    const downPayment = reader.field("valor_entrada", "valor_entrada", parseMoneyCents, false) ?? 0;
    if (downPayment < 0) reader.error("valor_entrada não pode ser negativo.", "valor_entrada");
    const financed = reader.field("valor_financiado", "valor_financiado", parseMoneyCents, true);
    if (financed !== undefined && financed <= 0) {
      reader.error(
        "valor_financiado precisa ser maior que zero (só vendas parceladas entram nesta importação).",
        "valor_financiado",
      );
    }
    if (salePrice !== undefined && financed !== undefined && financed > 0 && downPayment >= 0) {
      if (downPayment + financed > salePrice) {
        reader.error(
          `Entrada (${formatCents(downPayment)}) + financiado (${formatCents(financed)}) passa do valor da venda (${formatCents(salePrice)}).`,
          "valor_financiado",
        );
      } else if (downPayment + financed < salePrice) {
        reader.warn(
          `Entrada + financiado é ${formatCents(salePrice - downPayment - financed)} menor que o valor da venda (troca ou desconto?).`,
          "valor_financiado",
        );
      }
    }
    const count = reader.field(
      "numero_parcelas",
      "numero_parcelas",
      (raw) => parseInteger(raw, "numero_parcelas"),
      true,
    );
    if (count !== undefined && (count < 1 || count > MAX_INSTALLMENTS)) {
      reader.error(
        `numero_parcelas precisa estar entre 1 e ${MAX_INSTALLMENTS}.`,
        "numero_parcelas",
      );
    }
    const firstDueDate = reader.field(
      "data_primeira_parcela",
      "data_primeira_parcela",
      parseDate,
      true,
    );
    const rawFrequency = normalizeCode(reader.text("periodicidade") || "MENSAL");
    const frequency =
      rawFrequency === "MENSAL" ? "MONTHLY" : rawFrequency === "SEMANAL" ? "WEEKLY" : undefined;
    if (!frequency) reader.error("periodicidade deve ser MENSAL ou SEMANAL.", "periodicidade");
    const terms = parseTerms(reader, true);
    if (terms && terms.financingMonthlyRateBasisPoints > 0 && frequency === "WEEKLY") {
      reader.error(
        "Juros de parcelamento só valem para venda mensal (Tabela Price). Use periodicidade MENSAL ou taxa 0.",
        "taxa_juros_mensal",
      );
    }

    const history = checkHistory(reader, installments.get(number));

    if (
      reader.errors > 0 ||
      !customer ||
      !vehicle ||
      !saleDate ||
      salePrice === undefined ||
      financed === undefined ||
      count === undefined ||
      !firstDueDate ||
      !frequency ||
      !terms ||
      !history
    ) {
      continue;
    }

    let scheduleDifferenceCents: number | undefined;
    if (history.length > 0) {
      if (history.length !== count) {
        reader.warn(
          `numero_parcelas diz ${count}, mas parcelas.csv tem ${history.length}. O cronograma será importado com as ${history.length} parcelas da planilha.`,
          "numero_parcelas",
        );
      }
      const firstHistoryDue = history.reduce(
        (min, item) => (item.dueDate < min ? item.dueDate : min),
        history[0]?.dueDate ?? firstDueDate,
      );
      if (firstHistoryDue !== firstDueDate) {
        reader.warn(
          `data_primeira_parcela (${formatDateBr(firstDueDate)}) difere do primeiro vencimento em parcelas.csv (${formatDateBr(firstHistoryDue)}). Vale o de parcelas.csv.`,
          "data_primeira_parcela",
        );
      }
      const total = history.reduce((sum, item) => sum + item.amountCents, 0);
      const expected = expectedScheduleTotal(
        financed,
        count,
        terms.financingMonthlyRateBasisPoints,
        firstDueDate,
        frequency,
      );
      scheduleDifferenceCents = total - expected;
      const tolerance = roundingToleranceCents(Math.max(count, history.length));
      if (Math.abs(scheduleDifferenceCents) > tolerance) {
        const reference =
          terms.financingMonthlyRateBasisPoints > 0
            ? `do total da Tabela Price (${formatCents(expected)})`
            : `do valor financiado (${formatCents(expected)})`;
        reader.warn(
          `Soma das parcelas (${formatCents(total)}) difere ${reference} em ${formatCents(scheduleDifferenceCents)}. O cronograma será importado como está, sem recalcular.`,
          "valor_financiado",
        );
      }
    }

    results[results.length - 1] = {
      reader,
      number,
      bundle: {
        kind: "VEHICLE_SALE",
        number,
        sourceFile: "vendas",
        sourceLine: row.line,
        customer,
        vehicle,
        sale: {
          saleDate,
          salePriceCents: salePrice,
          downPaymentCents: downPayment,
          financedPrincipalCents: financed,
          declaredInstallmentCount: count,
          firstDueDate,
          frequency,
        },
        terms,
        installments: splitHistoricalSchedule(
          financed,
          terms.financingMonthlyRateBasisPoints,
          history,
        ),
        ...(scheduleDifferenceCents !== undefined ? { scheduleDifferenceCents } : {}),
      },
    };
  }
  return results;
}

function parseRentals(
  table: ParsedTable | undefined,
  collector: IssueCollector,
  today: string,
  clients: Map<string, PartyRecord>,
  vehicles: Map<string, VehicleRecord>,
  installments: Map<string, InstallmentRecord[]>,
  numbers: Map<string, { file: CelomarFileKind; line: number }>,
) {
  const results: Array<{ bundle?: CelomarAgreementBundle; reader: RowReader; number?: string }> =
    [];
  for (const row of table?.rows ?? []) {
    const rawNumber = (row.values.numero_contrato ?? "").trim();
    const number = rawNumber ? normalizeCode(rawNumber) : undefined;
    const reader = new RowReader(collector, "locacoes", row, number);
    results.push({ reader, number });
    if (!number) {
      reader.error("numero_contrato é obrigatório.", "numero_contrato");
      continue;
    }
    const duplicate = numbers.get(number);
    if (duplicate) {
      reader.error(
        `numero_contrato ${number} repetido (${celomarFileSpecs[duplicate.file].fileName}, linha ${duplicate.line}).`,
        "numero_contrato",
      );
      continue;
    }
    numbers.set(number, { file: "locacoes", line: row.line });

    const context: ContractContext = { number, reader, clients, vehicles };
    if (!reader.text("codigo_cliente"))
      reader.error("codigo_cliente é obrigatório.", "codigo_cliente");
    if (!reader.text("codigo_veiculo"))
      reader.error("codigo_veiculo é obrigatório.", "codigo_veiculo");
    const customer = resolveParty(context, "codigo_cliente", "Cliente");
    const explicitDriver = resolveParty(context, "codigo_motorista", "Motorista");
    const vehicle = resolveVehicle(context);
    let driver: CelomarParty | undefined;
    if (reader.text("codigo_motorista")) {
      driver = explicitDriver;
      if (explicitDriver && explicitDriver.documentType !== "CPF") {
        reader.error("Motorista precisa ser pessoa física (CPF).", "codigo_motorista");
      }
    } else if (customer?.documentType === "CNPJ") {
      reader.error(
        "Locação para empresa exige codigo_motorista com o motorista (CPF).",
        "codigo_motorista",
      );
    }

    const startsAt = reader.field("data_inicio", "data_inicio", parseDate, true);
    if (startsAt && startsAt > today) {
      reader.warn("data_inicio é futura: a locação ainda não começou.", "data_inicio");
    }
    const endsAt = reader.field("data_fim", "data_fim", parseDate, false);
    if (startsAt && endsAt && endsAt < startsAt) {
      reader.error("data_fim é anterior a data_inicio.", "data_fim");
    }
    if (endsAt && endsAt < today) {
      reader.warn(
        `Locação encerrada em ${formatDateBr(endsAt)}: entra como encerrada e o veículo fica disponível.`,
        "data_fim",
      );
    }
    const weekly = reader.field("valor_semanal", "valor_semanal", parseMoneyCents, true);
    if (weekly !== undefined && weekly <= 0) {
      reader.error("valor_semanal precisa ser maior que zero.", "valor_semanal");
    }
    const deposit = reader.field("caucao", "caucao", parseMoneyCents, false) ?? 0;
    if (deposit < 0) reader.error("caucao não pode ser negativa.", "caucao");
    const firstCharge =
      reader.field("data_primeira_cobranca", "data_primeira_cobranca", parseDate, false) ??
      startsAt;
    if (firstCharge && startsAt && firstCharge < startsAt) {
      reader.error("data_primeira_cobranca é anterior a data_inicio.", "data_primeira_cobranca");
    }
    const startMileage =
      reader.field(
        "quilometragem_inicial",
        "quilometragem_inicial",
        (raw) => parseInteger(raw, "quilometragem_inicial"),
        false,
      ) ??
      vehicle?.mileage ??
      0;
    const terms = parseTerms(reader, false);
    const history = checkHistory(reader, installments.get(number));

    if (
      history &&
      history.length === 0 &&
      firstCharge &&
      firstCharge < addDaysIso(today, -7) &&
      (!endsAt || endsAt >= today)
    ) {
      reader.error(
        `Sem semanas em parcelas.csv e com primeira cobrança em ${formatDateBr(firstCharge)}: o sistema geraria semanas retroativas em aberto. Lance as semanas já cobradas em parcelas.csv ou informe a próxima cobrança em data_primeira_cobranca.`,
        "data_primeira_cobranca",
      );
    }

    if (history && history.length > 0 && (!endsAt || endsAt >= today)) {
      const lastDue = history.reduce(
        (max, item) => (item.dueDate > max ? item.dueDate : max),
        history[0]?.dueDate ?? today,
      );
      if (addDaysIso(lastDue, 7) < today) {
        reader.warn(
          `Última semana em parcelas.csv vence em ${formatDateBr(lastDue)}: o sistema vai gerar as semanas seguintes até hoje como em aberto. Lance as semanas já cobradas para evitar isso.`,
        );
      }
    }

    if (
      reader.errors > 0 ||
      !customer ||
      !vehicle ||
      !startsAt ||
      weekly === undefined ||
      !firstCharge ||
      !terms ||
      !history
    ) {
      continue;
    }

    const platform = reader.text("plataforma").toUpperCase();
    results[results.length - 1] = {
      reader,
      number,
      bundle: {
        kind: "VEHICLE_RENTAL",
        number,
        sourceFile: "locacoes",
        sourceLine: row.line,
        customer,
        ...(driver ? { driver } : {}),
        vehicle,
        rental: {
          startsAt,
          ...(endsAt ? { endsAt } : {}),
          weeklyAmountCents: weekly,
          securityDepositCents: deposit,
          firstDueDate:
            history.length > 0
              ? history.reduce(
                  (min, item) => (item.dueDate < min ? item.dueDate : min),
                  history[0]?.dueDate ?? firstCharge,
                )
              : firstCharge,
          startMileage,
          ...(platform ? { platform } : {}),
        },
        terms,
        installments: splitHistoricalSchedule(weekly, 0, history),
      },
    };
  }
  return results;
}

function situationOf(bundle: CelomarAgreementBundle, today: string): AgreementSituation {
  if (bundle.rental?.endsAt && bundle.rental.endsAt < today) return "ENCERRADO";
  if (bundle.installments.length === 0) return "SEM_CRONOGRAMA";
  if (
    bundle.installments.some(
      (item) => item.paidAmountCents < item.amountCents && item.dueDate < today,
    )
  ) {
    return "EM_ATRASO";
  }
  if (
    bundle.kind === "VEHICLE_SALE" &&
    bundle.installments.every((item) => item.paidAmountCents >= item.amountCents)
  ) {
    return "QUITADO";
  }
  return "EM_DIA";
}

function vehicleLabel(vehicle: CelomarVehicle | undefined, fallback: string): string {
  return vehicle ? `${vehicle.make} ${vehicle.model} ${vehicle.plate}` : fallback;
}

/**
 * Simulação (dry run) da importação Celomar: lê os CSVs, valida e devolve o
 * relatório por linha e os contratos prontos. Nada é gravado.
 */
export function runCelomarDryRun(
  files: CelomarFiles,
  options: DryRunOptions = {},
): CelomarDryRunReport {
  const today = options.today ?? todayInSaoPaulo();
  const collector = new IssueCollector();
  const tables = Object.fromEntries(
    celomarFileKinds.map((kind) => [kind, loadTable(kind, files[kind], collector)] as const),
  ) as Record<CelomarFileKind, ParsedTable | undefined>;

  if (!tables.vendas && !tables.locacoes) {
    collector.add("vendas", 1, "erro", "Envie vendas.csv, locacoes.csv ou os dois.");
  }
  if ((tables.vendas || tables.locacoes) && !tables.clientes) {
    collector.add("clientes", 1, "erro", "Envie clientes.csv: os contratos dependem dele.");
  }
  if ((tables.vendas || tables.locacoes) && !tables.veiculos) {
    collector.add("veiculos", 1, "erro", "Envie veiculos.csv: os contratos dependem dele.");
  }

  const clients = parseClients(tables.clientes, collector);
  const vehicles = parseVehicles(tables.veiculos, collector, today);
  const installments = parseInstallments(tables.parcelas, collector, today);
  const numbers = new Map<string, { file: CelomarFileKind; line: number }>();
  const sales = parseSales(
    tables.vendas,
    collector,
    today,
    clients,
    vehicles,
    installments,
    numbers,
  );
  const rentals = parseRentals(
    tables.locacoes,
    collector,
    today,
    clients,
    vehicles,
    installments,
    numbers,
  );

  for (const [contract, rows] of installments) {
    if (!numbers.has(contract)) {
      for (const row of rows) {
        collector.add(
          "parcelas",
          row.line,
          "erro",
          `Contrato ${contract} não está em vendas.csv nem em locacoes.csv.`,
          { column: "numero_contrato", contract },
        );
      }
    }
  }
  for (const [code, record] of clients) {
    if (!record.referenced && !record.hasError) {
      collector.add(
        "clientes",
        record.line,
        "alerta",
        `Cliente ${code} não aparece em nenhum contrato e não será importado.`,
      );
    }
  }
  for (const [code, record] of vehicles) {
    if (!record.usedBy && !record.hasError) {
      collector.add(
        "veiculos",
        record.line,
        "alerta",
        `Veículo ${code} não aparece em nenhum contrato e não será importado.`,
      );
    }
  }

  const issueCount = (file: CelomarFileKind, line: number, severity: IssueSeverity) =>
    collector.issues.filter(
      (issue) => issue.file === file && issue.line === line && issue.severity === severity,
    ).length;

  const agreements: CelomarAgreementPreview[] = [];
  const ready: CelomarAgreementBundle[] = [];
  for (const result of [...sales, ...rentals]) {
    if (!result.number) continue;
    const file = result.reader.file as "vendas" | "locacoes";
    const line = result.reader.line;
    const relatedLines = (installments.get(result.number) ?? []).map((item) => item.line);
    const errors =
      issueCount(file, line, "erro") +
      relatedLines.reduce((total, item) => total + issueCount("parcelas", item, "erro"), 0);
    const warnings =
      issueCount(file, line, "alerta") +
      relatedLines.reduce((total, item) => total + issueCount("parcelas", item, "alerta"), 0);
    const bundle = errors === 0 ? result.bundle : undefined;
    if (bundle) ready.push(bundle);

    const items = bundle?.installments ?? [];
    const scheduled = items.reduce((sum, item) => sum + item.amountCents, 0);
    const paid = items.reduce(
      (sum, item) => sum + Math.min(item.paidAmountCents, item.amountCents),
      0,
    );
    const customerCode = normalizeCode(result.reader.text("codigo_cliente"));
    const vehicleCode = normalizeCode(result.reader.text("codigo_veiculo"));
    agreements.push({
      number: result.number,
      kind: file === "vendas" ? "VEHICLE_SALE" : "VEHICLE_RENTAL",
      sourceFile: file,
      sourceLine: line,
      customerName: clients.get(customerCode)?.party?.name ?? customerCode,
      vehicleLabel: vehicleLabel(vehicles.get(vehicleCode)?.vehicle, vehicleCode),
      installments: items.length,
      paidInstallments: items.filter((item) => item.paidAmountCents >= item.amountCents).length,
      overdueInstallments: items.filter(
        (item) => item.paidAmountCents < item.amountCents && item.dueDate < today,
      ).length,
      scheduledCents: scheduled,
      paidCents: paid,
      openCents: scheduled - paid,
      situation: bundle ? situationOf(bundle, today) : "SEM_CRONOGRAMA",
      errors,
      warnings,
      ready: Boolean(bundle),
    });
  }

  const summary = (kind: CelomarFileKind): CelomarFileSummary => ({
    present: tables[kind] !== undefined,
    rows: tables[kind]?.rows.length ?? 0,
    rowsWithErrors: collector.rowsWithErrors(kind),
  });

  const issues = [...collector.issues].sort(
    (left, right) =>
      celomarFileKinds.indexOf(left.file) - celomarFileKinds.indexOf(right.file) ||
      left.line - right.line ||
      (left.severity === right.severity ? 0 : left.severity === "erro" ? -1 : 1),
  );

  return {
    today,
    issues,
    files: Object.fromEntries(celomarFileKinds.map((kind) => [kind, summary(kind)])) as Record<
      CelomarFileKind,
      CelomarFileSummary
    >,
    agreements,
    ready,
    errorCount: issues.filter((issue) => issue.severity === "erro").length,
    warningCount: issues.filter((issue) => issue.severity === "alerta").length,
  };
}
