-- CANDIDATE COMPANION FOR DB4.
-- Incremental near-real-time DRE aggregates. Management ledger remains authoritative and immutable.

create table if not exists private.eva_finance_monthly_aggregates (
  empresa_id uuid not null references public.crm_empresas(id),
  business_unit_key uuid not null,
  ledger_scope text not null,
  competence_month date not null,
  dre_section text not null,
  signed_cents bigint not null default 0,
  entry_count bigint not null default 0,
  updated_at timestamptz not null default now(),
  primary key(empresa_id,business_unit_key,ledger_scope,competence_month,dre_section)
);
create index if not exists eva_finance_monthly_aggregates_query_idx
  on private.eva_finance_monthly_aggregates(empresa_id,ledger_scope,competence_month,business_unit_key);

create or replace function private.eva_management_entry_immutable()
returns trigger
language plpgsql
as $$
begin
  raise exception 'Management ledger is immutable; write an adjustment entry instead' using errcode='55000';
end;
$$;

drop trigger if exists trg_eva_management_entry_immutable on private.eva_finance_management_entries;
create trigger trg_eva_management_entry_immutable
before update or delete on private.eva_finance_management_entries
for each row execute function private.eva_management_entry_immutable();

create or replace function private.eva_management_aggregate_insert()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_section text; v_signed bigint; v_unit_key uuid;
begin
  select c.dre_section into v_section
  from private.eva_finance_chart_accounts c
  where c.empresa_id=new.empresa_id and c.code=new.account_code and c.active
  order by c.version desc limit 1;
  v_section:=coalesce(v_section,'unmapped');
  v_signed:=case when new.direction='credit' then new.amount_cents else -new.amount_cents end;
  v_unit_key:=coalesce(new.business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid);
  insert into private.eva_finance_monthly_aggregates(
    empresa_id,business_unit_key,ledger_scope,competence_month,dre_section,signed_cents,entry_count
  ) values(new.empresa_id,v_unit_key,new.ledger_scope,new.competence_month,v_section,v_signed,1)
  on conflict(empresa_id,business_unit_key,ledger_scope,competence_month,dre_section)
  do update set signed_cents=private.eva_finance_monthly_aggregates.signed_cents+excluded.signed_cents,
                entry_count=private.eva_finance_monthly_aggregates.entry_count+1,
                updated_at=now();
  return new;
end;
$$;

drop trigger if exists trg_eva_management_aggregate_insert on private.eva_finance_management_entries;
create trigger trg_eva_management_aggregate_insert
after insert on private.eva_finance_management_entries
for each row execute function private.eva_management_aggregate_insert();

-- Backfill any V11 ledger rows created before this aggregate trigger was installed.
insert into private.eva_finance_monthly_aggregates(
  empresa_id,business_unit_key,ledger_scope,competence_month,dre_section,signed_cents,entry_count
)
select e.empresa_id,coalesce(e.business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid),e.ledger_scope,e.competence_month,
       coalesce(a.dre_section,'unmapped'),
       sum(case when e.direction='credit' then e.amount_cents else -e.amount_cents end),count(*)
from private.eva_finance_management_entries e
left join lateral (
  select c.dre_section from private.eva_finance_chart_accounts c
  where c.empresa_id=e.empresa_id and c.code=e.account_code and c.active
  order by c.version desc limit 1
) a on true
group by e.empresa_id,coalesce(e.business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid),e.ledger_scope,e.competence_month,coalesce(a.dre_section,'unmapped')
on conflict(empresa_id,business_unit_key,ledger_scope,competence_month,dre_section)
do update set signed_cents=excluded.signed_cents,entry_count=excluded.entry_count,updated_at=now();
