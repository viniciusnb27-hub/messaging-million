/**
 * Tipos da simulação da carteira da Luto Cruzeiro do Sul (plano funerário).
 *
 * A simulação só lê as planilhas no navegador: nada é gravado. A gravação da
 * carteira é outra etapa (importador com CPF cifrado no servidor).
 */

export type LutoFileKind =
  "titulares" | "dependentes" | "planos" | "contratos" | "mensalidades" | "vendedores";

export const lutoFileKinds: readonly LutoFileKind[] = [
  "titulares",
  "dependentes",
  "planos",
  "contratos",
  "mensalidades",
  "vendedores",
];

export type LutoFiles = Partial<Record<LutoFileKind, string>>;

export type LutoIssueSeverity = "erro" | "alerta";

export interface LutoImportIssue {
  file: LutoFileKind;
  /** Linha no arquivo (cabeçalho = 1). */
  line: number;
  /** Nome da coluna no modelo, quando o problema é de uma coluna. */
  column?: string;
  severity: LutoIssueSeverity;
  message: string;
  /** Família afetada (codigo_familia), quando houver. */
  family?: string;
  /** Contrato afetado, quando houver. */
  contract?: string;
}

export type LutoContractStatus = "ATIVO" | "SUSPENSO" | "CANCELADO";

export type LutoInstallmentStatus = "PAGA" | "PARCIAL" | "EM_ABERTO" | "VENCIDA";

export interface LutoHolder {
  familyCode: string;
  name: string;
  /** Só dígitos. Nunca exibir aberto: use maskIdentifier. */
  cpf: string;
  birthDate?: string;
  phone?: string;
  email?: string;
  /** Endereço do titular (só quando rua, cidade e UF vieram). */
  address?: LutoAddress;
  line: number;
}

export interface LutoAddress {
  postalCode?: string;
  street: string;
  number?: string;
  complement?: string;
  neighborhood?: string;
  city: string;
  state: string;
}

export interface LutoDependent {
  familyCode: string;
  name: string;
  cpf?: string;
  birthDate: string;
  relationship: string;
  funeralCovered: boolean;
  /** Vazio na planilha = conforme o plano do contrato. */
  telemedicineCovered?: boolean;
  /** Quando o dependente entrou no plano (ISO). */
  includedAt?: string;
  line: number;
}

export interface LutoPlan {
  code: string;
  name: string;
  monthlyCents: number;
  adhesionCents?: number;
  adhesionInstallments?: number;
  maxDependents?: number;
  graceDays?: number;
  includesTelemedicine?: boolean;
  line: number;
}

export interface LutoContract {
  number: string;
  familyCode: string;
  planCode: string;
  adhesionDate: string;
  dueDay: number;
  status: LutoContractStatus;
  cancellationDate?: string;
  sellerCode?: string;
  /** Valor da mensalidade do contrato; vazio = valor do plano. */
  monthlyCents?: number;
  paymentMethod?: string;
  lateFeeBasisPoints?: number;
  lateInterestMonthlyBasisPoints?: number;
  line: number;
}

export interface LutoInstallment {
  contractNumber: string;
  /** Competência `aaaa-mm`. */
  competence: string;
  dueDate: string;
  amountCents: number;
  paidCents: number;
  paidAt?: string;
  paymentMethod?: string;
  status: LutoInstallmentStatus;
  line: number;
}

export interface LutoSeller {
  code: string;
  name: string;
  active: boolean;
  line: number;
}

export interface LutoContractPreview {
  number: string;
  planName: string;
  status: LutoContractStatus;
  monthlyCents?: number;
  sellerName?: string;
}

export interface LutoFamilyPreview {
  code: string;
  holderName: string;
  /** CPF mascarado (só os 2 últimos dígitos). */
  holderCpfMasked: string;
  dependents: number;
  /** Titular + dependentes. */
  lives: number;
  /** Vidas com telemedicina em contrato ativo (base do faturamento por vidas ativas). */
  telemedicineLives: number;
  contracts: LutoContractPreview[];
  paidInstallments: number;
  openInstallments: number;
  overdueInstallments: number;
  /** Total em aberto (a vencer + vencido), em centavos. */
  openCents: number;
  overdueCents: number;
  /** O titular foi lido sem erro (nome e CPF válidos). */
  holderOk: boolean;
  errors: number;
  warnings: number;
  /** Titular aproveitável, sem erro nas linhas da família e sem erro de arquivo inteiro. */
  ready: boolean;
}

export interface LutoFileSummary {
  received: boolean;
  rows: number;
  rowsWithErrors: number;
}

export interface LutoDryRunReport {
  today: string;
  files: Record<LutoFileKind, LutoFileSummary>;
  issues: LutoImportIssue[];
  errorCount: number;
  warningCount: number;
  /**
   * Erros que valem para o arquivo inteiro (arquivo faltando, coluna
   * obrigatória faltando, CSV ilegível). Enquanto houver algum, nenhuma
   * família fica pronta.
   */
  fileErrorCount: number;
  families: LutoFamilyPreview[];
  totals: {
    families: number;
    readyFamilies: number;
    lives: number;
    telemedicineLives: number;
    activeContracts: number;
    openCents: number;
    overdueCents: number;
  };
}

/**
 * Dados lidos das planilhas, para a gravação (api.ts). Tem CPF aberto: fica só
 * na memória do navegador até ir para a função luto-import, que troca o CPF
 * pelo resumo com pepper e a cópia cifrada. Nunca exibir nem guardar.
 */
export interface LutoParsedPortfolio {
  holders: Map<string, LutoHolder>;
  dependentsByFamily: Map<string, LutoDependent[]>;
  plans: Map<string, LutoPlan>;
  contractsByFamily: Map<string, LutoContract[]>;
  installmentsByContract: Map<string, LutoInstallment[]>;
  sellers: Map<string, LutoSeller>;
}
