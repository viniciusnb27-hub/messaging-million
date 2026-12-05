---
id: EDEN-EVA-FULL-EDEN-W0-FACT-PACK
status: CAPTURED_WITH_MIGRATION_RECONCILIATION_STOP
owner: Terra
---

# W0 Fact Pack — captura única

Preencher uma única vez no início do PREBUILD e compartilhar com todas as Lunas. Não repetir descoberta global sem evidência contraditória. Não incluir secrets, CPF completo, magic links ou conteúdo clínico.

```text
CURRENT_MAIN_SHA=
CURRENT_PREBUILD_HEAD_SHA=
CURRENT_PRODUCTION_SHA=
CURRENT_WEB_RELEASE=
CURRENT_SCHEDULER_RELEASE=
CURRENT_READYZ=
REMOTE_MIGRATION_HEADS=common=57;remote_only=148;remote_only_range=20260614134512..20260816230823;local_only=128;local_only_range=20260614134515..20260818235900;details=docs/eden/evidence/PR156-REMOTE-MIGRATION-RECONCILIATION-20260820.json
REMOTE_EDGE_INVENTORY_DIGEST=
REMOTE_EDGE_JWT_POLICY_DIGEST=
RLS_GRANTS_SECURITY_DEFINER_DIGEST=
CURRENT_EFFECT_FLAGS_DIGEST=
CURRENT_FINANCE_FLAGS_DIGEST=
CLINIC_CURRENT_CALLER_DIGEST=
CLINIC_CURRENT_SCHEMA_RLS_DIGEST=
CLINIC_CURRENT_PROVIDER_BOUNDARY_DIGEST=
CLINIC_CURRENT_APPOINTMENTS_DIGEST=
CLINIC_AGENT_CONFIG_COMPATIBILITY_DIGEST=
CLINIC_DIRECT_BROWSER_PROVIDER_CALL_COUNT=
CLINIC_PARALLEL_IDENTITY_AUTHORITY_COUNT=
FREE_MIGRATION_TIMESTAMPS=
H1_H7_PATH_OWNERSHIP_DIGEST=
FINAL_ROUTE_MAP_DIGEST=
```

## Clinic facts to classify without PII

- all callers of `agent_clinic_config` and Clinic credential RPCs;
- all callers of MobMedical/provider adapters;
- current `appointments` writers/readers/RLS/policies;
- whether any browser path can call provider directly or select provider credential fields;
- current client/customer identity authority and any historical patient-identity artifacts;
- current client portal/auth shell, if any;
- real provider/effect posture by environment, without calling provider or changing state.

## Stop conditions

- Auth/SSO drift material;
- remote migration history conflict;
- unexpected Edge authority;
- external effect enabled unexpectedly;
- Finance/CRM/Dispatch/MCP/Context/Product authority divergence;
- Clinic second identity/customer authority;
- Clinic provider secret/browser exposure;
- Clinic authority migration would break an unreconciled legacy caller;
- Clinic real effect unexpectedly enabled.

When complete set `status: CAPTURED` and reference evidence IDs/digests only; never paste secrets/PII/PHI.
