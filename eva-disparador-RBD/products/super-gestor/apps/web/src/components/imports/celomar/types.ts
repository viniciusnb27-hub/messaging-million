import type { DocumentType } from "./parsers";

export type CelomarFileKind = "clientes" | "veiculos" | "vendas" | "parcelas" | "locacoes";

export const celomarFileKinds: readonly CelomarFileKind[] = [
  "clientes",
  "veiculos",
  "vendas",
  "parcelas",
  "locacoes",
];

export type IssueSeverity = "erro" | "alerta";

export interface ImportIssue {
  file: CelomarFileKind;
  /** Linha no arquivo (cabeçalho = 1). */
  line: number;
  column?: string;
  severity: IssueSeverity;
  message: string;
  /** Contrato afetado, quando houver. */
  contract?: string;
}

export interface CelomarParty {
  code: string;
  name: string;
  documentType: DocumentType;
  /** Somente dígitos (CNPJ alfanumérico em maiúsculas). */
  document: string;
  phone?: string;
  email?: string;
}

export interface CelomarVehicle {
  code: string;
  plate: string;
  renavam?: string;
  chassis?: string;
  make: string;
  model: string;
  trim?: string;
  manufactureYear: number;
  modelYear: number;
  color?: string;
  fuel?: string;
  mileage: number;
  acquisitionCostCents?: number;
  acquisitionDate?: string;
}

export interface CelomarInstallment {
  sequence: number;
  dueDate: string;
  amountCents: number;
  principalCents: number;
  interestCents: number;
  paidAmountCents: number;
  paidAt?: string;
}

export interface CelomarChargeTerms {
  financingMonthlyRateBasisPoints: number;
  amortizationMethod: "PRICE" | "LINEAR";
  lateFeeBasisPoints: number;
  lateInterestMonthlyBasisPoints: number;
  graceDays: number;
}

export interface CelomarSaleTerms {
  saleDate: string;
  salePriceCents: number;
  downPaymentCents: number;
  financedPrincipalCents: number;
  declaredInstallmentCount: number;
  firstDueDate: string;
  frequency: "MONTHLY" | "WEEKLY";
}

export interface CelomarRentalTerms {
  startsAt: string;
  endsAt?: string;
  weeklyAmountCents: number;
  securityDepositCents: number;
  firstDueDate: string;
  startMileage: number;
  platform?: string;
}

/**
 * Um contrato pronto para gravar: cliente, motorista, veículo, termos e
 * cronograma histórico exatamente como veio da planilha.
 */
export interface CelomarAgreementBundle {
  kind: "VEHICLE_SALE" | "VEHICLE_RENTAL";
  number: string;
  sourceFile: "vendas" | "locacoes";
  sourceLine: number;
  customer: CelomarParty;
  driver?: CelomarParty;
  vehicle: CelomarVehicle;
  sale?: CelomarSaleTerms;
  rental?: CelomarRentalTerms;
  terms: CelomarChargeTerms;
  installments: CelomarInstallment[];
  /** Diferença entre a soma das parcelas e o esperado; só em vendas com cronograma. */
  scheduleDifferenceCents?: number;
}

export type AgreementSituation =
  "EM_DIA" | "EM_ATRASO" | "QUITADO" | "ENCERRADO" | "SEM_CRONOGRAMA";

export interface CelomarAgreementPreview {
  number: string;
  kind: CelomarAgreementBundle["kind"];
  sourceFile: "vendas" | "locacoes";
  sourceLine: number;
  customerName: string;
  vehicleLabel: string;
  installments: number;
  paidInstallments: number;
  overdueInstallments: number;
  scheduledCents: number;
  paidCents: number;
  openCents: number;
  situation: AgreementSituation;
  errors: number;
  warnings: number;
  ready: boolean;
}

export interface CelomarFileSummary {
  present: boolean;
  rows: number;
  rowsWithErrors: number;
}

export interface CelomarDryRunReport {
  today: string;
  issues: ImportIssue[];
  files: Record<CelomarFileKind, CelomarFileSummary>;
  agreements: CelomarAgreementPreview[];
  /** Contratos sem erro, na ordem dos arquivos (vendas, depois locações). */
  ready: CelomarAgreementBundle[];
  errorCount: number;
  warningCount: number;
}

export type CelomarFiles = Partial<Record<CelomarFileKind, string>>;
