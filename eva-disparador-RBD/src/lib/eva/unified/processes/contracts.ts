export const PROCESS_IDS = {
  customerLifecycle: "lead-sale-active-customer",
  sellerCompensation: "seller-target-commission-payment",
  accountReconciliation: "account-approval-payment-reconciliation",
} as const;

export type ProcessId = (typeof PROCESS_IDS)[keyof typeof PROCESS_IDS];
export type Authority = "people" | "seller" | "supervisor" | "c_level";
export type Command =
  | "qualify_lead"
  | "convert_sale"
  | "activate_customer"
  | "set_target"
  | "calculate_commission"
  | "approve_commission"
  | "authorize_payment"
  | "approve_account"
  | "request_payment"
  | "reconcile_payment";

export const STATES = {
  customerLifecycle: ["lead", "sale", "active_customer", "closed"] as const,
  sellerCompensation: ["seller", "target", "commission", "payment", "closed"] as const,
  accountReconciliation: ["account", "approval", "payment", "reconciliation", "closed"] as const,
} as const;

export const AUTHORITIES: Readonly<Record<Authority, readonly Command[]>> = {
  people: ["qualify_lead", "activate_customer"],
  seller: ["qualify_lead", "convert_sale", "set_target"],
  supervisor: ["convert_sale", "approve_commission", "approve_account", "reconcile_payment"],
  c_level: [
    "qualify_lead",
    "convert_sale",
    "activate_customer",
    "set_target",
    "calculate_commission",
    "approve_commission",
    "authorize_payment",
    "approve_account",
    "request_payment",
    "reconcile_payment",
  ],
};

export const PROHIBITED_COMMANDS: Readonly<Record<Authority, readonly Command[]>> = {
  people: [
    "set_target",
    "calculate_commission",
    "approve_commission",
    "authorize_payment",
    "approve_account",
    "request_payment",
    "reconcile_payment",
  ],
  seller: [
    "calculate_commission",
    "approve_commission",
    "authorize_payment",
    "approve_account",
    "request_payment",
    "reconcile_payment",
  ],
  supervisor: ["set_target", "calculate_commission", "authorize_payment", "request_payment"],
  c_level: [],
};

export type Invariant =
  | "people_identity_is_separate_from_seller_authority"
  | "seller_cannot_approve_own_commission"
  | "payment_requires_approval"
  | "reconciliation_is_after_payment"
  | "supervisor_must_be_allowlisted"
  | "closed_process_is_immutable";

export const INVARIANTS: readonly Invariant[] = [
  "people_identity_is_separate_from_seller_authority",
  "seller_cannot_approve_own_commission",
  "payment_requires_approval",
  "reconciliation_is_after_payment",
  "supervisor_must_be_allowlisted",
  "closed_process_is_immutable",
];

export type AuthorizationContext = {
  authority: Authority;
  actorId: string;
  supervisorAllowlist?: readonly string[];
  sellerId?: string;
  processState?: string;
  approved?: boolean;
  paid?: boolean;
};

export type AuthorizationDecision = { allowed: boolean; reason: string };

export function authorize(command: Command, context: AuthorizationContext): AuthorizationDecision {
  if (!context.actorId) return { allowed: false, reason: "missing_actor" };
  if (
    context.authority === "supervisor" &&
    !context.supervisorAllowlist?.includes(context.actorId)
  ) {
    return { allowed: false, reason: "supervisor_not_allowlisted" };
  }
  if (PROHIBITED_COMMANDS[context.authority].includes(command)) {
    return { allowed: false, reason: "command_prohibited_for_authority" };
  }
  if (!AUTHORITIES[context.authority].includes(command)) {
    return { allowed: false, reason: "command_not_granted" };
  }
  if (command === "approve_commission" && context.sellerId === context.actorId) {
    return { allowed: false, reason: "seller_cannot_approve_own_commission" };
  }
  if (["authorize_payment", "request_payment"].includes(command) && context.approved !== true) {
    return { allowed: false, reason: "payment_requires_approval" };
  }
  if (command === "reconcile_payment" && context.paid !== true) {
    return { allowed: false, reason: "reconciliation_requires_payment" };
  }
  if (context.processState === "closed")
    return { allowed: false, reason: "closed_process_is_immutable" };
  return { allowed: true, reason: "authorized" };
}

export const PROCESS_CONTRACTS = {
  [PROCESS_IDS.customerLifecycle]: {
    states: STATES.customerLifecycle,
    transitions: [
      ["lead", "sale"],
      ["sale", "active_customer"],
      ["active_customer", "closed"],
    ] as const,
  },
  [PROCESS_IDS.sellerCompensation]: {
    states: STATES.sellerCompensation,
    transitions: [
      ["seller", "target"],
      ["target", "commission"],
      ["commission", "payment"],
      ["payment", "closed"],
    ] as const,
  },
  [PROCESS_IDS.accountReconciliation]: {
    states: STATES.accountReconciliation,
    transitions: [
      ["account", "approval"],
      ["approval", "payment"],
      ["payment", "reconciliation"],
      ["reconciliation", "closed"],
    ] as const,
  },
} as const;
