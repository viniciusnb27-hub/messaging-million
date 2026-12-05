import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useRef } from "react";
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";
import { patientDataRequest } from "@/lib/patient-auth-client";
import type { PatientPlanCode, PatientPlanCompany } from "@/lib/patient-plan-selection";
import { normalizePatientPlanSelection } from "@/lib/patient-plan-selection";

export type PatientPlanContext = {
  plans: Array<{
    planCode: PatientPlanCode;
    amountCents: number;
    totalLives: number;
    dependentSlots: number;
    available: boolean;
    approvalVersion: string;
    /** Plano anual (20261024270600): 12 x mensal x 0,8, only when sold as annual. */
    annualCents?: number | null;
  }>;
  contracts: Array<{
    contractId: string;
    planCode: PatientPlanCode;
    status: string;
    dependentSlots: number;
  }>;
  dependent?: boolean;
  /** Holder plan contracts with no PIX yet; see PatientPlanPendingContract. */
  pendingContracts?: PatientPlanPendingContract[];
  externalEffects: false;
  identityRequired?: boolean;
  financial?: {
    role?: "holder" | "dependent";
    contractId?: string | null;
    planCode?: PatientPlanCode | null;
    status: "PAGANTE" | "ATRASADO" | "CANCELADO" | "PENDENTE";
    canConsultPaid?: boolean;
    amountCents?: number | null;
    coverageUntil?: string | null;
    nextDueDate?: string | null;
    paymentUrl?: string | null;
    dependentSlots?: number;
    dependentSlotsDetail?: Array<{ slotNo: number; claimed: boolean }>;
    /**
     * Dependent slots the plan pays for (total lives - 1). Slot rows exist
     * only for CPFs already given, so a blank family slot or a proposal plan
     * (accepted without dependents) still has room up to this number.
     */
    dependentCapacity?: number;
    /** Courtesy plans ("Cortesia — equipe interna") name themselves. */
    planLabel?: string | null;
    /** A post-paid company life: the company pays, the patient never does. */
    postpaid?: boolean;
    /** "Cortesia 30 dias" (20261024270200): free access until lastDay (YYYY-MM-DD). */
    courtesy?: PatientCourtesy | null;
    /** Degustação (20261026210000): free trial, 1 consultation or N days, no charge. */
    trial?: PatientTrial | null;
    /** C-Level courtesy (20261029460000): free PA while the person holds c_level, no end date. */
    permanentCourtesy?: boolean;
  } | null;
};
export type PatientTrial = {
  status: "ATIVA" | "ENCERRADA" | "CANCELADA";
  kind: "CONSULTA" | "DIAS";
  lastDay: string;
  consultationsLeft: number | null;
};
export type PatientCourtesy = {
  status: "ATIVA" | "ENCERRADA" | "CONVERTIDA" | "CANCELADA";
  lastDay: string;
};
type FinancialContext = {
  role: "holder" | "dependent";
  contractId: string | null;
  financialStatus: "PAGANTE" | "ATRASADO" | "CANCELADO" | "PENDENTE";
  coverageUntil: string | null;
  canConsultPaid: boolean;
  contracts: Array<{
    contractId: string;
    planCode: PatientPlanCode;
    status: string;
    financialStatus: "PAGANTE" | "ATRASADO" | "CANCELADO" | "PENDENTE";
    amountCents: number | null;
    coverageUntil: string | null;
    nextDueDate: string | null;
    paymentUrl: string | null;
    dependentSlots: Array<{ slotNo: number; claimed: boolean }>;
  }>;
  planLabel?: string | null;
  billingMode?: string;
  postpaidLifeId?: string | null;
  clinicCourtesyId?: string | null;
  courtesyStatus?: string | null;
  courtesyLastDay?: string | null;
  degustacaoId?: string | null;
  trialKind?: string | null;
  trialStatus?: string | null;
  trialLastDay?: string | null;
  trialConsultationsLeft?: number | null;
  clevelCourtesy?: boolean | null;
};

/** Only a well-formed degustação reaches the portal. */
export function patientTrial(financial: FinancialContext): PatientTrial | null {
  const status = financial.trialStatus;
  const kind = financial.trialKind;
  if (
    financial.billingMode !== "TRIAL" ||
    typeof financial.degustacaoId !== "string" ||
    (status !== "ATIVA" && status !== "ENCERRADA" && status !== "CANCELADA") ||
    (kind !== "CONSULTA" && kind !== "DIAS") ||
    typeof financial.trialLastDay !== "string" ||
    !/^\d{4}-\d{2}-\d{2}$/.test(financial.trialLastDay)
  )
    return null;
  // An active trial is PAGANTE; an ended one never opens the PA.
  if ((status === "ATIVA") !== (financial.financialStatus === "PAGANTE")) return null;
  const left = financial.trialConsultationsLeft;
  return {
    status,
    kind,
    lastDay: financial.trialLastDay,
    consultationsLeft:
      kind === "CONSULTA" && typeof left === "number" && Number.isSafeInteger(left) && left >= 0
        ? left
        : null,
  };
}

/** Only a well-formed 30-day courtesy reaches the portal. */
export function patientCourtesy(financial: FinancialContext): PatientCourtesy | null {
  const status = financial.courtesyStatus;
  if (
    financial.billingMode !== "COURTESY" ||
    typeof financial.clinicCourtesyId !== "string" ||
    (status !== "ATIVA" &&
      status !== "ENCERRADA" &&
      status !== "CONVERTIDA" &&
      status !== "CANCELADA") ||
    typeof financial.courtesyLastDay !== "string" ||
    !/^\d{4}-\d{2}-\d{2}$/.test(financial.courtesyLastDay)
  )
    return null;
  // An active courtesy is PAGANTE; an ended one never opens the PA.
  if ((status === "ATIVA") !== (financial.financialStatus === "PAGANTE")) return null;
  return { status, lastDay: financial.courtesyLastDay };
}
export type PatientPlanCheckoutInput = {
  planCode: PatientPlanCode;
  dependentCpfs: string[];
  /** Celular de cada dependente (dependente exige celular), na mesma ordem dos CPFs. */
  dependentPhones: string[];
  company?: PatientPlanCompany;
  /** Plano anual: the 12-month price shown; the database refuses any other value. */
  annualTotalCents?: number;
  /**
   * Cartão recorrente pela fatura do Asaas (flag eva.pagamento_cartao). Ausente = PIX.
   * O portal nunca pede número do cartão: o paciente informa o cartão na fatura do Asaas.
   */
  paymentMethod?: PatientPaymentMethod;
};
export type PatientPaymentMethod = "PIX" | "CREDIT_CARD";

/** QR code and "copia e cola" of the first PIX, read by the checkout Edge from Asaas. */
export type PatientPix = {
  qrCodeBase64: string;
  copyPaste: string;
  expiresAt: string | null;
};
export type PatientPlanCheckoutResult = {
  status: "DRAFT_PREPARED" | "CREATED" | "UNKNOWN" | "IN_PROGRESS";
  paymentUrl: string | null;
  /** Only with status CREATED; null when Asaas did not return a valid PIX. */
  pix?: PatientPix | null;
  /** Forma da assinatura, quando a Edge informa (cartão: pagar na fatura do Asaas). */
  billingType?: PatientPaymentMethod;
  benefitActivated: false;
};
/** A holder's plan contract whose first PIX was never issued (the resume can issue it). */
export type PatientPlanPendingContract = {
  contractId: string;
  amountCents: number;
  dueDate: string;
};

function pixCrc16(value: string) {
  let crc = 0xffff;
  for (let index = 0; index < value.length; index += 1) {
    crc ^= value.charCodeAt(index) << 8;
    for (let bit = 0; bit < 8; bit += 1)
      crc = crc & 0x8000 ? ((crc << 1) ^ 0x1021) & 0xffff : (crc << 1) & 0xffff;
  }
  return crc.toString(16).toUpperCase().padStart(4, "0");
}

/** Same checks as the Edge: a PNG in base64 and a BR Code with a valid CRC. */
export function safePatientPix(value: unknown): PatientPix | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const pix = value as Record<string, unknown>;
  const image = pix.qrCodeBase64;
  const code = pix.copyPaste;
  const expiresAt = pix.expiresAt;
  if (
    typeof image !== "string" ||
    image.length < 100 ||
    image.length > 200_000 ||
    image.length % 4 !== 0 ||
    !/^iVBORw0KGgo[A-Za-z0-9+/]+={0,2}$/.test(image) ||
    typeof code !== "string" ||
    code.length < 50 ||
    code.length > 512 ||
    !/^000201[\x20-\x7E]+6304[0-9A-Fa-f]{4}$/.test(code) ||
    pixCrc16(code.slice(0, -4)) !== code.slice(-4).toUpperCase() ||
    (expiresAt != null &&
      (typeof expiresAt !== "string" || !Number.isFinite(Date.parse(expiresAt))))
  )
    return null;
  return {
    qrCodeBase64: image,
    copyPaste: code,
    expiresAt: typeof expiresAt === "string" ? expiresAt : null,
  };
}

function withSafePix(result: PatientPlanCheckoutResult): PatientPlanCheckoutResult {
  return { ...result, pix: result.status === "CREATED" ? safePatientPix(result.pix) : null };
}

export function isSafePatientPaymentUrl(value: unknown): value is string {
  if (typeof value !== "string" || !value) return false;
  try {
    const url = new URL(value);
    return (
      url.protocol === "https:" &&
      ["asaas.com", "www.asaas.com"].includes(url.hostname) &&
      !url.username &&
      !url.password &&
      !url.port &&
      !url.hash
    );
  } catch {
    return false;
  }
}

async function contextRequest() {
  const [result, financial] = await Promise.all([
    patientDataRequest<PatientPlanContext>("rpc", "eva_patient_plan_self_context", {}),
    patientDataRequest<FinancialContext>("rpc", "eva_patient_plan_financial_context", {}),
  ]);
  if (
    !result ||
    result.externalEffects !== false ||
    !Array.isArray(result.plans) ||
    !Array.isArray(result.contracts)
  )
    throw new Error("Não foi possível consultar os planos disponíveis.");
  if (
    !financial ||
    !["holder", "dependent"].includes(financial.role) ||
    (financial.contractId !== null && typeof financial.contractId !== "string") ||
    !["PAGANTE", "ATRASADO", "CANCELADO", "PENDENTE"].includes(financial.financialStatus) ||
    typeof financial.canConsultPaid !== "boolean" ||
    !Array.isArray(financial.contracts)
  )
    throw new Error("financial_context_invalid");
  const contract = financial.contractId
    ? (financial.contracts.find((item) => item.contractId === financial.contractId) ?? null)
    : null;
  // A post-paid life points at the company's contract, which is not one of the
  // patient's own plan contracts (20261019170000); it has no own payment.
  const postpaid =
    financial.billingMode === "POSTPAID" && typeof financial.postpaidLifeId === "string";
  if (financial.role === "holder" && financial.contractId && !contract && !postpaid)
    throw new Error("financial_context_contract_invalid");
  const coverageUntil = financial.coverageUntil;
  // The server decides canConsultPaid with its own clock. Comparing coverageUntil
  // with this device's clock threw for a phone with a wrong date (or at the
  // exact end of coverage) and left Meu plano with only an error.
  // Contradictions are still refused, with a day and a half of slack for the clock.
  const coverageMs = typeof coverageUntil === "string" ? Date.parse(coverageUntil) : NaN;
  if (
    (financial.canConsultPaid &&
      (financial.financialStatus !== "PAGANTE" || Number.isNaN(coverageMs))) ||
    (!financial.canConsultPaid &&
      financial.financialStatus === "PAGANTE" &&
      coverageMs > Date.now() + 36 * 3_600_000)
  )
    throw new Error("financial_context_entitlement_invalid");
  // Only the holder's own, not post-paid, draft/active contracts without a
  // PIX: the Financeiro list offers "Gerar PIX" (the idempotent resume) for them.
  const pendingContracts: PatientPlanPendingContract[] =
    financial.role === "holder" && !postpaid
      ? financial.contracts.flatMap((item) =>
          ["draft", "active"].includes(item.status) &&
          item.financialStatus !== "CANCELADO" &&
          !item.paymentUrl &&
          typeof item.amountCents === "number" &&
          typeof item.nextDueDate === "string"
            ? [
                {
                  contractId: item.contractId,
                  amountCents: item.amountCents,
                  dueDate: item.nextDueDate,
                },
              ]
            : [],
        )
      : [];
  return {
    ...result,
    pendingContracts,
    financial: {
      status: financial.financialStatus,
      canConsultPaid: financial.canConsultPaid,
      amountCents: contract?.amountCents ?? null,
      coverageUntil,
      nextDueDate: contract?.nextDueDate ?? null,
      paymentUrl:
        financial.role === "dependent" || postpaid ? null : (contract?.paymentUrl ?? null),
      postpaid,
      dependentSlots: contract?.dependentSlots?.length ?? 0,
      dependentSlotsDetail: contract?.dependentSlots ?? [],
      dependentCapacity: Math.max(
        0,
        Number(
          result.contracts.find((item) => item.contractId === financial.contractId)
            ?.dependentSlots ?? 0,
        ) || 0,
      ),
      role: financial.role,
      contractId: financial.contractId,
      planCode: contract?.planCode ?? null,
      planLabel:
        typeof financial.planLabel === "string" && financial.planLabel.length <= 80
          ? financial.planLabel
          : null,
      courtesy: patientCourtesy(financial),
      permanentCourtesy:
        financial.billingMode === "COURTESY" &&
        financial.clevelCourtesy === true &&
        financial.financialStatus === "PAGANTE",
      trial: patientTrial(financial),
    },
  };
}

export function usePatientPlanContext(enabled = true) {
  const { user } = useAuth();
  return useQuery({
    queryKey: ["eva-patient-plan-context", user?.id],
    enabled: enabled && Boolean(user?.id),
    retry: false,
    queryFn: contextRequest,
  });
}

export function usePatientPlanCheckout() {
  const intentKeys = useRef(new Map<string, string>());
  const { user } = useAuth();
  const actorRef = useRef(user?.id);
  if (actorRef.current !== user?.id) {
    actorRef.current = user?.id;
    intentKeys.current.clear();
  }
  return useMutation({
    retry: false,
    mutationFn: async (input: PatientPlanCheckoutInput): Promise<PatientPlanCheckoutResult> => {
      const intent = `${input.planCode}:${input.dependentCpfs.join(",")}:${input.dependentPhones.join(",")}:${input.company?.cnpj ?? ""}:${input.company?.name ?? ""}:${input.annualTotalCents ?? ""}:${input.paymentMethod ?? "PIX"}`;
      const scopedIntent = `${user?.id ?? "anonymous"}:${intent}`;
      const idempotencyKey = intentKeys.current.get(scopedIntent) ?? crypto.randomUUID();
      intentKeys.current.set(scopedIntent, idempotencyKey);
      try {
        const result = await patientDataRequest<PatientPlanCheckoutResult>(
          "function",
          "eva-patient-plan-checkout",
          {
            plan_code: input.planCode,
            dependent_cpfs: input.dependentCpfs,
            dependent_phones: input.dependentPhones,
            idempotency_key: idempotencyKey,
            ...(input.company ? { company: input.company } : {}),
            ...(input.annualTotalCents
              ? { billing: "ANNUAL", expected_total_cents: input.annualTotalCents }
              : {}),
            ...(input.paymentMethod === "CREDIT_CARD" && !input.annualTotalCents
              ? { payment_method: "CREDIT_CARD" }
              : {}),
          },
        );
        // An annual PIX held for review is, for the holder, still "in verification".
        if (result && (result.status as string) === "REVIEW") result.status = "UNKNOWN";
        if (
          !result ||
          !["DRAFT_PREPARED", "CREATED", "UNKNOWN", "IN_PROGRESS"].includes(result.status) ||
          result.benefitActivated !== false
        )
          throw new Error("Não foi possível preparar o plano.");
        if (result.paymentUrl !== null && !isSafePatientPaymentUrl(result.paymentUrl))
          throw new Error("unsafe_payment_url");
        return withSafePix(result);
      } catch (error) {
        // Keep the refusal's business code ("patient_plan_existing_coverage")
        // so the panel can say what to do; anything else stays generic.
        if (error instanceof Error && /^patient_[a-z0-9_]{3,80}$/.test(error.message))
          throw new Error(error.message);
        throw new Error("Não foi possível preparar o plano. Tente novamente.");
      }
    },
  });
}

export function usePatientPlanResume() {
  return useMutation({
    retry: false,
    mutationFn: async (contractId: string): Promise<PatientPlanCheckoutResult> => {
      try {
        const result = await patientDataRequest<PatientPlanCheckoutResult>(
          "function",
          "eva-patient-plan-checkout",
          { resume_contract_id: contractId },
        );
        if (
          !result ||
          result.benefitActivated !== false ||
          !["DRAFT_PREPARED", "CREATED", "UNKNOWN", "IN_PROGRESS"].includes(result.status) ||
          (result.paymentUrl !== null && !isSafePatientPaymentUrl(result.paymentUrl))
        )
          throw new Error("invalid_checkout_resume");
        return withSafePix(result);
      } catch (error) {
        // Same as the checkout: keep the business code for the panel.
        if (error instanceof Error && /^patient_[a-z0-9_]{3,80}$/.test(error.message))
          throw new Error(error.message);
        throw new Error("Não foi possível retomar o pagamento. Tente novamente.");
      }
    },
  });
}

export function usePatientPlanIdentityConfirm() {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  return useMutation({
    mutationFn: (cpf: string) =>
      patientDataRequest("rpc", "eva_patient_plan_identity_confirm", { p_cpf: cpf }),
    onSuccess: () => {
      if (user?.id)
        void queryClient.invalidateQueries({ queryKey: ["eva-patient-plan-context", user.id] });
    },
  });
}

export function usePatientPlanDependentClaim() {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  return useMutation({
    mutationFn: () =>
      patientDataRequest<{ claimed: boolean; externalEffects: false }>(
        "rpc",
        "eva_patient_plan_claim_dependent",
        {},
      ).then((result) => {
        if (!result || result.externalEffects !== false || typeof result.claimed !== "boolean")
          throw new Error("claim_failed");
        return result;
      }),
    onSuccess: () => {
      if (user?.id)
        void queryClient.invalidateQueries({ queryKey: ["eva-patient-plan-context", user.id] });
    },
  });
}

export function usePatientPlanDependentSlotAssign() {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  const intentKeys = useRef(new Map<string, string>());
  const actorRef = useRef(user?.id);
  if (actorRef.current !== user?.id) {
    actorRef.current = user?.id;
    intentKeys.current.clear();
  }
  return useMutation({
    mutationFn: ({
      contractId,
      slotNo,
      cpf,
      phone,
    }: {
      contractId: string;
      slotNo: number;
      cpf: string;
      /** Dependente exige celular; pode ser o mesmo do titular. */
      phone: string;
    }) => {
      const selection = normalizePatientPlanSelection("FAMILY", [cpf], undefined, undefined, [
        phone,
      ]);
      const normalizedCpf = selection.dependentCpfs[0];
      const normalizedPhone = selection.dependentPhones[0];
      const intent = `${user?.id ?? "anonymous"}:${contractId}:${slotNo}:${normalizedCpf}:${normalizedPhone}`;
      const idempotencyKey = intentKeys.current.get(intent) ?? crypto.randomUUID();
      intentKeys.current.set(intent, idempotencyKey);
      return patientDataRequest<{
        assigned: true;
        slotNo: number;
        claimed: false;
        externalEffects: false;
      }>("rpc", "eva_patient_plan_dependent_slot_assign", {
        p_contract_id: contractId,
        p_slot_no: slotNo,
        p_cpf: normalizedCpf,
        p_idempotency_key: idempotencyKey,
        p_phone: normalizedPhone,
      }).then((result) => {
        if (!result?.assigned || result.claimed !== false || result.externalEffects !== false)
          throw new Error("slot_assignment_failed");
        return result;
      });
    },
    onSuccess: () => {
      if (user?.id)
        void queryClient.invalidateQueries({ queryKey: ["eva-patient-plan-context", user.id] });
    },
  });
}

/** Dependent swap (20261023142400); off until the owner turns it on. */
export function usePatientPlanDependentRemoveContext(contractId: string | null) {
  const { user } = useAuth();
  return useQuery({
    queryKey: ["eva-patient-plan-dependent-remove", user?.id, contractId],
    enabled: Boolean(user?.id && contractId),
    retry: false,
    queryFn: () =>
      patientDataRequest<{ enabled: boolean; swapsLeft?: number; externalEffects: false }>(
        "rpc",
        "eva_patient_plan_dependent_remove_context",
        { p_contract_id: contractId },
      ).then((result) => {
        if (!result || result.externalEffects !== false || typeof result.enabled !== "boolean")
          throw new Error("dependent_remove_context_invalid");
        return result;
      }),
  });
}

export function usePatientPlanDependentSlotRemove() {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  const intentKeys = useRef(new Map<string, string>());
  const actorRef = useRef(user?.id);
  if (actorRef.current !== user?.id) {
    actorRef.current = user?.id;
    intentKeys.current.clear();
  }
  return useMutation({
    mutationFn: ({ contractId, slotNo }: { contractId: string; slotNo: number }) => {
      const intent = `${user?.id ?? "anonymous"}:${contractId}:${slotNo}`;
      const idempotencyKey = intentKeys.current.get(intent) ?? crypto.randomUUID();
      intentKeys.current.set(intent, idempotencyKey);
      return patientDataRequest<{
        removed: true;
        slotNo: number;
        claimed: boolean;
        swapsLeft: number | null;
        externalEffects: false;
      }>("rpc", "eva_patient_plan_dependent_slot_remove", {
        p_contract_id: contractId,
        p_slot_no: slotNo,
        p_idempotency_key: idempotencyKey,
      }).then((result) => {
        if (!result?.removed || result.externalEffects !== false)
          throw new Error("slot_removal_failed");
        // A later removal of the same vacancy is a new intent.
        intentKeys.current.delete(intent);
        return result;
      });
    },
    onSuccess: () => {
      if (!user?.id) return;
      void queryClient.invalidateQueries({ queryKey: ["eva-patient-plan-context", user.id] });
      // "Restam N trocas" must count the removal just made.
      void queryClient.invalidateQueries({
        queryKey: ["eva-patient-plan-dependent-remove", user.id],
      });
    },
  });
}

export type PatientPlanChangeContext =
  | { enabled: false; externalEffects: false }
  | {
      enabled: true;
      currentPlanCode: PatientPlanCode;
      effectiveOn: string | null;
      fidelityEndsOn: string | null;
      options: Array<{
        planCode: PatientPlanCode;
        amountCents: number;
        totalLives: number;
        allowed: boolean;
        reason:
          | "CURRENT_PLAN"
          | "PAYMENT_REQUIRED"
          | "FIDELITY_DOWNGRADE"
          | "DEPENDENTS_EXCEED"
          | null;
      }>;
      pending: { toPlanCode: PatientPlanCode; amountCents: number; effectiveOn: string } | null;
      externalEffects: false;
    };

const planChangeKey = (userId: string | undefined, contractId: string | null) => [
  "eva-patient-plan-change",
  userId,
  contractId,
];

/** Plan change at the next cycle (20261023142000); off until the owner turns it on. */
export function usePatientPlanChangeContext(contractId: string | null) {
  const { user } = useAuth();
  return useQuery({
    queryKey: planChangeKey(user?.id, contractId),
    enabled: Boolean(user?.id && contractId),
    retry: false,
    queryFn: () =>
      patientDataRequest<PatientPlanChangeContext>("rpc", "eva_patient_plan_change_context", {
        p_contract_id: contractId,
      }).then((result) => {
        if (!result || result.externalEffects !== false || typeof result.enabled !== "boolean")
          throw new Error("plan_change_context_invalid");
        return result;
      }),
  });
}

export function usePatientPlanChangeRequest(contractId: string | null) {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  const intentKeys = useRef(new Map<string, string>());
  return useMutation({
    mutationFn: (planCode: PatientPlanCode) => {
      const intent = `${user?.id ?? "anonymous"}:${contractId}:${planCode}`;
      const idempotencyKey = intentKeys.current.get(intent) ?? crypto.randomUUID();
      intentKeys.current.set(intent, idempotencyKey);
      return patientDataRequest<{ requested: true; externalEffects: false }>(
        "rpc",
        "eva_patient_plan_change_request",
        { p_contract_id: contractId, p_plan_code: planCode, p_idempotency_key: idempotencyKey },
      ).then((result) => {
        if (!result?.requested || result.externalEffects !== false)
          throw new Error("plan_change_failed");
        intentKeys.current.delete(intent);
        return result;
      });
    },
    onSuccess: () =>
      void queryClient.invalidateQueries({ queryKey: planChangeKey(user?.id, contractId) }),
  });
}

export function usePatientPlanChangeCancel(contractId: string | null) {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  return useMutation({
    mutationFn: () =>
      patientDataRequest<{ cancelled: boolean; externalEffects: false }>(
        "rpc",
        "eva_patient_plan_change_cancel",
        { p_contract_id: contractId },
      ).then((result) => {
        if (!result || result.externalEffects !== false) throw new Error("plan_change_failed");
        return result;
      }),
    onSuccess: () =>
      void queryClient.invalidateQueries({ queryKey: planChangeKey(user?.id, contractId) }),
  });
}

/**
 * Upgrade com valor proporcional (20261024270500), atrás da flag
 * eva.patient_plan_upgrade_prorata. O banco calcula o valor; o portal só mostra.
 */
export type PatientPlanUpgradeOption = {
  planCode: PatientPlanCode;
  totalLives: number;
  monthlyCents: number;
  prorataCents: number | null;
  allowed: boolean;
  reason: "PAYMENT_REQUIRED" | "UPGRADE_PENDING" | "SUBSCRIPTION_UNAVAILABLE" | null;
};
export type PatientPlanUpgradeContext =
  | { enabled: false; externalEffects: false }
  | {
      enabled: true;
      currentPlanCode: PatientPlanCode;
      currentTotalLives: number;
      currentMonthlyCents: number;
      today: string;
      cycleEnd: string | null;
      options: PatientPlanUpgradeOption[];
      pending: {
        upgradeId: string;
        toPlanCode: PatientPlanCode;
        prorataCents: number;
        monthlyCents: number;
        dueDate: string;
        cycleEnd: string;
        paymentUrl: string | null;
      } | null;
      externalEffects: false;
    };
export type PatientPlanUpgradeResult = {
  status: "DRAFT_PREPARED" | "CREATED" | "IN_PROGRESS" | "UNKNOWN" | "REVIEW";
  upgradeId: string;
  prorataCents: number;
  paymentUrl: string | null;
  pix?: PatientPix | null;
  benefitActivated: false;
};

const upgradeKey = (userId: string | undefined, contractId: string | null) => [
  "eva-patient-plan-upgrade",
  userId,
  contractId,
];

export function usePatientPlanUpgradeContext(contractId: string | null) {
  const { user } = useAuth();
  return useQuery({
    queryKey: upgradeKey(user?.id, contractId),
    enabled: Boolean(user?.id && contractId),
    retry: false,
    queryFn: () =>
      patientDataRequest<PatientPlanUpgradeContext>("rpc", "eva_patient_plan_upgrade_context", {
        p_contract_id: contractId,
      }).then((result) => {
        if (!result || result.externalEffects !== false || typeof result.enabled !== "boolean")
          throw new Error("plan_upgrade_context_invalid");
        if (
          result.enabled &&
          result.pending?.paymentUrl &&
          !isSafePatientPaymentUrl(result.pending.paymentUrl)
        )
          throw new Error("unsafe_payment_url");
        return result;
      }),
  });
}

/** Confirma o upgrade: a Edge do checkout gera o PIX avulso do proporcional. */
export function usePatientPlanUpgrade(contractId: string | null) {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  const intentKeys = useRef(new Map<string, string>());
  return useMutation({
    retry: false,
    mutationFn: async (input: {
      planCode: PatientPlanCode;
      expectedProrataCents: number;
    }): Promise<PatientPlanUpgradeResult> => {
      const intent = `${user?.id ?? "anonymous"}:${contractId}:${input.planCode}:${input.expectedProrataCents}`;
      const idempotencyKey = intentKeys.current.get(intent) ?? crypto.randomUUID();
      intentKeys.current.set(intent, idempotencyKey);
      try {
        const result = await patientDataRequest<PatientPlanUpgradeResult>(
          "function",
          "eva-patient-plan-checkout",
          {
            upgrade_contract_id: contractId,
            plan_code: input.planCode,
            expected_prorata_cents: input.expectedProrataCents,
            idempotency_key: idempotencyKey,
          },
        );
        if (
          !result ||
          !["DRAFT_PREPARED", "CREATED", "IN_PROGRESS", "UNKNOWN", "REVIEW"].includes(
            result.status,
          ) ||
          result.benefitActivated !== false ||
          typeof result.upgradeId !== "string"
        )
          throw new Error("plan_upgrade_failed");
        if (result.paymentUrl !== null && !isSafePatientPaymentUrl(result.paymentUrl))
          throw new Error("unsafe_payment_url");
        return { ...result, pix: result.status === "CREATED" ? safePatientPix(result.pix) : null };
      } catch (error) {
        if (error instanceof Error && /^patient_[a-z0-9_]{3,80}$/.test(error.message))
          throw new Error(error.message);
        throw new Error("plan_upgrade_failed");
      }
    },
    onSettled: () =>
      void queryClient.invalidateQueries({ queryKey: upgradeKey(user?.id, contractId) }),
  });
}

/** Plano anual com 20% de desconto (20261024270600), atrás de eva.patient_plan_annual. */
export type PatientPlanAnnualOption = {
  planCode: PatientPlanCode;
  kind: "PURCHASE" | "RENEWAL";
  totalLives: number;
  monthlyCents: number;
  annualCents: number;
  savingsCents: number;
  prorataCents: number;
  totalCents: number;
  blockStart: string;
  blockEnd: string;
  allowed: boolean;
  reason: "PAYMENT_REQUIRED" | "UPGRADE_PENDING" | "SUBSCRIPTION_UNAVAILABLE" | null;
};
export type PatientPlanAnnualContext =
  | { enabled: false; externalEffects: false }
  | {
      enabled: true;
      currentPlanCode: PatientPlanCode;
      today: string;
      options: PatientPlanAnnualOption[];
      pending: {
        annualId: string;
        kind: "PURCHASE" | "RENEWAL";
        toPlanCode: PatientPlanCode;
        totalCents: number;
        blockStart: string;
        blockEnd: string;
        paymentUrl: string | null;
      } | null;
      externalEffects: false;
    };
export type PatientPlanAnnualResult = {
  status: "DRAFT_PREPARED" | "CREATED" | "IN_PROGRESS" | "UNKNOWN" | "REVIEW";
  annualId: string;
  totalCents: number;
  paymentUrl: string | null;
  pix?: PatientPix | null;
  benefitActivated: false;
};

const annualKey = (userId: string | undefined, contractId: string | null) => [
  "eva-patient-plan-annual",
  userId,
  contractId,
];

export function usePatientPlanAnnualContext(contractId: string | null) {
  const { user } = useAuth();
  return useQuery({
    queryKey: annualKey(user?.id, contractId),
    enabled: Boolean(user?.id && contractId),
    retry: false,
    queryFn: () =>
      patientDataRequest<PatientPlanAnnualContext>("rpc", "eva_patient_plan_annual_context", {
        p_contract_id: contractId,
      }).then((result) => {
        if (!result || result.externalEffects !== false || typeof result.enabled !== "boolean")
          throw new Error("plan_annual_context_invalid");
        if (
          result.enabled &&
          result.pending?.paymentUrl &&
          !isSafePatientPaymentUrl(result.pending.paymentUrl)
        )
          throw new Error("unsafe_payment_url");
        return result;
      }),
  });
}

/** Confirma o anual sobre o contrato: a Edge do checkout gera o PIX único. */
export function usePatientPlanAnnual(contractId: string | null) {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  const intentKeys = useRef(new Map<string, string>());
  return useMutation({
    retry: false,
    mutationFn: async (input: {
      planCode: PatientPlanCode;
      expectedTotalCents: number;
    }): Promise<PatientPlanAnnualResult> => {
      const intent = `${user?.id ?? "anonymous"}:${contractId}:${input.planCode}:${input.expectedTotalCents}`;
      const idempotencyKey = intentKeys.current.get(intent) ?? crypto.randomUUID();
      intentKeys.current.set(intent, idempotencyKey);
      try {
        const result = await patientDataRequest<PatientPlanAnnualResult>(
          "function",
          "eva-patient-plan-checkout",
          {
            annual_contract_id: contractId,
            plan_code: input.planCode,
            expected_total_cents: input.expectedTotalCents,
            idempotency_key: idempotencyKey,
          },
        );
        if (
          !result ||
          !["DRAFT_PREPARED", "CREATED", "IN_PROGRESS", "UNKNOWN", "REVIEW"].includes(
            result.status,
          ) ||
          result.benefitActivated !== false ||
          typeof result.annualId !== "string"
        )
          throw new Error("plan_annual_failed");
        if (result.paymentUrl !== null && !isSafePatientPaymentUrl(result.paymentUrl))
          throw new Error("unsafe_payment_url");
        return { ...result, pix: result.status === "CREATED" ? safePatientPix(result.pix) : null };
      } catch (error) {
        if (error instanceof Error && /^patient_[a-z0-9_]{3,80}$/.test(error.message))
          throw new Error(error.message);
        throw new Error("plan_annual_failed");
      }
    },
    onSettled: () =>
      void queryClient.invalidateQueries({ queryKey: annualKey(user?.id, contractId) }),
  });
}
