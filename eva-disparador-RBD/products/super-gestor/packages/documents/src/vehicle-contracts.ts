import {
  buildInstallmentSchedule,
  calculateLateCharges,
  formatBRL,
  validateChargeTerms,
  type ChargeTerms,
  type MoneyCents,
  type ScheduleFrequency,
  type ScheduledInstallment,
} from "@yatta/domain";
import { renderTemplate } from "./template-engine.js";

/**
 * Dados dos contratos de veículo (venda parcelada e locação para motorista de
 * aplicativo) montados a partir do cadastro do acordo.
 *
 * Juros e taxas vêm do snapshot gravado no plano de recebíveis
 * (`gestor.receivable_plans`, migration 202610170003). O cronograma é refeito
 * com `buildInstallmentSchedule`, que tem paridade garantida com o SQL.
 *
 * Este módulo não usa APIs do Node: roda no navegador (botão de gerar
 * contrato) e no servidor.
 */

export type VehicleContractKind = "VEHICLE_SALE" | "VEHICLE_RENTAL";
export type Responsibility = "OWNER" | "DRIVER" | "SHARED";
export type RentalFrequency = "DAILY" | "WEEKLY" | "MONTHLY";

export const CONTRACT_DRAFT_NOTICE = "MINUTA — sujeita a revisão jurídica do cliente";

/** Linha para preenchimento à mão quando o dado não está no cadastro. */
export const BLANK_FIELD = "____________________________";

export interface ContractOrganizationInput {
  legalName: string;
  tradeName?: string | null;
  /** Ex.: "CNPJ 12.345.678/0001-90". Quando só há o final, "CNPJ final 0190". */
  documentLabel?: string | null;
  address?: string | null;
  representative?: string | null;
}

export interface ContractPartyInput {
  name: string;
  /** Ex.: "CPF 123.456.789-00" ou "CPF final 8900". */
  documentLabel?: string | null;
  address?: string | null;
  phone?: string | null;
  email?: string | null;
}

export interface ContractVehicleInput {
  make: string;
  model: string;
  trim?: string | null;
  manufactureYear: number;
  modelYear: number;
  color?: string | null;
  fuel?: string | null;
  /** Placa completa ou mascarada (o cadastro guarda só a versão mascarada no cliente). */
  plate?: string | null;
  renavam?: string | null;
  /** Chassi completo ou "final XXXXXX". */
  chassis?: string | null;
  mileage?: number | null;
}

export interface VehicleSaleContractInput {
  agreementId: string;
  contractNumber: string;
  /** Data ISO yyyy-mm-dd da contratação (base do CET). */
  contractDate: string;
  seller: ContractOrganizationInput;
  buyer: ContractPartyInput;
  vehicle: ContractVehicleInput;
  salePriceCents: MoneyCents;
  downPaymentCents: MoneyCents;
  financedPrincipalCents: MoneyCents;
  tradeIn?: { description: string; valueCents: MoneyCents } | null;
  installmentCount: number;
  /** Data ISO yyyy-mm-dd da primeira parcela. */
  firstDueDate: string | null;
  frequency: ScheduleFrequency;
  terms: ChargeTerms;
  /** Tarifas cobradas do comprador na contratação, consideradas no CET. */
  upfrontFeesCents?: MoneyCents;
  deliveryDate?: string | null;
  forumCity?: string | null;
  signatureCity?: string | null;
  /** Momento da geração (ISO). Padrão: agora. */
  generatedAt?: string;
}

export interface VehicleRentalContractInput {
  agreementId: string;
  contractNumber: string;
  contractDate: string;
  lessor: ContractOrganizationInput;
  lessee: ContractPartyInput & {
    driverLicense?: string | null;
    driverLicenseExpiresAt?: string | null;
  };
  vehicle: ContractVehicleInput;
  frequency: RentalFrequency;
  rentalAmountCents: MoneyCents;
  securityDepositCents: MoneyCents;
  startMileage: number;
  mileageLimitPerPeriod?: number | null;
  /** Valor por km excedente. */
  excessMileageAmountCents?: MoneyCents | null;
  maintenanceResponsibility: Responsibility;
  insuranceResponsibility: Responsibility;
  trafficFineResponsibility: Responsibility;
  rideHailingPlatform?: string | null;
  startsAt?: string | null;
  endsAt?: string | null;
  firstDueDate?: string | null;
  terms: Pick<ChargeTerms, "lateFeeBasisPoints" | "lateInterestMonthlyBasisPoints" | "graceDays">;
  /** Dias de atraso a partir dos quais o veículo pode ser bloqueado. */
  blockAfterDaysLate?: number | null;
  /** Aviso prévio para rescisão sem justa causa. */
  terminationNoticeDays?: number | null;
  forumCity?: string | null;
  signatureCity?: string | null;
  generatedAt?: string;
}

// ---------------------------------------------------------------------------
// Taxas
// ---------------------------------------------------------------------------

/** Taxa anual efetiva equivalente: (1 + i)^12 − 1, em fração (0,2668 = 26,68%). */
export function effectiveAnnualRate(monthlyRateBasisPoints: number): number {
  return Math.pow(1 + monthlyRateBasisPoints / 10_000, 12) - 1;
}

export function formatPercent(fraction: number, digits = 2): string {
  const [integer = "0", decimals] = (fraction * 100).toFixed(digits).split(".");
  const grouped = integer.replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `${grouped}${decimals ? `,${decimals}` : ""}%`;
}

export function formatBasisPoints(basisPoints: number): string {
  return formatPercent(basisPoints / 10_000);
}

function daysBetween(fromIso: string, toIso: string): number {
  return Math.round(
    (Date.parse(`${toIso}T00:00:00Z`) - Date.parse(`${fromIso}T00:00:00Z`)) / 86_400_000,
  );
}

function addDaysIso(iso: string, days: number): string {
  const date = new Date(`${iso}T12:00:00Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

export interface CetResult {
  /** CET anual em fração, base 365 dias. */
  annual: number;
  /** CET mensal equivalente: (1 + anual)^(1/12) − 1. */
  monthly: number;
}

/**
 * Custo Efetivo Total pela fórmula da Resolução CMN 3.517/2007:
 *   Σ FCj / (1 + CET)^((dj − d0) / 365) = FC0
 * onde FC0 é o valor liberado (financiado menos tarifas pagas na contratação)
 * e FCj são as parcelas. Resolvido por bisseção.
 */
export function calculateCet(input: {
  contractDate: string;
  releasedCents: MoneyCents;
  installments: ReadonlyArray<{ dueDate: string; amountCents: MoneyCents }>;
}): CetResult {
  const released = Number(input.releasedCents);
  if (released <= 0 || input.installments.length === 0) return { annual: 0, monthly: 0 };
  const flows = input.installments.map((item) => ({
    years: Math.max(daysBetween(input.contractDate, item.dueDate), 0) / 365,
    amount: Number(item.amountCents),
  }));
  const total = flows.reduce((sum, flow) => sum + flow.amount, 0);
  if (total <= released) return { annual: 0, monthly: 0 };

  const presentValue = (rate: number) =>
    flows.reduce((sum, flow) => sum + flow.amount / Math.pow(1 + rate, flow.years), 0);

  let low = 0;
  let high = 1;
  while (presentValue(high) > released && high < 1e6) high *= 2;
  for (let iteration = 0; iteration < 200; iteration += 1) {
    const middle = (low + high) / 2;
    if (presentValue(middle) > released) low = middle;
    else high = middle;
  }
  const annual = (low + high) / 2;
  return { annual, monthly: Math.pow(1 + annual, 1 / 12) - 1 };
}

// ---------------------------------------------------------------------------
// Formatação
// ---------------------------------------------------------------------------

function text(value: string | null | undefined): string {
  const trimmed = value?.trim();
  return trimmed ? trimmed : BLANK_FIELD;
}

export function formatDateBr(iso: string | null | undefined): string {
  if (!iso) return BLANK_FIELD;
  const [year, month, day] = iso.slice(0, 10).split("-");
  if (!year || !month || !day) return BLANK_FIELD;
  return `${day}/${month}/${year}`;
}

function formatDateTimeBr(iso: string): string {
  return new Intl.DateTimeFormat("pt-BR", {
    timeZone: "America/Sao_Paulo",
    dateStyle: "short",
    timeStyle: "short",
  }).format(new Date(iso));
}

function formatInteger(value: number): string {
  return Math.trunc(value)
    .toString()
    .replace(/\B(?=(\d{3})+(?!\d))/g, ".");
}

function pluralDays(days: number): string {
  return days === 1 ? "1 dia" : `${days} dias`;
}

function describeVehicle(vehicle: ContractVehicleInput) {
  const name = [vehicle.make, vehicle.model, vehicle.trim].filter(Boolean).join(" ");
  return {
    description: `${name} ${vehicle.manufactureYear}/${vehicle.modelYear}`,
    make: vehicle.make,
    model: [vehicle.model, vehicle.trim].filter(Boolean).join(" "),
    years: `${vehicle.manufactureYear}/${vehicle.modelYear}`,
    color: text(vehicle.color),
    fuel: text(vehicle.fuel),
    plate: text(vehicle.plate),
    renavam: text(vehicle.renavam),
    chassis: text(vehicle.chassis),
    mileage: vehicle.mileage == null ? BLANK_FIELD : `${formatInteger(vehicle.mileage)} km`,
  };
}

function describeOrganization(organization: ContractOrganizationInput) {
  return {
    name: organization.legalName,
    tradeName: organization.tradeName?.trim() || organization.legalName,
    document: text(organization.documentLabel),
    address: text(organization.address),
    representative: text(organization.representative),
  };
}

function describeParty(party: ContractPartyInput) {
  return {
    name: party.name,
    document: text(party.documentLabel),
    address: text(party.address),
    phone: text(party.phone),
    email: text(party.email),
  };
}

function describeLateCharges(
  terms: Pick<ChargeTerms, "lateFeeBasisPoints" | "lateInterestMonthlyBasisPoints" | "graceDays">,
  exampleAmountCents: MoneyCents | null,
  exampleDueDate: string | null,
) {
  const hasLateFee = terms.lateFeeBasisPoints > 0;
  const hasLateInterest = terms.lateInterestMonthlyBasisPoints > 0;
  const exampleDaysLate = Math.max(terms.graceDays + 1, 10);
  const example =
    exampleAmountCents && exampleDueDate && (hasLateFee || hasLateInterest)
      ? calculateLateCharges({
          originalAmountCents: exampleAmountCents,
          dueDate: exampleDueDate,
          referenceDate: addDaysIso(exampleDueDate, exampleDaysLate),
          terms,
        })
      : null;
  return {
    hasLateFee,
    lateFee: formatBasisPoints(terms.lateFeeBasisPoints),
    hasLateInterest,
    lateInterestMonthly: `${formatBasisPoints(terms.lateInterestMonthlyBasisPoints)} ao mês`,
    lateInterestDaily: `${formatPercent(terms.lateInterestMonthlyBasisPoints / 10_000 / 30, 4)} ao dia`,
    hasGrace: terms.graceDays > 0,
    graceDays: pluralDays(terms.graceDays),
    hasExample: example !== null,
    example: {
      amount: exampleAmountCents ? formatBRL(exampleAmountCents) : "",
      daysLate: pluralDays(exampleDaysLate),
      lateFee: example ? formatBRL(example.lateFeeCents) : "",
      lateInterest: example ? formatBRL(example.lateInterestCents) : "",
      total: example ? formatBRL(example.totalCents) : "",
    },
  };
}

const FREQUENCY_LABELS: Record<ScheduleFrequency, string> = {
  ONCE: "parcela única",
  DAILY: "diária",
  WEEKLY: "semanal",
  MONTHLY: "mensal",
};

const RENTAL_PERIOD: Record<RentalFrequency, { label: string; period: string }> = {
  DAILY: { label: "diário", period: "dia" },
  WEEKLY: { label: "semanal", period: "semana" },
  MONTHLY: { label: "mensal", period: "mês" },
};

// ---------------------------------------------------------------------------
// Venda parcelada
// ---------------------------------------------------------------------------

function sumCents(values: readonly MoneyCents[]): MoneyCents {
  return values.reduce((total, value) => total + value, 0n);
}

export function vehicleSaleSchedule(input: VehicleSaleContractInput): ScheduledInstallment[] {
  if (input.financedPrincipalCents <= 0n) return [];
  if (!input.firstDueDate) {
    throw new Error("A venda parcelada precisa da data da primeira parcela.");
  }
  return buildInstallmentSchedule({
    principalCents: input.financedPrincipalCents,
    installmentCount: input.installmentCount,
    firstDueDate: input.firstDueDate,
    frequency: input.frequency,
    financingMonthlyRateBasisPoints: input.terms.financingMonthlyRateBasisPoints,
    amortizationMethod: input.terms.amortizationMethod,
  });
}

export function buildVehicleSaleContractData(input: VehicleSaleContractInput) {
  const terms = validateChargeTerms(input.terms);
  const schedule = vehicleSaleSchedule(input);
  const hasFinancing = schedule.length > 0;
  const upfrontFees = input.upfrontFeesCents ?? 0n;
  const tradeInValue = input.tradeIn?.valueCents ?? 0n;
  const totalInstallments = sumCents(schedule.map((item) => item.amountCents));
  const totalInterest = sumCents(schedule.map((item) => item.interestCents));
  const totalPrincipal = sumCents(schedule.map((item) => item.principalCents));
  const cet = hasFinancing
    ? calculateCet({
        contractDate: input.contractDate,
        releasedCents: input.financedPrincipalCents - upfrontFees,
        installments: schedule,
      })
    : { annual: 0, monthly: 0 };
  const rateBp = terms.financingMonthlyRateBasisPoints;
  const first = schedule[0];
  const last = schedule.at(-1);

  return {
    draftNotice: CONTRACT_DRAFT_NOTICE,
    contract: {
      kind: "VEHICLE_SALE" as const,
      agreementId: input.agreementId,
      number: input.contractNumber,
      date: formatDateBr(input.contractDate),
      generatedAt: formatDateTimeBr(input.generatedAt ?? new Date().toISOString()),
      signatureCity: text(input.signatureCity ?? input.forumCity),
    },
    seller: describeOrganization(input.seller),
    buyer: describeParty(input.buyer),
    vehicle: describeVehicle(input.vehicle),
    sale: {
      price: formatBRL(input.salePriceCents),
      downPayment: formatBRL(input.downPaymentCents),
      hasDownPayment: input.downPaymentCents > 0n,
      hasTradeIn: Boolean(input.tradeIn && tradeInValue > 0n),
      tradeInDescription: text(input.tradeIn?.description),
      tradeInValue: formatBRL(tradeInValue),
      financedPrincipal: formatBRL(input.financedPrincipalCents),
      hasFinancing,
      installmentCount: String(schedule.length),
      frequency: FREQUENCY_LABELS[input.frequency],
      firstDueDate: formatDateBr(input.firstDueDate),
      lastDueDate: formatDateBr(schedule.at(-1)?.dueDate),
      installmentAmount: first ? formatBRL(first.amountCents) : formatBRL(0n),
      lastInstallmentDiffers: Boolean(first && last && last.amountCents !== first.amountCents),
      lastInstallmentAmount: last ? formatBRL(last.amountCents) : formatBRL(0n),
      totalInstallments: formatBRL(totalInstallments),
      totalInterest: formatBRL(totalInterest),
      totalPrice: formatBRL(
        input.downPaymentCents + tradeInValue + totalInstallments + upfrontFees,
      ),
      deliveryDate: formatDateBr(input.deliveryDate),
    },
    rates: {
      hasInterest: rateBp > 0,
      amortization:
        terms.amortizationMethod === "PRICE"
          ? "Tabela Price (Sistema Francês de Amortização), com parcelas fixas"
          : "parcelas sem juros, com divisão igual do valor financiado",
      monthly: `${formatBasisPoints(rateBp)} ao mês`,
      annualEffective: `${formatPercent(effectiveAnnualRate(rateBp))} ao ano`,
      cetMonthly: `${formatPercent(cet.monthly)} ao mês`,
      cetAnnual: `${formatPercent(cet.annual)} ao ano`,
      hasUpfrontFees: upfrontFees > 0n,
      upfrontFees: formatBRL(upfrontFees),
    },
    schedule: {
      installments: schedule.map((item) => ({
        sequence: String(item.sequence),
        dueDate: formatDateBr(item.dueDate),
        amount: formatBRL(item.amountCents),
        interest: formatBRL(item.interestCents),
        principal: formatBRL(item.principalCents),
        balanceAfter: formatBRL(item.balanceAfterCents),
      })),
      totalAmount: formatBRL(totalInstallments),
      totalInterest: formatBRL(totalInterest),
      totalPrincipal: formatBRL(totalPrincipal),
    },
    charges: {
      ...describeLateCharges(terms, first?.amountCents ?? null, first?.dueDate ?? null),
      hasEarlyPaymentDiscount: terms.earlyPaymentDiscountBasisPoints > 0,
      earlyPaymentDiscount: formatBasisPoints(terms.earlyPaymentDiscountBasisPoints),
    },
    forum: { city: text(input.forumCity) },
  };
}

export type VehicleSaleContractData = ReturnType<typeof buildVehicleSaleContractData>;

// ---------------------------------------------------------------------------
// Locação para motorista de aplicativo
// ---------------------------------------------------------------------------

const MAINTENANCE_CLAUSES: Record<Responsibility, string> = {
  OWNER:
    "As manutenções preventivas e corretivas decorrentes do uso normal e do desgaste natural ficam a cargo do LOCADOR, em oficina por ele indicada.",
  DRIVER:
    "As manutenções preventivas e corretivas ficam a cargo do LOCATÁRIO, em oficina indicada ou aprovada previamente pelo LOCADOR, com apresentação de nota fiscal.",
  SHARED:
    "A manutenção preventiva (óleo, filtros, pneus e itens de desgaste) fica a cargo do LOCATÁRIO; a corretiva mecânica não decorrente de mau uso fica a cargo do LOCADOR.",
};

const INSURANCE_CLAUSES: Record<Responsibility, string> = {
  OWNER:
    "O seguro do veículo é contratado e pago pelo LOCADOR. Em sinistro com culpa do LOCATÁRIO, cabe a ele pagar a franquia.",
  DRIVER:
    "O LOCATÁRIO contrata e mantém, durante toda a locação, seguro do veículo com cobertura para uso em transporte por aplicativo, indicando o LOCADOR como beneficiário.",
  SHARED:
    "O seguro do veículo é contratado pelo LOCADOR e o custo é dividido entre as partes conforme anexo comercial. Em sinistro com culpa do LOCATÁRIO, cabe a ele pagar a franquia.",
};

const TRAFFIC_FINE_CLAUSES: Record<Responsibility, string> = {
  DRIVER:
    "As multas de trânsito, pontos na habilitação, pedágios e despesas de remoção ou pátio ocorridos durante a posse do veículo são de responsabilidade do LOCATÁRIO, que será indicado como condutor infrator, nos termos do art. 257, § 7º, do Código de Trânsito Brasileiro.",
  OWNER:
    "As multas de trânsito ocorridas durante a locação são suportadas pelo LOCADOR, sem prejuízo da indicação do LOCATÁRIO como condutor infrator e do ressarcimento em caso de dolo.",
  SHARED:
    "As multas de trânsito são divididas entre as partes conforme anexo comercial, e o LOCATÁRIO será indicado como condutor infrator, nos termos do art. 257, § 7º, do Código de Trânsito Brasileiro.",
};

export function buildVehicleRentalContractData(input: VehicleRentalContractInput) {
  const period = RENTAL_PERIOD[input.frequency];
  const hasMileageLimit = input.mileageLimitPerPeriod != null && input.mileageLimitPerPeriod > 0;
  const excess = input.excessMileageAmountCents ?? null;
  const blockDays = input.blockAfterDaysLate ?? null;
  const noticeDays = input.terminationNoticeDays ?? null;
  const firstDueDate = input.firstDueDate ?? input.startsAt ?? null;

  return {
    draftNotice: CONTRACT_DRAFT_NOTICE,
    contract: {
      kind: "VEHICLE_RENTAL" as const,
      agreementId: input.agreementId,
      number: input.contractNumber,
      date: formatDateBr(input.contractDate),
      generatedAt: formatDateTimeBr(input.generatedAt ?? new Date().toISOString()),
      signatureCity: text(input.signatureCity ?? input.forumCity),
    },
    lessor: describeOrganization(input.lessor),
    lessee: {
      ...describeParty(input.lessee),
      driverLicense: text(input.lessee.driverLicense),
      driverLicenseExpiresAt: formatDateBr(input.lessee.driverLicenseExpiresAt),
    },
    vehicle: describeVehicle(input.vehicle),
    rental: {
      amount: formatBRL(input.rentalAmountCents),
      frequency: period.label,
      period: period.period,
      firstDueDate: formatDateBr(firstDueDate),
      startsAt: formatDateBr(input.startsAt ?? input.contractDate),
      hasEndDate: Boolean(input.endsAt),
      endsAt: formatDateBr(input.endsAt),
      hasDeposit: input.securityDepositCents > 0n,
      deposit: formatBRL(input.securityDepositCents),
      startMileage: `${formatInteger(input.startMileage)} km`,
      hasMileageLimit,
      mileageLimit: hasMileageLimit
        ? `${formatInteger(input.mileageLimitPerPeriod ?? 0)} km por ${period.period}`
        : "",
      hasExcessFee: excess !== null && excess > 0n,
      excessMileageFee: excess !== null ? `${formatBRL(excess)} por km excedente` : "",
      platform: input.rideHailingPlatform?.trim() || "aplicativos de transporte de passageiros",
      maintenanceClause: MAINTENANCE_CLAUSES[input.maintenanceResponsibility],
      insuranceClause: INSURANCE_CLAUSES[input.insuranceResponsibility],
      trafficFineClause: TRAFFIC_FINE_CLAUSES[input.trafficFineResponsibility],
      hasBlockRule: blockDays !== null && blockDays > 0,
      blockAfter: blockDays ? pluralDays(blockDays) : "",
      hasTerminationNotice: noticeDays !== null && noticeDays > 0,
      terminationNotice: noticeDays ? pluralDays(noticeDays) : "",
    },
    charges: describeLateCharges(input.terms, input.rentalAmountCents, firstDueDate),
    forum: { city: text(input.forumCity) },
  };
}

export type VehicleRentalContractData = ReturnType<typeof buildVehicleRentalContractData>;

// ---------------------------------------------------------------------------
// Documento final
// ---------------------------------------------------------------------------

export interface VehicleContractDocument {
  kind: VehicleContractKind;
  title: string;
  fileName: string;
  html: string;
  /** SHA-256 do HTML renderizado, antes do rodapé de conferência. */
  sha256: string;
}

async function sha256Hex(content: string): Promise<string> {
  const subtle = globalThis.crypto?.subtle;
  if (!subtle) throw new Error("Este navegador não oferece SHA-256 (Web Crypto).");
  const digest = await subtle.digest("SHA-256", new TextEncoder().encode(content));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

const TITLES: Record<VehicleContractKind, string> = {
  VEHICLE_SALE: "Contrato de compra e venda de veículo com pagamento parcelado",
  VEHICLE_RENTAL: "Contrato de locação de veículo para motorista de aplicativo",
};

/**
 * Renderiza o modelo com os dados do contrato e acrescenta o rodapé com o
 * código de conferência (SHA-256 do conteúdo).
 */
export async function createVehicleContractDocument(
  input:
    | { kind: "VEHICLE_SALE"; template: string; data: VehicleSaleContractData }
    | { kind: "VEHICLE_RENTAL"; template: string; data: VehicleRentalContractData },
): Promise<VehicleContractDocument> {
  const html = renderTemplate(input.template, input.data);
  const sha256 = await sha256Hex(html);
  const footer = `<p class="document-hash">Código de conferência (SHA-256): ${sha256}</p>`;
  const finalHtml = html.includes("</body>")
    ? html.replace("</body>", `${footer}\n</body>`)
    : `${html}\n${footer}`;
  const slug = input.data.contract.number.replace(/[^\w-]+/g, "-");
  return {
    kind: input.kind,
    title: TITLES[input.kind],
    fileName: `${input.kind === "VEHICLE_SALE" ? "contrato-venda" : "contrato-locacao"}-${slug}`,
    html: finalHtml,
    sha256,
  };
}
