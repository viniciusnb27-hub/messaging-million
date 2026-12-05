export interface ContractPerson {
  fullName: string;
  cpfMasked?: string;
  birthDate?: string;
  relationship?: string;
  roles: string[];
}

export interface ContractBenefit {
  code: string;
  name: string;
  included: boolean;
  waitingPeriodEndsAt?: string;
  limits?: Record<string, unknown>;
}

export interface ContractPriceLine {
  code: string;
  description: string;
  quantity: number;
  amountCents: string;
  cadence: "ONE_TIME" | "INSTALLMENT" | "RECURRING" | "DISCOUNT";
  installments?: number;
}

export interface ContractPackageData {
  packageId: string;
  contractNumber: string;
  generatedAt: string;
  templateVersion: number;
  organization: {
    legalName: string;
    tradeName: string;
    taxIdMasked?: string;
    address?: string;
    contacts?: string[];
  };
  holder: ContractPerson;
  members: ContractPerson[];
  products: Array<{
    code: "FUNERAL" | "TELEMEDICINE";
    name: string;
    status: string;
    waitingPeriodDays?: number;
  }>;
  benefits: ContractBenefit[];
  pricing: {
    currency: "BRL";
    lines: ContractPriceLine[];
    firstCycleCents: string;
    recurringCents: string;
  };
  payment: {
    method?: "PIX" | "BOLETO";
    firstDueDate?: string;
    billingDay?: number;
  };
  privacy: {
    noticeVersion: string;
    sharingWith: string[];
  };
  verificationUrl?: string;
  legalTextStatus: "DRAFT" | "APPROVED";
  legalClauses: Record<string, string>;
}

export interface RenderedDocument {
  code: string;
  title: string;
  templateVersion: number;
  html: string;
  sha256: string;
  status: "DRAFT" | "APPROVED";
}
