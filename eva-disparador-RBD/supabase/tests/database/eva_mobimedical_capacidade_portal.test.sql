-- 20261023200000_eva_mobimedical_capacidade_portal: synthetic, rolled back, no provider effect.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Structure: same privileges, plpgsql, index present ────────────────────────────────────
select extensions.ok(
  exists (
    select 1 from pg_indexes
    where schemaname = 'private' and indexname = 'eva_finance_asaas_inbox_payment_id_idx'
      and indexdef like '%(empresa_id, account_ref, ((normalized_event ->> ''paymentId''::text)))%'
  ),
  'Asaas inbox has the paymentId lookup index used by the reversal check'
);

select extensions.ok(
  exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'eva_event_ledger_causation_idx')
  and exists (select 1 from pg_indexes where schemaname = 'private' and indexname = 'eva_finance_checkout_intents_contract_idx'),
  'ledger causation_id and checkout intent contract_id lookups are indexed'
);

select extensions.ok(
  (select bool_and(p.prosecdef and p.proconfig = array['search_path=""'] and l.lanname = 'plpgsql'
     and p.provolatile = 's')
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace join pg_language l on l.oid = p.prolang
   where n.nspname = 'private'
     and p.proname in ('eva_patient_plan_current_offer_id', 'eva_patient_plan_financial_state_base')),
  'both functions stay SECURITY DEFINER, STABLE, empty search_path, now plpgsql'
);

select extensions.ok(
  not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    cross join (values ('anon'), ('authenticated'), ('service_role')) r(role)
    where n.nspname = 'private'
      and p.proname in ('eva_patient_plan_current_offer_id', 'eva_patient_plan_financial_state_base')
      and has_function_privilege(r.role, p.oid, 'EXECUTE')
  ),
  'no browser or service role gained EXECUTE'
);

-- ── Behaviour: holder and dependent still find the contract ───────────────────────────────
set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('28000000-0000-4000-8000-0000000000c1', 'Capacidade A', 'capacidade-a', true);
insert into public.eva_products(id, code, name, status) values
  ('38000000-0000-4000-8000-0000000000c1', 'CAPACIDADE_TESTE', 'Produto teste', 'active')
on conflict do nothing;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name) values
  ('48000000-0000-4000-8000-0000000000a1', '28000000-0000-4000-8000-0000000000c1',
   '58000000-0000-4000-8000-000000000001', '58000000-0000-4000-8000-000000000002', 'Titular'),
  ('48000000-0000-4000-8000-0000000000a2', '28000000-0000-4000-8000-0000000000c1',
   '58000000-0000-4000-8000-000000000001', '58000000-0000-4000-8000-000000000002', 'Dependente'),
  ('48000000-0000-4000-8000-0000000000a3', '28000000-0000-4000-8000-0000000000c1',
   '58000000-0000-4000-8000-000000000001', '58000000-0000-4000-8000-000000000002', 'Sem plano');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name) values
  ('68000000-0000-4000-8000-0000000000c1', '28000000-0000-4000-8000-0000000000c1', 'person', 'Titular');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status,
  gross_amount_cents, commercial_snapshot, created_at) values
  ('78000000-0000-4000-8000-0000000000c1', '28000000-0000-4000-8000-0000000000c1',
   '68000000-0000-4000-8000-0000000000c1', '48000000-0000-4000-8000-0000000000a1', 'CAP-1', 'active', 5990,
   jsonb_build_object('patientPlan', jsonb_build_object('planCode', 'DUAL', 'totalLives', 2),
     'offer', jsonb_build_object('sale_product_id', '38000000-0000-4000-8000-0000000000c1')), now());
insert into private.eva_patient_plan_slots(id, contract_id, empresa_id, product_id, holder_client_id, slot_no,
  cpf_sha256, claimed_user_id, beneficiary_client_id) values
  ('88000000-0000-4000-8000-0000000000c1', '78000000-0000-4000-8000-0000000000c1',
   '28000000-0000-4000-8000-0000000000c1', '38000000-0000-4000-8000-0000000000c1',
   '48000000-0000-4000-8000-0000000000a1', 1, repeat('a', 64),
   '18000000-0000-4000-8000-0000000000c2', '48000000-0000-4000-8000-0000000000a2');
insert into public.eva_client_relationships(empresa_id, product_id, responsible_client_id, beneficiary_client_id,
  relationship_type, status, valid_from, metadata) values
  ('28000000-0000-4000-8000-0000000000c1', '38000000-0000-4000-8000-0000000000c1',
   '48000000-0000-4000-8000-0000000000a1', '48000000-0000-4000-8000-0000000000a2', 'DEPENDENT', 'ACTIVE',
   now() - interval '1 day', jsonb_build_object('patientPlanContractId', '78000000-0000-4000-8000-0000000000c1'));
set local session_replication_role = origin;

select extensions.is(
  private.eva_patient_plan_financial_state_base('28000000-0000-4000-8000-0000000000c1',
    '38000000-0000-4000-8000-0000000000c1', '48000000-0000-4000-8000-0000000000a1') ->> 'contractId',
  '78000000-0000-4000-8000-0000000000c1',
  'holder (source lead) finds the contract'
);

select extensions.is(
  private.eva_patient_plan_financial_state_base('28000000-0000-4000-8000-0000000000c1',
    '38000000-0000-4000-8000-0000000000c1', '48000000-0000-4000-8000-0000000000a2') ->> 'role',
  'dependent',
  'dependent (claimed slot + active relationship) finds the same contract as dependent'
);

select extensions.ok(
  private.eva_patient_plan_financial_state_base('28000000-0000-4000-8000-0000000000c1',
    '38000000-0000-4000-8000-0000000000c1', '48000000-0000-4000-8000-0000000000a3') ->> 'contractId' is null,
  'a client without plan or slot finds no contract'
);

-- A slot without the DEPENDENT relationship is still not enough (original predicate kept).
update public.eva_client_relationships set status = 'SUSPENDED'
where beneficiary_client_id = '48000000-0000-4000-8000-0000000000a2';
select extensions.ok(
  private.eva_patient_plan_financial_state_base('28000000-0000-4000-8000-0000000000c1',
    '38000000-0000-4000-8000-0000000000c1', '48000000-0000-4000-8000-0000000000a2') ->> 'contractId' is null,
  'a dependent whose relationship is not active finds no contract'
);

select extensions.ok(
  private.eva_patient_plan_current_offer_id('28000000-0000-4000-8000-0000000000c1',
    '38000000-0000-4000-8000-0000000000c1', 'FAMILY') is null,
  'no approved catalogue term means no current offer'
);

select * from extensions.finish();
rollback;
