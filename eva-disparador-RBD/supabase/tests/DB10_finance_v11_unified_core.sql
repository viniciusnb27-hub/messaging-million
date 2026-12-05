begin;

select plan(20);

select ok(
  to_regclass('public.eva_finance_approval_requests') is not null,
  'finance approval queue exists'
);

select ok(
  exists(
    select 1 from pg_constraint
     where conrelid='public.eva_finance_approval_requests'::regclass
       and contype='u'
       and pg_get_constraintdef(oid) like '%empresa_id, kind, idempotency_key%'
  ),
  'approval idempotency is unique per empresa and kind'
);

select ok(
  exists(
    select 1 from pg_class
     where oid='public.eva_finance_approval_requests'::regclass
       and relrowsecurity
  ),
  'approval queue has RLS enabled'
);

select ok(
  to_regprocedure('public.eva_finance_submit_internal_receipt(uuid,uuid,bigint,timestamp with time zone,text,text,text)') is not null,
  'receipt submission command exists'
);

select ok(
  to_regprocedure('public.eva_finance_review_financial_approval(uuid,text,text)') is not null,
  'approval review command exists'
);

select ok(
  to_regprocedure('public.eva_finance_submit_expense(uuid,uuid,text,text,date,date,bigint,text,uuid,uuid,text,text,text)') is not null,
  'expense submission command exists'
);

select ok(
  to_regprocedure('public.eva_franchise_submit_month_close(uuid,uuid,date,text)') is not null,
  'franchise monthly close submission command exists'
);

select ok(
  to_regprocedure('public.eva_hr_publish_remuneration_rule(uuid,text,text,integer,smallint,date,jsonb)') is not null,
  'versioned RH remuneration command exists'
);

select ok(
  to_regprocedure('public.eva_assign_lead_commercial_context(uuid,uuid,uuid,uuid,uuid,text)') is not null,
  'lead commercial assignment command exists'
);

select ok(
  exists(
    select 1 from information_schema.columns
     where table_schema='public' and table_name='eva_finance_installments'
       and column_name='status'
  )
  and exists(
    select 1 from pg_constraint
     where conrelid='public.eva_finance_installments'::regclass
       and conname='eva_finance_installments_status_check'
       and pg_get_constraintdef(oid) like '%partial%'
  ),
  'installments accept partial internal receipts'
);

select ok(
  exists(
    select 1 from information_schema.columns
     where table_schema='public' and table_name='eva_finance_contracts'
       and column_name='commercial_snapshot'
  ),
  'contracts retain immutable commercial snapshot'
);

select ok(
  to_regclass('private.eva_hr_remuneration_rules') is not null
  and to_regclass('private.eva_lead_commercial_assignments') is not null,
  'versioned remuneration and lead assignment storage exist'
);

select ok(
  to_regprocedure('private.eva_sales_ensure_pj_entitlement_for_payment(uuid)') is not null,
  'PJ gross revenue settlement uses the V11 sales engine'
);

select ok(
  exists(
    select 1 from pg_constraint
     where conrelid='public.eva_finance_wallet_entries'::regclass
       and conname='eva_finance_wallet_entries_source_franchise_closing_id_fkey'
  ),
  'franchise close wallet trace is preserved'
);

select is(
  public.eva_finance_can_operate_asaas(gen_random_uuid()),
  false,
  'Asaas is fail-closed for every empresa'
);

select is(
  pg_get_function_result(
    'public.eva_finance_activate_asaas_receivables(uuid,timestamp with time zone)'::regprocedure
  ),
  'eva_finance_settings',
  'Asaas hard-stop uses the base finance composite without a provider config table'
);

select throws_ok(
  $ select public.eva_finance_activate_asaas_receivables(gen_random_uuid(), now()) $,
  '42501',
  'Asaas external calls are fail-closed by EVA policy',
  'Asaas activation command cannot re-enable external calls'
);

select ok(
  not has_function_privilege(
    'anon',
    'public.eva_finance_activate_asaas_receivables(uuid,timestamp with time zone)',
    'execute'
  ),
  'anon cannot execute Asaas activation command'
);

select ok(
  not exists(
    select 1 from public.crm_empresas
     where id='8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
  )
  or exists(
    select 1 from public.eva_finance_audit_events
     where empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
       and event_type='mobimedical.legacy_purged'
  ),
  'MobiMedical purge is auditable whenever the historical tenant exists'
);

select ok(
  not exists(
    select 1 from public.crm_empresas
     where id='8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
  )
  or exists(
    select 1 from public.eva_finance_audit_events
     where empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
       and event_type='mobimedical.legacy_purged'
       and after_data->>'beforeSha256' is not null
       and after_data->>'afterSha256' is not null
       and after_data->'validated'='true'
       and after_data->'protectedBefore'=after_data->'protectedAfter'
  ),
  'MobiMedical purge retains evidence whenever the historical tenant exists'
);

select * from finish();

rollback;
