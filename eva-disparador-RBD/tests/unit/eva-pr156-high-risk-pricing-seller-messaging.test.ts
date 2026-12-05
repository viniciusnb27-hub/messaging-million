import { describe, expect, it } from "vitest";
import {
  KnowledgeResolver,
  ORCHESTRATOR_KNOWLEDGE_SOURCES,
  SELLER_GOVERNANCE_CONFIGURATION_KEYS,
} from "../../src/config/orchestrator/knowledge";
import type { KnowledgeSource } from "../../src/lib/orchestrator/types";
import { EvaOrchestratorM0 } from "../../src/lib/orchestrator/engine";
import { evaluatePolicies } from "../../src/lib/orchestrator/policy-engine";
import {
  createExpansionOpportunity,
  dedupeInternalNotification,
  isCadenceDue,
  selectRoundRobinSeller,
  validateDispatch,
  validatePaymentConfirmation,
  validateSalesCommission,
  validateDistributionClose,
  validateEquitySplit,
  validateDebtOrigins,
  validateTaxBase,
  validateBusinessFinancing,
  validateSellerApproval,
  validateSellerCycle,
} from "../../src/lib/eva/high-risk-guards";

const resolver = new KnowledgeResolver();
const input = (message: string) => ({
  message,
  mode: "fake" as const,
  tenantId: "rule-test-tenant",
  conversationId: "rule-test-conversation",
  channel: "test" as const,
  source: { kind: "unit" },
  consent: { status: "not_required" as const },
  conversation: { state: "NEW" as const, visitedAgents: [], hopCount: 0 },
  metadata: {},
  now: "2026-08-20T12:00:00.000Z",
});
const functionalGap = (ruleId: string) =>
  it.skip(`${ruleId} [GAP_NO_EXECUTABLE_MECHANISM]`, () => {});

describe("PR156 high-risk pricing: executable runtime rules", () => {
  it("psychology_49_90_eligibility_scoped", () => {
    const source = resolver.resolve("psychology_price", "b2c", new Date("2026-08-20T12:00:00Z"));
    expect(source?.data).toMatchObject({ amountCents: 4990, includedWithoutCost: false });
    expect(source?.scope).toContain("b2c");
  });
  it("nutrition_price_unavailable_until_approved_source", () => {
    expect(resolver.resolve("nutrition_price", "b2c", new Date("2026-08-20T12:00:00Z"))).toBeNull();
  });
  it("return_30_days_only_when_clinically_recommended", () => {
    const source = resolver.resolve("return_policy", "b2c", new Date("2026-08-20T12:00:00Z"));
    expect(source?.data).toMatchObject({ freeUntilDays: 30, requiresClinicalRecommendation: true });
  });
  it("mobimedical_b2c_individual_39_90", () =>
    expect(resolver.resolve("b2c_individual_price", "b2c")?.data).toMatchObject({
      amountCents: 3990,
    }));
  it("mobimedical_b2c_dual_59_90", () =>
    expect(resolver.resolve("b2c_dual_price", "b2c")?.data).toMatchObject({
      amountCents: 5990,
      coveredPeople: 2,
    }));
  it("mobimedical_b2c_family_89_titular_plus_2", () =>
    expect(resolver.resolve("b2c_family_price", "b2c")?.data).toMatchObject({
      amountCents: 8990,
      coveredPeople: 3,
    }));
  it("mobimedical_b2b_combo_49_90", () =>
    expect(resolver.resolve("b2b_combo_price", "enterprise")?.data).toMatchObject({
      amountCents: 4990,
      offerBindingRequired: true,
    }));
  it("mobimedical_nr1_only_29_90", () =>
    expect(resolver.resolve("b2b_nr1_price", "enterprise")?.data).toMatchObject({
      amountCents: 2990,
      offerBindingRequired: true,
    }));
  it("scale_prices_require_exact_offer_binding", () =>
    expect(resolver.resolve("b2b_scale_prices", "enterprise")?.data).toMatchObject({
      offerBindingRequired: true,
    }));
  it("[HIGH_RISK:trial_one_pa_consultation_and_offer_source_for_duration] allows exactly one PA consultation from an approved offer in fake mode", () => {
    const orchestrator = new EvaOrchestratorM0({ idFactory: () => "trial-trace" });
    const result = orchestrator.run({
      ...input("quero iniciar trial"),
      conversation: { state: "NEW", visitedAgents: [], hopCount: 0, segment: "b2c" },
      metadata: { trialConsultationCount: 0, userConfirmed: true },
    });
    expect(result.decision).toMatchObject({
      intent: "trial",
      selectedAgent: "eva_b2c_sales",
      action: "respond",
      nextState: "ACTION_PENDING",
    });
    expect(result.decision.sourceRefs).toContainEqual(
      expect.objectContaining({ sourceId: "mobi-trial-pa-approved" }),
    );
    expect(result.toolResults).toContainEqual(
      expect.objectContaining({
        tool: "sales.trial.activate.fake",
        status: "simulated",
        output: expect.objectContaining({ externalEffect: false }),
      }),
    );

    const consumed = orchestrator.run({
      ...input("quero iniciar trial"),
      conversation: { state: "NEW", visitedAgents: [], hopCount: 0, segment: "b2c" },
      metadata: { trialConsultationCount: 1 },
    });
    expect(consumed.decision).toMatchObject({ action: "block", terminal: true });
    expect(consumed.decision.reasonCodes).toContain("TRIAL_LIMIT_REACHED");
  });
  it("[HIGH_RISK:standalone_consultation_prepaid] blocks unpaid standalone appointments and only simulates a reconciled one", () => {
    const orchestrator = new EvaOrchestratorM0({ idFactory: () => "standalone-trace" });
    const unpaid = orchestrator.run({
      ...input("quero uma consulta avulsa"),
      conversation: { state: "NEW", visitedAgents: [], hopCount: 0, segment: "b2c" },
    });
    expect(unpaid.decision).toMatchObject({ action: "block", terminal: true });
    expect(unpaid.decision.reasonCodes).toContain("STANDALONE_PREPAYMENT_REQUIRED");

    const paid = orchestrator.run({
      ...input("quero uma consulta avulsa"),
      conversation: { state: "NEW", visitedAgents: [], hopCount: 0, segment: "b2c" },
      metadata: { reconciledPrepayment: true, userConfirmed: true },
    });
    expect(paid.decision).toMatchObject({
      selectedAgent: "eva_access_scheduling",
      action: "respond",
      nextState: "ACTION_PENDING",
    });
    expect(paid.toolResults).toContainEqual(
      expect.objectContaining({
        tool: "clinic.appointment.create.fake",
        status: "simulated",
        output: expect.objectContaining({ externalEffect: false }),
      }),
    );
  });
  it("[HIGH_RISK:checkout_requires_offer_identity_product_company_legal_entity_amount_purpose_idempotency] rejects incomplete checkout and produces no money effect", () => {
    const offer = resolver.resolve("b2c_individual_price", "b2c", new Date("2026-08-20"));
    const orchestrator = new EvaOrchestratorM0({ idFactory: () => "checkout-trace" });
    const rejected = orchestrator.run({
      ...input("quero gerar checkout"),
      conversation: { state: "NEW", visitedAgents: [], hopCount: 0, segment: "b2c" },
      metadata: { checkout: {} },
    });
    expect(rejected.decision).toMatchObject({ action: "block", terminal: true });
    expect(rejected.decision.reasonCodes).toContain("CHECKOUT_GOVERNANCE_REQUIRED");

    const accepted = orchestrator.run({
      ...input("quero gerar checkout"),
      conversation: { state: "NEW", visitedAgents: [], hopCount: 0, segment: "b2c" },
      metadata: {
        userConfirmed: true,
        checkout: {
          offerId: "offer-b2c-individual",
          offerSourceId: offer?.sourceId,
          offerSourceVersion: offer?.version,
          customerId: "customer-1",
          productId: "mobimedical-b2c-individual",
          empresaId: "empresa-1",
          legalEntityId: "legal-entity-1",
          amountCents: offer?.data.amountCents,
          purpose: "subscription",
          idempotencyKey: "checkout:customer-1:offer-b2c-individual",
        },
      },
    });
    expect(accepted.decision).toMatchObject({
      selectedAgent: "eva_b2c_sales",
      action: "respond",
      nextState: "ACTION_PENDING",
    });
    expect(accepted.toolResults).toContainEqual(
      expect.objectContaining({
        tool: "sales.checkout.create.fake",
        status: "simulated",
        output: expect.objectContaining({
          externalEffect: false,
          paymentStatus: "pending_reconciliation",
        }),
      }),
    );
  });
  it("payment_confirmation_requires_reconciled_receipt", () =>
    expect(validatePaymentConfirmation({ reconciledReceipt: false }).allowed).toBe(false));
});

describe("PR156 high-risk finance: internal fail-closed rules", () => {
  it("[HIGH_RISK:sales_commission_real_off] accrues only after reconciliation and never pays externally", () => {
    expect(
      validateSalesCommission({ reconciledPayment: false, externalEffectGo: false }),
    ).toMatchObject({ allowed: false });
    expect(
      validateSalesCommission({ reconciledPayment: true, externalEffectGo: true }),
    ).toMatchObject({ allowed: false });
    expect(
      validateSalesCommission({ reconciledPayment: true, externalEffectGo: false }),
    ).toMatchObject({ allowed: true });
  });
  it("[HIGH_RISK:distribution_requires_close_reconciliation_tax_obligations_reserve_debt_maker_checker] distribution is internal-only and gated", () => {
    expect(
      validateDistributionClose({
        closeReconciled: false,
        taxReserveReady: true,
        debtReserveReady: true,
        makerCheckerApproved: true,
        externalEffectGo: false,
      }).allowed,
    ).toBe(false);
    expect(
      validateDistributionClose({
        closeReconciled: true,
        taxReserveReady: true,
        debtReserveReady: true,
        makerCheckerApproved: true,
        externalEffectGo: true,
      }).allowed,
    ).toBe(false);
    expect(
      validateDistributionClose({
        closeReconciled: true,
        taxReserveReady: true,
        debtReserveReady: true,
        makerCheckerApproved: true,
        externalEffectGo: false,
      }).allowed,
    ).toBe(true);
  });
  it("[HIGH_RISK:yatta_equity_ederson_75_daniel_25] accepts only the governed equity split", () => {
    expect(validateEquitySplit({ edersonPercent: 75, danielPercent: 25 }).allowed).toBe(true);
    expect(validateEquitySplit({ edersonPercent: 50, danielPercent: 50 }).allowed).toBe(false);
  });
  it("[HIGH_RISK:mobipedidos_debt_to_yatta_10000_5000_each_origin] registers only the governed debt origins", () => {
    expect(
      validateDebtOrigins({
        totalCents: 1000000,
        michaelCents: 500000,
        otherOriginCents: 500000,
        externalEffectGo: false,
      }).allowed,
    ).toBe(true);
    expect(
      validateDebtOrigins({
        totalCents: 1000000,
        michaelCents: 1000000,
        otherOriginCents: 0,
        externalEffectGo: false,
      }).allowed,
    ).toBe(false);
  });
  it("[HIGH_RISK:michael_accounting_tax_base_pending_fail_closed] keeps pending tax base and external effects off", () => {
    expect(validateTaxBase({ sourceApproved: false, externalEffectGo: false }).allowed).toBe(false);
    expect(validateTaxBase({ sourceApproved: true, externalEffectGo: true }).allowed).toBe(false);
  });
  it("[HIGH_RISK:business_financing_40000_pending_fail_closed] keeps financing as approved internal scenario only", () => {
    expect(
      validateBusinessFinancing({
        amountCents: 4000000,
        sourceApproved: false,
        makerCheckerApproved: false,
        externalEffectGo: false,
      }).allowed,
    ).toBe(false);
    expect(
      validateBusinessFinancing({
        amountCents: 4000000,
        sourceApproved: true,
        makerCheckerApproved: true,
        externalEffectGo: true,
      }).allowed,
    ).toBe(false);
    expect(
      validateBusinessFinancing({
        amountCents: 4000000,
        sourceApproved: true,
        makerCheckerApproved: true,
        externalEffectGo: false,
      }).allowed,
    ).toBe(true);
  });
});

describe("PR156 high-risk seller/CRM and messaging: executable policy rules", () => {
  it("seller_discount_supervision_required", () => {
    const current = input("preciso de desconto");
    const result = evaluatePolicies(
      current,
      {
        intent: "discount",
        segment: "b2c",
        confidence: 1,
        riskCodes: ["DISCOUNT_APPROVAL"],
        reasonCodes: [],
      },
      resolver,
    );
    expect(result.requiredApproval).toBe("supervisao_comercial");
    expect(result.requestedTools).toContain("supervision.approval.request.fake");
  });
  it("seller_self_registration_requires_approval", () => {
    const orchestrator = new EvaOrchestratorM0({ idFactory: () => "seller-onboarding-trace" });
    const pending = orchestrator.run({
      ...input("quero fazer meu cadastro de vendedor"),
      source: { kind: "unit", sellerId: "seller-1" },
    });
    expect(pending.decision.intent).toBe("seller_onboarding");
    expect(pending.decision.action).toBe("handoff");
    expect(pending.decision.requiredApproval).toBe(
      SELLER_GOVERNANCE_CONFIGURATION_KEYS.defaultSupervisorId,
    );
    expect(pending.decision.requestedTools).toContain("supervision.approval.request.fake");

    const selfApproved = orchestrator.run({
      ...input("quero fazer meu cadastro de vendedor"),
      source: { kind: "unit", sellerId: "seller-1" },
      metadata: { approvedBy: "seller-1" },
    });
    expect(selfApproved.decision.intent).toBe("seller_onboarding");
    expect(selfApproved.decision.action).toBe("block");
    expect(selfApproved.decision.requestedTools).toEqual([]);
  });
  it("campaign_approval_hard_stop", () => {
    const current = input("executar campanha agora");
    const result = evaluatePolicies(
      current,
      {
        intent: "campaign_execution",
        segment: "unknown",
        confidence: 1,
        riskCodes: ["CAMPAIGN_GOVERNANCE"],
        reasonCodes: [],
      },
      resolver,
    );
    expect(result.action).toBe("block");
    expect(result.policiesApplied).toContain("POL-170-CAMPAIGN-GOVERNANCE");
  });
  it("optout_global_immediate", () => {
    const current = input("quero cancelar e sair de todas as comunicações");
    const result = evaluatePolicies(
      current,
      {
        intent: "opt_out",
        segment: "unknown",
        confidence: 1,
        riskCodes: ["OPT_OUT"],
        reasonCodes: [],
      },
      resolver,
    );
    expect(result.action).toBe("block");
    expect(result.requestedTools).toContain("consent.suppress.fake");
  });
  it("human_request_immediate_handoff_with_summary_queue_sla_audit", () => {
    const current = input("quero falar com uma pessoa");
    const result = evaluatePolicies(
      current,
      {
        intent: "human",
        segment: "unknown",
        confidence: 1,
        riskCodes: ["HUMAN_REQUEST"],
        reasonCodes: [],
      },
      resolver,
    );
    expect(result.action).toBe("handoff");
    expect(result.requestedTools).toContain("handoff.request.fake");
  });
  it("[HIGH_RISK:seller_default_juliana_configurable_not_hardcoded_pii] resolves the default team from a non-PII governed configuration source", () => {
    const sellerGovernance = resolver.resolve("seller_governance", "unknown");
    expect(sellerGovernance?.data).toMatchObject({
      defaultTeamConfigKey: SELLER_GOVERNANCE_CONFIGURATION_KEYS.defaultTeamId,
      defaultSupervisorConfigKey: SELLER_GOVERNANCE_CONFIGURATION_KEYS.defaultSupervisorId,
    });
    expect(JSON.stringify(sellerGovernance?.data).toLowerCase()).not.toContain("juliana");

    const overriddenGovernance: KnowledgeSource = {
      ...sellerGovernance!,
      version: "2026.08.20.1",
      data: {
        ...sellerGovernance!.data,
        defaultTeamConfigKey: "seller.default_team_id.staging",
      },
    };
    const configuredResolver = new KnowledgeResolver([
      ...ORCHESTRATOR_KNOWLEDGE_SOURCES,
      overriddenGovernance,
    ]);
    expect(configuredResolver.resolve("seller_governance", "unknown")?.data).toMatchObject({
      defaultTeamConfigKey: "seller.default_team_id.staging",
    });

    const result = new EvaOrchestratorM0({
      knowledge: configuredResolver,
      idFactory: () => "seller-config-trace",
    }).run(input("quero fazer meu cadastro de vendedor"));
    expect(result.decision.sourceRefs).toContainEqual(
      expect.objectContaining({
        sourceId: "mobi-seller-governance-approved",
        version: "2026.08.20.1",
      }),
    );
    expect(result.response.responseText.toLowerCase()).not.toContain("juliana");
  });
  it("seller_self_approval_forbidden", () =>
    expect(
      validateSellerApproval({ requestedBy: "seller", approvedBy: "seller", status: "approved" })
        .allowed,
    ).toBe(false));
  it("seller_round_robin_presence_capacity_sla", () =>
    expect(
      selectRoundRobinSeller([
        { id: "a", active: true, capacityAvailable: true },
        { id: "b", active: false, capacityAvailable: true },
      ]),
    ).toBe("a"));
  it("seller_pj_cycle_mon_sun_close_mon_pay_wed", () =>
    expect(
      validateSellerCycle({ regime: "PJ", closeDay: "MONDAY", payDay: "WEDNESDAY" }).allowed,
    ).toBe(true));
  it("seller_clt_monthly_fifth_business_day", () =>
    expect(
      validateSellerCycle({ regime: "CLT", closeDay: "MONTH_END", payDay: "FIFTH_BUSINESS_DAY" })
        .allowed,
    ).toBe(true));
  it("customer_cs_cadence_d1_d7_d30_quarterly", () =>
    expect(isCadenceDue({ event: "D7", elapsedDays: 7 })).toBe(true));
  it("expansion_creates_new_opportunity", () =>
    expect(
      createExpansionOpportunity({ existingOpportunityId: "opp-1", expansionRequested: true })
        .created,
    ).toBe(true));
  it("dispatch_unknown_no_blind_retry", () =>
    expect(
      validateDispatch({ effectGo: true, deliveryStatus: "UNKNOWN", provider: "provider" }).allowed,
    ).toBe(false));
  it("mass_send_real_off_without_go", () =>
    expect(
      validateDispatch({ effectGo: false, deliveryStatus: "DELIVERED", provider: "provider" })
        .allowed,
    ).toBe(false));
  it("one_provider_independent_dispatch_abstraction", () =>
    expect(
      validateDispatch({ effectGo: true, deliveryStatus: "DELIVERED", provider: "provider" })
        .allowed,
    ).toBe(true));
  it("clevel_internal_notification_center_actionable_deduped", () =>
    expect(dedupeInternalNotification({ key: "n-1", seenKeys: new Set(["n-1"]) }).allowed).toBe(
      false,
    ));
});
