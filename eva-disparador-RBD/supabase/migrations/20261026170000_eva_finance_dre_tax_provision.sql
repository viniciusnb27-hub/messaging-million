-- DRE gerencial: provisão do imposto sobre a receita recebida (auditoria do
-- primeiro pagamento real da MobiMedical, 2026-10-25). Follows 20261024220100.
--
-- The Asaas inbox worker writes every receivable with tax_amount_cents = 0
-- (no NF yet), so private.eva_finance_post_receivable never posted the tax
-- line and the corporate DRE showed no deduction at all: the first real PIX
-- (R$ 39,90) is gross 3990, deductions 0, while the company already has an
-- approved effective rate (Simples Nacional 15,5%, private.eva_franchise_tax_references).
--
-- From now on, when a receivable has no tax of its own, the posting adds a
-- 'tax_provision' line (account 2.01, Impostos sobre receita) of
-- round(gross x rate) with the reference rate in force on the receipt day, the
-- same rate the franchise share already deducts. Without a reference nothing
-- is posted (fail closed, as before). When a real tax arrives later
-- (tax_amount_cents > 0, e.g. from the NF) the provision is released by a
-- 'tax_provision_release' credit before the real 'tax' debit, so the DRE never
-- counts both. A reversal credits back whatever provision is still open.
--
-- Only management entries change (private ledger); receivables, payments,
-- commissions, franchise share and the provider are untouched. Lines are
-- idempotent by (empresa_id,event_key,line_key). The backfill reposts the
-- available receivables of companies with the finance_posting gate on, in open
-- periods only; the existing lines are kept by ON CONFLICT DO NOTHING. In
-- production on 2026-10-25 that is one receivable (the owner's R$ 39,90):
-- deductions 618 in October 2026.

create or replace function private.eva_finance_receivable_tax_provision_cents(
  p_empresa_id uuid,
  p_gross_cents bigint,
  p_on date
) returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'cents', round(p_gross_cents * t.rate_bps / 10000.0)::bigint,
    'rateBps', t.rate_bps,
    'taxReferenceId', t.id,
    'version', t.version
  )
  from private.eva_franchise_tax_references as t
  where t.empresa_id = p_empresa_id
    and t.effective_from <= p_on
    and p_gross_cents > 0
  order by t.effective_from desc
  limit 1;
$$;

revoke all on function private.eva_finance_receivable_tax_provision_cents(uuid,bigint,date)
  from public, anon, authenticated, service_role;

create or replace function private.eva_finance_post_receivable(p_payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_r public.eva_finance_receivables;
  v_c public.eva_finance_contracts;
  v_unit uuid;
  v_date date;
  v_month date;
  v_key text;
  v_provision jsonb;
  v_open_provision bigint;
begin
  select * into v_r from public.eva_finance_receivables where payment_id=p_payment_id;
  if not found then return jsonb_build_object('posted',0,'reason','receivable_not_found'); end if;
  if v_r.source_contract_id is not null then select * into v_c from public.eva_finance_contracts where id=v_r.source_contract_id; end if;
  v_unit:=private.eva_management_business_unit_for_contract(v_r.source_contract_id);
  v_key:='receivable:'||v_r.id::text;
  if v_r.reversed_at is null and v_r.status='available' then
    v_date:=coalesce(v_r.available_at::date,v_r.created_at::date,(pg_catalog.now() at time zone 'America/Sao_Paulo')::date); v_month:=date_trunc('month',v_date)::date;
    insert into private.eva_finance_management_entries(
      empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
      business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level
    ) values(
      v_r.empresa_id,v_key,'gross',v_date,v_month,'1.01','credit',v_r.gross_amount_cents,'corporate',
      v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva'
    ) on conflict(empresa_id,event_key,line_key) do nothing;
    if v_r.tax_amount_cents>0 then
      -- A real tax replaces any provision posted while the receivable had none.
      select e.amount_cents into v_open_provision from private.eva_finance_management_entries e
       where e.empresa_id=v_r.empresa_id and e.event_key=v_key and e.line_key='tax_provision';
      if coalesce(v_open_provision,0)>0 then
        insert into private.eva_finance_management_entries(
          empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
          business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata
        ) values(
          v_r.empresa_id,v_key,'tax_provision_release',v_date,v_month,'2.01','credit',v_open_provision,'corporate',
          v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva',
          jsonb_build_object('basis','replaced_by_receivable_tax')
        ) on conflict(empresa_id,event_key,line_key) do nothing;
      end if;
      insert into private.eva_finance_management_entries(
        empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
        business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level
      ) values(
        v_r.empresa_id,v_key,'tax',v_date,v_month,'2.01','debit',v_r.tax_amount_cents,'corporate',
        v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva'
      ) on conflict(empresa_id,event_key,line_key) do nothing;
    else
      v_provision:=private.eva_finance_receivable_tax_provision_cents(v_r.empresa_id,v_r.gross_amount_cents,v_date);
      if coalesce((v_provision->>'cents')::bigint,0)>0 then
        insert into private.eva_finance_management_entries(
          empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
          business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata
        ) values(
          v_r.empresa_id,v_key,'tax_provision',v_date,v_month,'2.01','debit',(v_provision->>'cents')::bigint,'corporate',
          v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva',
          jsonb_build_object('basis','tax_reference_provision','rateBps',(v_provision->>'rateBps')::integer,
            'taxReferenceId',v_provision->>'taxReferenceId','version',v_provision->>'version')
        ) on conflict(empresa_id,event_key,line_key) do nothing;
      end if;
    end if;
  elsif v_r.reversed_at is not null then
    v_date:=v_r.reversed_at::date; v_month:=date_trunc('month',v_date)::date;
    insert into private.eva_finance_management_entries(
      empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
      business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata
    ) values(
      v_r.empresa_id,'receivable_reversal:'||v_r.id::text,'gross',v_date,v_month,'1.01','debit',v_r.gross_amount_cents,'corporate',
      v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva',jsonb_build_object('reason',v_r.reversal_reason)
    ) on conflict(empresa_id,event_key,line_key) do nothing;
    if v_r.tax_amount_cents>0 then
      insert into private.eva_finance_management_entries(
        empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
        business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata
      ) values(
        v_r.empresa_id,'receivable_reversal:'||v_r.id::text,'tax',v_date,v_month,'2.01','credit',v_r.tax_amount_cents,'corporate',
        v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva',jsonb_build_object('reason',v_r.reversal_reason)
      ) on conflict(empresa_id,event_key,line_key) do nothing;
    end if;
    -- Provision still open (posted and not released by a real tax).
    select coalesce(sum(case when e.line_key='tax_provision' then e.amount_cents else -e.amount_cents end),0)
      into v_open_provision
      from private.eva_finance_management_entries e
     where e.empresa_id=v_r.empresa_id and e.event_key=v_key
       and e.line_key in ('tax_provision','tax_provision_release');
    if v_open_provision>0 then
      insert into private.eva_finance_management_entries(
        empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
        business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata
      ) values(
        v_r.empresa_id,'receivable_reversal:'||v_r.id::text,'tax_provision',v_date,v_month,'2.01','credit',v_open_provision,'corporate',
        v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva',jsonb_build_object('reason',v_r.reversal_reason)
      ) on conflict(empresa_id,event_key,line_key) do nothing;
    end if;
  end if;
  return jsonb_build_object('posted',1,'receivableId',v_r.id,'businessUnitId',v_unit);
end;
$$;

revoke all on function private.eva_finance_post_receivable(uuid) from public, anon, authenticated, service_role;

-- Backfill: receivables already posted without tax get their provision.
do $$
declare v_row record;
begin
  for v_row in
    select r.payment_id
      from public.eva_finance_receivables as r
     where r.status='available' and r.reversed_at is null and r.tax_amount_cents=0
       and private.eva_v11_runtime_gate_enabled(r.empresa_id,'finance_posting')
       -- A closed month keeps its DRE; the provision is not posted into it.
       and private.eva_finance_period_is_open(r.empresa_id,coalesce(r.available_at::date,r.created_at::date))
     order by r.created_at
  loop
    perform private.eva_finance_post_receivable(v_row.payment_id);
  end loop;
end;
$$;
