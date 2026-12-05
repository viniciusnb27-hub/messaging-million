-- Status do cliente, fonte única (contrato da coordenação, seções 0, 1 e 8, 26/10).
--
-- public.eva_client_status(empresa, clientes default null) devolve, por cliente visível,
-- status, status_since e detail. O status é derivado, nunca gravado à mão: sai do estado
-- financeiro do paciente (private.eva_patient_plan_financial_state, que já inclui a cortesia e
-- o benefício da equipe) e da degustação (private.eva_clinic_trial_active / _ended).
--
-- Status (sem acento) e precedência: CANCELADO > SUSPENSO > INADIMPLENTE > PAGANTE >
-- DEPENDENTE > CORTESIA > DEGUSTACAO > OPORTUNIDADE. Um lead sem plano, cortesia nem
-- degustação (atual ou passada) volta com status null.
--   * CORTESIA: estado PAGANTE vindo da cortesia (billingMode COURTESY).
--   * PAGANTE / DEPENDENTE: estado PAGANTE do titular / de um dependente (holder_client_id).
--   * INADIMPLENTE: estado ATRASADO (overdue_since = vencimento mais antigo em aberto).
--   * SUSPENSO: ATRASADO com o contrato suspenso.
--   * CANCELADO: só quem teve plano pago e cancelou (estado CANCELADO com contrato).
--   * DEGUSTACAO: degustação ativa sem nenhum dos anteriores.
--   * OPORTUNIDADE (decisão do dono, 26/10): a cortesia ou a degustação acabou sem pagamento.
--     Sem plano, inativo na LSX, segue recebendo oferta e follow-up. Nunca vira CANCELADO.
-- detail: trial_until, trial_kind, courtesy_until, overdue_since, holder_client_id, lsx_active.
--
-- Mapeamento para a LSX em private.eva_client_status_lsx_map: ativos PAGANTE, CORTESIA,
-- DEGUSTACAO, DEPENDENTE e INADIMPLENTE (durante a carência); inativos SUSPENSO, CANCELADO
-- e OPORTUNIDADE.
--
-- private.eva_clinic_trial_active(empresa) e private.eva_clinic_trial_ended(empresa) nascem
-- vazias: a frente Degustação as substitui (create or replace, mesma assinatura).
--
-- Eventos (seção 8): status.changed é gravado só por private.eva_client_status_record_change,
-- com aggregate_type='client', aggregate_id = crm_leads.id e causation_id = evento causador;
-- payload sem dado pessoal.
--
-- Segurança: eva_client_status é SQL stable SECURITY INVOKER e lê public.crm_leads com a RLS
-- de quem chama, então cada pessoa só vê os clientes da própria carteira. A cortesia e a
-- degustação ficam no schema private, então o cálculo de cada linha fica no wrapper
-- public.eva_client_status_resolve (SECURITY DEFINER, EXECUTE só authenticated e
-- service_role), restrito ao tenant: exige membro ativo da empresa ou service_role e devolve só
-- status e datas, sem dado pessoal. Nenhum provedor, segredo ou flag.
begin;

create table private.eva_client_status_lsx_map (
  status text primary key check (status in ('OPORTUNIDADE','DEGUSTACAO','CORTESIA','PAGANTE','DEPENDENTE','INADIMPLENTE','SUSPENSO','CANCELADO')),
  lsx_active boolean not null,
  lsx_plan_tag text not null check (length(btrim(lsx_plan_tag)) between 2 and 40),
  precedence smallint not null unique check (precedence between 1 and 8)
);
alter table private.eva_client_status_lsx_map enable row level security;
create policy eva_client_status_lsx_map_no_direct_access on private.eva_client_status_lsx_map
  for all using (false) with check (false);
revoke all on private.eva_client_status_lsx_map from public,anon,authenticated,service_role;
insert into private.eva_client_status_lsx_map(status,lsx_active,lsx_plan_tag,precedence) values
  ('CANCELADO',false,'Cancelado',8),
  ('SUSPENSO',false,'Suspenso',7),
  ('INADIMPLENTE',true,'Atrasado',6),
  ('PAGANTE',true,'Pagante',5),
  ('DEPENDENTE',true,'Dependente',4),
  ('CORTESIA',true,'Cortesia',3),
  ('DEGUSTACAO',true,'Degustação',2),
  ('OPORTUNIDADE',false,'Oportunidade',1);

-- Degustação ativa. Vazia até a frente Degustação publicar a sua (mesma assinatura).
create function private.eva_clinic_trial_active(p_empresa uuid)
returns table(client_id uuid,trial_until timestamptz,kind text)
language sql stable security definer set search_path='' as $$
  select null::uuid,null::timestamptz,null::text where false;
$$;
revoke all on function private.eva_clinic_trial_active(uuid) from public,anon,authenticated,service_role;

-- Degustação que acabou sem contratar. Vazia até a frente Degustação publicar a sua.
create function private.eva_clinic_trial_ended(p_empresa uuid)
returns table(client_id uuid,ended_at timestamptz)
language sql stable security definer set search_path='' as $$
  select null::uuid,null::timestamptz where false;
$$;
revoke all on function private.eva_clinic_trial_ended(uuid) from public,anon,authenticated,service_role;

-- Uma linha de status, sem dado pessoal.
create function public.eva_client_status_resolve(p_empresa uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid; st jsonb; v_status text; v_since timestamptz; v_contract public.eva_finance_contracts;
  v_trial_until timestamptz; v_trial_kind text; v_overdue date; v_holder uuid; v_courtesy_until timestamptz; v_lsx boolean;
begin
  if p_empresa is null or p_client_id is null then return null; end if;
  if auth.role() is distinct from 'service_role'
    and not coalesce(private.eva_is_member(p_empresa,auth.uid()),false) then
    raise exception 'client_status_access_denied' using errcode='42501';
  end if;
  if not exists(select 1 from public.crm_leads where id=p_client_id and empresa_id=p_empresa) then return null; end if;
  select cfg.product_id into v_product from public.eva_clinic_product_config cfg
    join public.eva_products p on p.id=cfg.product_id and p.code='MOBIMEDICAL'
    where cfg.empresa_id=p_empresa and cfg.provider_key='MOBIMEDICAL' limit 1;
  if v_product is not null then
    st:=private.eva_patient_plan_financial_state(p_empresa,v_product,p_client_id);
    if st->>'contractId' is not null then
      select * into v_contract from public.eva_finance_contracts
        where id=(st->>'contractId')::uuid and empresa_id=p_empresa;
    end if;
  end if;
  if st->>'financialStatus'='CANCELADO' and v_contract.id is null and st->>'billingMode'='COURTESY'
    and st->>'clinicCourtesyId' is not null then
    -- The courtesy ended without a paid plan: an opportunity, never CANCELADO.
    v_status:='OPORTUNIDADE';
    v_since:=least((st->>'courtesyUntil')::timestamptz,pg_catalog.now());
    v_courtesy_until:=(st->>'courtesyUntil')::timestamptz;
  elsif st->>'financialStatus'='CANCELADO' and v_contract.id is not null then
    v_status:='CANCELADO';
    v_since:=coalesce(v_contract.cancelled_at,v_contract.updated_at);
  elsif st->>'financialStatus'='ATRASADO' then
    select min(i.due_date) into v_overdue from public.eva_finance_installments i
      where i.contract_id=v_contract.id and i.empresa_id=p_empresa and i.status in ('pending','overdue','partial')
        and i.due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
    v_status:=case when v_contract.status='suspended' then 'SUSPENSO' else 'INADIMPLENTE' end;
    v_since:=case when v_status='SUSPENSO' then v_contract.updated_at else v_overdue::timestamptz end;
  elsif st->>'financialStatus'='PAGANTE' and st->>'billingMode'='COURTESY' and st->>'clinicCourtesyId' is not null then
    v_status:='CORTESIA';
    v_courtesy_until:=(st->>'courtesyUntil')::timestamptz;
    select k.starts_at into v_since from private.eva_clinic_courtesies k
      where k.id=nullif(st->>'clinicCourtesyId','')::uuid;
  elsif st->>'financialStatus'='PAGANTE' and st->>'role'='dependent' then
    v_status:='DEPENDENTE';
    v_holder:=v_contract.source_lead_id;
    v_since:=v_contract.created_at;
  elsif st->>'financialStatus'='PAGANTE' then
    v_status:='PAGANTE';
    v_since:=v_contract.created_at;
  end if;
  select t.trial_until,t.kind into v_trial_until,v_trial_kind from private.eva_clinic_trial_active(p_empresa) t
    where t.client_id=p_client_id order by t.trial_until desc limit 1;
  -- The old trial 207 has no end date (trial_until null): a live row is enough.
  if (v_status is null or v_status='OPORTUNIDADE') and v_trial_kind is not null then
    v_status:='DEGUSTACAO';
    v_since:=null;
  end if;
  if v_status is null then
    select max(t.ended_at) into v_since from private.eva_clinic_trial_ended(p_empresa) t where t.client_id=p_client_id;
    if v_since is not null then v_status:='OPORTUNIDADE'; end if;
  end if;
  select m.lsx_active into v_lsx from private.eva_client_status_lsx_map m where m.status=v_status;
  return jsonb_build_object('status',v_status,'statusSince',v_since,
    'detail',jsonb_strip_nulls(jsonb_build_object('trial_until',v_trial_until,'trial_kind',v_trial_kind,
      'courtesy_until',v_courtesy_until,'overdue_since',v_overdue,'holder_client_id',v_holder,'lsx_active',v_lsx)));
end; $$;
revoke all on function public.eva_client_status_resolve(uuid,uuid) from public,anon;
grant execute on function public.eva_client_status_resolve(uuid,uuid) to authenticated,service_role;

-- A única gravação de status.changed: compara com o status anterior e, se mudou, grava o
-- evento com o causador. Chamada por quem muda o estado (cortesia, degustação, cobrança).
create function private.eva_client_status_record_change(p_empresa uuid,p_client uuid,p_status_before text,
  p_causation uuid,p_source text)
returns text language plpgsql security definer set search_path='' as $$
declare v_after text:=public.eva_client_status_resolve(p_empresa,p_client)->>'status';
begin
  if v_after is distinct from p_status_before then
    insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
    values(p_empresa,'client',p_client,'status.changed','SYSTEM_RECONCILIATION',
      jsonb_build_object('empresa_id',p_empresa,'client_id',p_client,'actor',auth.uid(),'source',p_source,
        'status_before',p_status_before,'status_after',v_after),p_causation,auth.uid());
  end if;
  return v_after;
end; $$;
revoke all on function private.eva_client_status_record_change(uuid,uuid,text,uuid,text) from public,anon,authenticated,service_role;

-- Fonte única. A RLS de crm_leads decide quem aparece.
create function public.eva_client_status(p_empresa uuid,p_client_ids uuid[] default null)
returns table(client_id uuid,status text,status_since timestamptz,detail jsonb)
language sql stable security invoker set search_path='' as $$
  select l.id,r.v->>'status',(r.v->>'statusSince')::timestamptz,coalesce(r.v->'detail','{}'::jsonb)
  from public.crm_leads l
  cross join lateral (select public.eva_client_status_resolve(p_empresa,l.id) v) r
  where l.empresa_id=p_empresa and (p_client_ids is null or l.id=any(p_client_ids));
$$;
revoke all on function public.eva_client_status(uuid,uuid[]) from public,anon;
grant execute on function public.eva_client_status(uuid,uuid[]) to authenticated,service_role;

notify pgrst,'reload schema';
commit;
