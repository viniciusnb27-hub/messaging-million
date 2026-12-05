begin;
create extension if not exists pgtap with schema extensions;
select plan(10);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'a1565000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'miguel-factory@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
) on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values (
  'a1565000-0000-0000-0000-000000000001',
  'Miguel Factory C-Level', 'miguel-factory@example.test', true
) on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values (
  'a1565000-0000-0000-0000-000000000101', 'Miguel Factory Proof', 'miguel-factory-proof', true
) on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values (
  'a1565000-0000-0000-0000-000000000101',
  'a1565000-0000-0000-0000-000000000001',
  'admin', '{}'::jsonb, true
) on conflict (empresa_id, user_id) do update set active = true;

insert into private.eva_user_capability_overrides (
  empresa_id, user_id, capability, effect, scope, reason
) values (
  'a1565000-0000-0000-0000-000000000101',
  'a1565000-0000-0000-0000-000000000001',
  'orchestration.read', 'grant', '{}'::jsonb, 'Miguel Agent Factory pgTAP proof'
) on conflict (empresa_id, user_id, capability) do update
  set effect = excluded.effect, scope = excluded.scope, reason = excluded.reason;

select has_function(
  'private',
  'eva_validate_finance_miguel_agent_version',
  array['text','text','text','text','jsonb','text[]','text[]','boolean'],
  'Miguel canonical Agent Factory profile validator exists'
);

select ok(
  position('p_customer_facing then' in pg_get_functiondef(
    'private.eva_validate_finance_miguel_agent_version(text,text,text,text,jsonb,text[],text[],boolean)'::regprocedure
  )) > 0,
  'Miguel cannot be created customer-facing'
);

select ok(
  position('eva_eden_agent_context_snapshot' in pg_get_functiondef(
    'private.eva_validate_finance_miguel_agent_version(text,text,text,text,jsonb,text[],text[],boolean)'::regprocedure
  )) > 0
  and position('eva_financial_context_snapshot' in pg_get_functiondef(
    'private.eva_validate_finance_miguel_agent_version(text,text,text,text,jsonb,text[],text[],boolean)'::regprocedure
  )) > 0,
  'Miguel only accepts governed read context tools'
);

select ok(
  position('externalMoneyEffects' in pg_get_functiondef(
    'private.eva_validate_finance_miguel_agent_version(text,text,text,text,jsonb,text[],text[],boolean)'::regprocedure
  )) > 0
  and position('simulationMayBecomeActual' in pg_get_functiondef(
    'private.eva_validate_finance_miguel_agent_version(text,text,text,text,jsonb,text[],text[],boolean)'::regprocedure
  )) > 0,
  'Miguel rejects money effects and simulation-to-actual escalation'
);

select ok(
  position('eva_validate_finance_miguel_agent_version' in pg_get_functiondef(
    'public.eva_agent_version_create(uuid,uuid,text,text,text,text,text,jsonb,text[],text[],boolean)'::regprocedure
  )) > 0,
  'Agent Factory creation invokes Miguel validator for the canonical agent key'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"a1565000-0000-0000-0000-000000000001","role":"authenticated"}', true
);
set local role authenticated;

select is(
  (
    public.eva_agent_version_create(
      'a1565000-0000-0000-0000-000000000101',
      null,
      'eva_finance_miguel',
      'Miguel — Agente Financeiro da EVA',
      null,
      'sha256:4b5922063a6e7194a45c44eb4087dd7fea26baac486ab6e6d0c9395dc1e3e883',
      'docs/eden/EDEN-EVA-FINANCE-MAXIMUM-COMPLETENESS-PR156-20260820.md#identidade-canônica-do-agente-financeiro',
      '{
        "templateVersion": 1,
        "identity": {
          "displayName": "Miguel",
          "officialTitle": "Miguel — Agente Financeiro da EVA",
          "identityStatus": "APPROVED",
          "classification": "EVA_INTERNAL_FINANCE_SPECIALIST"
        },
        "runtime": {
          "bindingStatus": "PENDING_VERSIONED_AGENT_FACTORY_PUBLICATION",
          "allowedModes": ["READ","ANALYZE","EXPLAIN","PLAN","FORECAST","SIMULATE","RECOMMEND","PREPARE_APPROVAL"],
          "forbiddenActions": ["FINANCIAL_POSTING","PAYMENT","PIX","TED","PAYOUT","SETTLEMENT","PROFIT_DISTRIBUTION","SELF_APPROVAL","SIMULATION_TO_ACTUAL","FORECAST_TO_ACTUAL","UNAPPROVED_RULE_OR_PRICE_CHANGE","CLINICAL_INDIVIDUAL_DATA_USE"],
          "customerFacing": false,
          "externalMoneyEffects": false,
          "authorities": {
            "actuals": "FINANCE_V11",
            "rules": "EDEN",
            "planning": "EVA_FINANCIAL_INTELLIGENCE",
            "calculation": "DETERMINISTIC_FINANCIAL_ENGINES",
            "sensitiveApproval": "HUMAN_AUTHORIZED_MAKER_CHECKER"
          },
          "dataBoundary": {
            "clinicalIndividualDataAllowed": false,
            "simulationMayBecomeActual": false,
            "recommendationMayAuthorizeMoney": false
          }
        }
      }'::jsonb,
      array['finance.management.read','finance.planning.read'],
      array['eva_eden_agent_context_snapshot','eva_financial_context_snapshot'],
      false
    ) ->> 'externalEffects'
  )::boolean,
  false,
  'canonical Miguel Agent Factory creation produces a local-only version with external effects off'
);
reset role;

select is(
  (select lifecycle_status from public.eva_agent_versions
   where empresa_id = 'a1565000-0000-0000-0000-000000000101' and agent_key = 'eva_finance_miguel'),
  'DRAFT',
  'Miguel creation is versioned but does not activate a runtime binding'
);

select is(
  (select customer_effect_allowed from public.eva_agent_versions
   where empresa_id = 'a1565000-0000-0000-0000-000000000101' and agent_key = 'eva_finance_miguel'),
  false,
  'Miguel version creation does not authorize any customer effect'
);

select is(
  (select payload ->> 'externalEffects' from public.eva_event_ledger
   where empresa_id = 'a1565000-0000-0000-0000-000000000101'
     and event_type = 'automation.agent_version.created'
   order by occurred_at desc limit 1),
  'false',
  'Miguel version creation emits an auditable internal-only event'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"a1565000-0000-0000-0000-000000000001","role":"authenticated"}', true
);
set local role authenticated;
select throws_ok(
  $$select public.eva_agent_version_create(
    'a1565000-0000-0000-0000-000000000101', null, 'eva_finance_miguel',
    'Miguel — Agente Financeiro da EVA', 'live-money-model',
    'sha256:4b5922063a6e7194a45c44eb4087dd7fea26baac486ab6e6d0c9395dc1e3e883',
    'docs/eden/EDEN-EVA-FINANCE-MAXIMUM-COMPLETENESS-PR156-20260820.md#identidade-canônica-do-agente-financeiro',
    '{}'::jsonb, array['finance.management.read','finance.planning.read'],
    array['eva_eden_agent_context_snapshot','eva_financial_context_snapshot'], false)$$,
  '22023',
  'Invalid canonical Miguel Agent Factory profile',
  'Miguel rejects a non-canonical model/runtime version instead of silently creating it'
);
reset role;

select * from finish();
rollback;
