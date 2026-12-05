const snapshot = {
  snapshotClass: "EVA_CLIENT_HEALTH",
  empresaId: "fixture-company",
  productId: "fixture-product",
  beneficiaryClientId: "fixture-patient",
  responsibleClientId: "fixture-patient",
  accessRole: "HOLDER",
  canViewPayments: true,
  relationships: [1, 2, 3].map((n) => ({ beneficiary_client_id: "fixture-dependent-" + n })),
  entitlements: [{ status: "ACTIVE" }],
  appointmentRequests: [],
  appointments: [],
  externalEffects: false,
};
export const supabase = {
  rpc: async (name: string, args?: Record<string, unknown>) => ({
    error: null,
    data:
      name === "eva_clinic_patient_self_context"
        ? {
            contexts: [
              {
                empresaId: "fixture-company",
                productId: "fixture-product",
                beneficiaryClientId: "fixture-patient",
              },
            ],
            externalEffects: false,
          }
        : name === "eva_clinic_patient_readiness"
          ? {
              status: "READY_TO_REQUEST",
              authLinked: true,
              identityPresent: true,
              providerVerified: true,
              canRequest: true,
              externalEffects: false,
            }
          : name === "eva_client_health_snapshot"
            ? {
                ...snapshot,
                beneficiaryClientId: args?.p_beneficiary_client_id || "fixture-patient",
              }
            : name === "eva_client_payment_snapshot"
              ? { snapshotClass: "EVA_CLIENT_PAYMENTS", open: [], paid: [], externalEffects: false }
              : { request: { status: "AWAITING_PROVIDER_RECHECK" } },
  }),
  functions: {
    invoke: async (name: string, { body }: { body: Record<string, unknown> }) => ({
      error: null,
      data:
        name === "eva-clinic-emergency-session"
          ? { ok: false, status: "IN_PROGRESS" }
          : {
              ok: true,
              result:
                body.action === "specialties"
                  ? [
                      { id: "1", name: "Psicologia" },
                      { id: "2", name: "Nutrição" },
                      { id: "3", name: "Cardiologia" },
                    ]
                  : body.action === "business_days"
                    ? ["2026-10-01"]
                    : body.action === "available_times"
                      ? ["10:00", "14:30"]
                      : [{ id: "7", name: "Profissional de demonstração", is_real: true }],
            },
    }),
  },
};
