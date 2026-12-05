-- Cobrança da multa de cancelamento não paga (decisão do dono, 22/10/2026).
--
-- A multa (30%) vira um PIX avulso no Asaas, com vencimento em 5 dias úteis
-- (20261019160000). Até aqui, se o cliente não pagasse, nada acontecia: a
-- parcela ficava aberta e ninguém era avisado. Agora:
--   * até 3 rodadas de cobrança automática: a cada vencimento perdido, o worker
--     remarca o vencimento do MESMO PIX no Asaas para daqui a 5 dias úteis
--     (POST /v3/payments/{id} só com dueDate; o Asaas avisa o cliente de novo
--     pelas notificações da conta). Mesmo link, mesma referência, nunca um
--     segundo PIX;
--   * vencida a 3ª rodada, a multa passa para o financeiro tratar à mão
--     (status MANUAL): a parcela fica 'overdue', abre a pendência
--     contract_fine_collection_manual e aparece no aviso do Financeiro da EVA
--     (public.eva_finance_contract_fines_manual_collection).
-- A remarcação no Asaas fica atrás da flag eva.contract_fine_collection_retries
-- (padrão DESLIGADA) e da permissão de efeitos do checkout já existente. Com a
-- flag desligada, a multa tem uma rodada só: vencida, vai direto para o manual
-- (passo só de banco, sem provedor).
-- Pagou (o inbox marca a parcela 'paid') ou a parcela deixou de estar aberta:
-- a cobrança fecha sozinha e a pendência é resolvida.
--
-- As RPCs são SECURITY DEFINER porque leem e gravam registros financeiros
-- privados que nenhum papel de API alcança: as do worker só para service_role
-- (conferem auth.role()); a leitura do aviso só para authenticated com
-- finance.management.read na empresa. Nenhuma chamada a provedor aqui.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values ('eva.contract_fine_collection_retries',false)
on conflict (flag_key) do nothing;

create table private.eva_finance_contract_fine_collections (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  charge_id uuid not null unique references private.eva_finance_contract_provider_charges(id) on delete restrict,
  installment_id uuid not null unique references public.eva_finance_installments(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  account_ref text not null check (account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  provider_payment_id text not null check (provider_payment_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  amount_cents bigint not null check (amount_cents>0),
  -- Rodada atual (1 = o PIX original) e o vencimento dela.
  round smallint not null default 1 check (round between 1 and 3),
  due_date date not null,
  -- WAITING: rodada em curso. PENDING: vencida, remarcar no Asaas.
  -- DISPATCHING: remarcação em curso (lease). MANUAL: com o financeiro.
  -- CLOSED: paga ou não está mais aberta.
  status text not null default 'WAITING' check (status in ('WAITING','PENDING','DISPATCHING','MANUAL','CLOSED')),
  next_due_date date,
  lease_id uuid,
  lease_until timestamptz,
  attempts integer not null default 0 check (attempts>=0),
  last_error_code text check (last_error_code is null or last_error_code ~ '^[a-z0-9_]{1,80}$'),
  manual_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status='DISPATCHING')=(lease_id is not null and lease_until is not null)),
  check (status not in ('PENDING','DISPATCHING') or next_due_date is not null),
  check ((status='MANUAL')=(manual_at is not null) or status='CLOSED')
);
create index eva_finance_contract_fine_collections_open_idx
  on private.eva_finance_contract_fine_collections(empresa_id,status) where status<>'CLOSED';
alter table private.eva_finance_contract_fine_collections enable row level security;
-- Sem policy de propósito: só as RPCs abaixo (definer) leem e gravam.
revoke all on private.eva_finance_contract_fine_collections from public,anon,authenticated,service_role;

create function private.eva_contract_fine_collection_retries_enabled(p_empresa_id uuid)
returns boolean language sql stable set search_path='' as $$
  select coalesce((select coalesce(o.enabled,d.enabled)
    from private.eva_feature_flag_defaults d
    left join private.eva_feature_flag_overrides o on o.flag_key=d.flag_key and o.empresa_id=p_empresa_id
    where d.flag_key='eva.contract_fine_collection_retries'),false);
$$;
revoke all on function private.eva_contract_fine_collection_retries_enabled(uuid) from public,anon,authenticated,service_role;

-- Advances the collection of the company's fines (database only) and, while
-- retries are on, leases the due-date updates to the runner.
create function public.eva_finance_contract_fine_collection_claim(
  p_empresa_id uuid, p_account_ref text, p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_today date:=(now() at time zone 'America/Sao_Paulo')::date; v_retries boolean;
  k private.eva_finance_contract_fine_collections; v_lease uuid; tasks jsonb:='[]'::jsonb; v_manual integer:=0;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_empresa_id is null or coalesce(p_account_ref,'') !~ '^[^[:space:][:cntrl:]]{1,255}$'
    or p_limit is null or p_limit not between 1 and 50 then
    raise exception 'contract_fine_collection_claim_invalid' using errcode='22023';
  end if;
  v_retries:=private.eva_contract_fine_collection_retries_enabled(p_empresa_id);

  -- Every fine PIX created in Asaas starts its first round.
  insert into private.eva_finance_contract_fine_collections(empresa_id,charge_id,installment_id,contract_id,account_ref,
    provider_payment_id,amount_cents,due_date)
  select g.empresa_id,g.id,g.installment_id,g.contract_id,g.account_ref,g.provider_payment_id,g.amount_cents,g.due_date
  from private.eva_finance_contract_provider_charges g
  where g.empresa_id=p_empresa_id and g.account_ref=p_account_ref and g.kind='CONTRACT_FINE' and g.status='CREATED'
    and not exists(select 1 from private.eva_finance_contract_fine_collections fc where fc.charge_id=g.id)
  on conflict do nothing;

  -- Paid or no longer open: the collection ends and its manual issue resolves.
  with closed as (
    update private.eva_finance_contract_fine_collections fc set status='CLOSED',lease_id=null,lease_until=null,
      closed_at=now(),updated_at=now()
    from public.eva_finance_installments n
    where fc.empresa_id=p_empresa_id and fc.status<>'CLOSED' and n.id=fc.installment_id
      and (n.status not in ('pending','overdue') or n.external_charge_id is distinct from fc.provider_payment_id)
      and (fc.status<>'DISPATCHING' or fc.lease_until<now())
    returning fc.id)
  update public.eva_data_quality_issues q set status='RESOLVED',resolved_at=now()
  from closed where q.empresa_id=p_empresa_id and q.entity_type='finance.contract_fine_collection'
    and q.entity_id=closed.id and q.issue_code='contract_fine_collection_manual' and q.status='OPEN';

  -- A missed due date: another round while retries are on, else the finance team.
  -- A round whose update kept failing (10 attempts) also goes to the finance team.
  for k in select * from private.eva_finance_contract_fine_collections
    where empresa_id=p_empresa_id and account_ref=p_account_ref
      and ((status='WAITING' and due_date<v_today)
        or (status in ('PENDING','DISPATCHING') and (not v_retries or attempts>=10)
          and (status='PENDING' or lease_until<now())))
    order by due_date,id for update skip locked
  loop
    if k.status='WAITING' and v_retries and k.round<3 then
      update private.eva_finance_contract_fine_collections set status='PENDING',
        next_due_date=private.eva_br_add_business_days(v_today,5),attempts=0,last_error_code=null,updated_at=now()
      where id=k.id;
      continue;
    end if;
    update private.eva_finance_contract_fine_collections set status='MANUAL',lease_id=null,lease_until=null,
      manual_at=now(),last_error_code=case when k.status='WAITING' then null else coalesce(k.last_error_code,'attempts_exhausted') end,
      updated_at=now()
    where id=k.id returning * into k;
    update public.eva_finance_installments set status='overdue',updated_at=now()
      where id=k.installment_id and status='pending';
    insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
    values(k.empresa_id,private.eva_finance_contract_product_id(k.contract_id),'finance.contract_fine_collection',k.id,
      'contract_fine_collection_manual','ERROR',
      jsonb_build_object('contractId',k.contract_id,'installmentId',k.installment_id,'providerPaymentId',k.provider_payment_id,
        'amountCents',k.amount_cents,'rounds',k.round,'lastDueDate',k.due_date,'errorCode',k.last_error_code))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
    v_manual:=v_manual+1;
  end loop;

  if v_retries then
    for k in select * from private.eva_finance_contract_fine_collections
      where empresa_id=p_empresa_id and account_ref=p_account_ref
        and (status='PENDING' or (status='DISPATCHING' and lease_until<now()))
      order by updated_at,id for update skip locked limit p_limit
    loop
      -- Asaas refuses a past due date: a stale target moves to a fresh one.
      if k.next_due_date<=v_today then k.next_due_date:=private.eva_br_add_business_days(v_today,5); end if;
      v_lease:=gen_random_uuid();
      update private.eva_finance_contract_fine_collections set status='DISPATCHING',lease_id=v_lease,
        lease_until=now()+interval '5 minutes',next_due_date=k.next_due_date,attempts=attempts+1,updated_at=now()
      where id=k.id;
      tasks:=tasks||jsonb_build_array(jsonb_build_object('taskId',k.id,'leaseId',v_lease,
        'providerPaymentId',k.provider_payment_id,'amountCents',k.amount_cents,'dueDate',k.next_due_date,
        'round',k.round+1));
    end loop;
  end if;
  return jsonb_build_object('reschedules',tasks,'handedToFinance',v_manual,'retriesEnabled',v_retries,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_contract_fine_collection_claim(uuid,text,integer) from public,anon,authenticated;
grant execute on function public.eva_finance_contract_fine_collection_claim(uuid,text,integer) to service_role;

-- RESCHEDULED: Asaas echoed the same payment, amount and new due date, still
-- open. The round advances and the portal shows the new due date.
-- RETRY: no confirmed change (updating the due date is idempotent, so the next
-- run may send it again). MANUAL: Asaas contradicts Eva; a person decides.
create function public.eva_finance_contract_fine_collection_finish(
  p_task_id uuid, p_lease_id uuid, p_outcome text, p_receipt jsonb default null, p_error_code text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare k private.eva_finance_contract_fine_collections;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_outcome is null or p_outcome not in ('RESCHEDULED','RETRY','MANUAL')
    or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,80}$') then
    raise exception 'contract_fine_collection_finish_invalid' using errcode='22023';
  end if;
  select * into k from private.eva_finance_contract_fine_collections where id=p_task_id for update;
  if k.id is null or k.status<>'DISPATCHING' or k.lease_id is distinct from p_lease_id then
    raise exception 'contract_fine_collection_lease_lost' using errcode='42501';
  end if;
  if p_outcome='RESCHEDULED' then
    if jsonb_typeof(p_receipt) is distinct from 'object'
      or p_receipt->>'paymentId' is distinct from k.provider_payment_id
      or p_receipt->>'amountCents' is distinct from k.amount_cents::text
      or p_receipt->>'dueDate' is distinct from k.next_due_date::text
      or coalesce(p_receipt->>'status','') not in ('PENDING','OVERDUE') then
      raise exception 'contract_fine_collection_receipt_invalid' using errcode='22023';
    end if;
    update private.eva_finance_contract_fine_collections set status='WAITING',round=round+1,due_date=next_due_date,
      next_due_date=null,lease_id=null,lease_until=null,last_error_code=null,updated_at=now()
    where id=k.id returning * into k;
    update private.eva_finance_contract_provider_charges set due_date=k.due_date,updated_at=now() where id=k.charge_id;
    update public.eva_finance_installments set due_date=k.due_date,status='pending',updated_at=now()
      where id=k.installment_id and status in ('pending','overdue');
  elsif p_outcome='RETRY' then
    update private.eva_finance_contract_fine_collections set status='PENDING',lease_id=null,lease_until=null,
      last_error_code=p_error_code,updated_at=now()
    where id=k.id returning * into k;
  else
    update private.eva_finance_contract_fine_collections set status='MANUAL',lease_id=null,lease_until=null,
      manual_at=now(),last_error_code=coalesce(p_error_code,'provider_review'),updated_at=now()
    where id=k.id returning * into k;
    update public.eva_finance_installments set status='overdue',updated_at=now()
      where id=k.installment_id and status='pending';
    insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
    values(k.empresa_id,private.eva_finance_contract_product_id(k.contract_id),'finance.contract_fine_collection',k.id,
      'contract_fine_collection_manual','ERROR',
      jsonb_build_object('contractId',k.contract_id,'installmentId',k.installment_id,'providerPaymentId',k.provider_payment_id,
        'amountCents',k.amount_cents,'rounds',k.round,'lastDueDate',k.due_date,'errorCode',k.last_error_code))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
  end if;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(k.empresa_id,private.eva_finance_contract_product_id(k.contract_id),'finance.contract',k.contract_id,
    'finance.contract.fine_collection.'||lower(p_outcome),'SYSTEM_RECONCILIATION',
    jsonb_build_object('collectionId',k.id,'installmentId',k.installment_id,'round',k.round,'dueDate',k.due_date,
      'attempt',k.attempts,'errorCode',k.last_error_code,'externalEffects',false));
  return jsonb_build_object('taskId',k.id,'status',k.status,'round',k.round,'dueDate',k.due_date,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_contract_fine_collection_finish(uuid,uuid,text,jsonb,text) from public,anon,authenticated;
grant execute on function public.eva_finance_contract_fine_collection_finish(uuid,uuid,text,jsonb,text) to service_role;

-- The finance team's list: fines the automatic collection handed over.
create function public.eva_finance_contract_fines_manual_collection(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_user uuid:=auth.uid(); items jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'finance.management.read') then
    raise exception 'Sem acesso financeiro' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('collectionId',k.id,'contractId',k.contract_id,
    'contractNumber',c.contract_number,'customerName',cu.legal_name,'amountCents',k.amount_cents,
    'rounds',k.round,'lastDueDate',k.due_date,'manualAt',k.manual_at,'errorCode',k.last_error_code)
    order by k.manual_at,k.id),'[]'::jsonb) into items
  from private.eva_finance_contract_fine_collections k
  join public.eva_finance_contracts c on c.id=k.contract_id and c.empresa_id=k.empresa_id
  left join public.eva_finance_customers cu on cu.id=c.customer_id and cu.empresa_id=c.empresa_id
  where k.empresa_id=p_empresa_id and k.status='MANUAL';
  return jsonb_build_object('items',items,
    'totalCents',(select coalesce(sum((e->>'amountCents')::bigint),0) from jsonb_array_elements(items) e),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_contract_fines_manual_collection(uuid) from public,anon,service_role;
grant execute on function public.eva_finance_contract_fines_manual_collection(uuid) to authenticated;

commit;
