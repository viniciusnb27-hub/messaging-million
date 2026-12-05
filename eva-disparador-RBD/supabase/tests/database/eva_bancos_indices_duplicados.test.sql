begin;

create extension if not exists pgtap with schema extensions;

select plan(4);

-- No table touched by 20261020200000 keeps a plain index that repeats another
-- index with the same definition.
select is_empty(
  $$
    select i.indrelid::regclass::text, array_agg(i.indexrelid::regclass::text)
    from pg_catalog.pg_index i
    join pg_catalog.pg_class c on c.oid = i.indexrelid
    where i.indrelid = any (array[
      to_regclass('public.crm_leads'),
      to_regclass('public.email_suppressions'),
      to_regclass('public.crm_contact_preferences'),
      to_regclass('public.crm_campaign_snapshots'),
      to_regclass('public.crm_company_refs'),
      to_regclass('public.fruto_knowledge_chunks'),
      to_regclass('public.eva_finance_gateway_configs'),
      to_regclass('public.fruto_knowledge_sources')
    ])
    group by i.indrelid, i.indkey::text, i.indclass::text, i.indcollation::text, i.indoption::text,
      c.relam,
      coalesce(pg_catalog.pg_get_expr(i.indexprs, i.indrelid), ''),
      coalesce(pg_catalog.pg_get_expr(i.indpred, i.indrelid), '')
    having count(*) > 1
      and bool_or(not (i.indisunique or i.indisprimary or i.indisexclusion
        or exists (select 1 from pg_catalog.pg_constraint con where con.conindid = i.indexrelid)))
  $$,
  'no exact duplicate index is left on the audited tables'
);

-- Foreign keys of these tables have an index that starts with the key column,
-- so deleting a lead or a contract does not scan them.
select is_empty(
  $$
    select t.table_name, t.column_name
    from (values
      ('public.crm_contact_preferences', 'lead_id'),
      ('public.crm_lead_identities', 'lead_id'),
      ('public.crm_lead_origins', 'lead_id'),
      ('public.eva_finance_contract_items', 'contract_id')
    ) as t(table_name, column_name)
    where to_regclass(t.table_name) is not null
      and not exists (
        select 1
        from pg_catalog.pg_index i
        join pg_catalog.pg_attribute a on a.attrelid = i.indrelid and a.attnum = i.indkey[0]
        where i.indrelid = to_regclass(t.table_name)
          and i.indisvalid
          and i.indpred is null
          and a.attname = t.column_name
      )
  $$,
  'lead_id and contract_id foreign keys are covered by a leading index'
);

-- The constraint-backed (unique) indexes are never the ones dropped.
select is_empty(
  $$
    select con.conname
    from pg_catalog.pg_constraint con
    where con.contype in ('u', 'p')
      and con.conrelid = any (array[
        to_regclass('public.crm_contact_preferences'),
        to_regclass('public.crm_campaign_snapshots'),
        to_regclass('public.crm_company_refs'),
        to_regclass('public.fruto_knowledge_chunks'),
        to_regclass('public.eva_finance_gateway_configs')
      ])
      and not exists (select 1 from pg_catalog.pg_index i where i.indexrelid = con.conindid)
  $$,
  'every unique or primary key constraint still has its index'
);

-- crm_leads.conversation_id is still indexed (unique or plain), so the inbox
-- and the WhatsApp worker keep finding the lead of a conversation by index.
select ok(
  exists (
    select 1
    from pg_catalog.pg_index i
    join pg_catalog.pg_attribute a on a.attrelid = i.indrelid and a.attnum = i.indkey[0]
    where i.indrelid = 'public.crm_leads'::regclass and a.attname = 'conversation_id' and i.indisvalid
  ),
  'crm_leads.conversation_id keeps an index'
);

select * from finish();
rollback;
