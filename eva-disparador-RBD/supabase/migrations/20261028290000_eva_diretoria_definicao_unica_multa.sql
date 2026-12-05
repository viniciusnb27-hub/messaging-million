-- Revisão A1 + M1 (27/10): multa do cancelamento pela Diretoria atrás da flag, com prévia e
-- dispensa no quadro do CRM, e uma definição só de "Diretoria" no banco.
--
-- A1. Antes: eva_diretoria_cancel_plan criava a parcela da multa (eva_contract_fine) e ela entrava
--     na fila de cobrança do Asaas (eva_finance_contract_provider_claim) mesmo com a flag
--     eva.diretoria_cancel_asaas desligada; o quadro do CRM (eva_funil_acao_etapa) passava
--     cobrar_multa=true fixo, sem prévia e sem como dispensar.
--     Agora:
--     * Flag desligada: a multa é registrada (parcela pendente, valor pela regra de sempre) mas fica
--       RETIDA para conferência: private.eva_finance_installment_collectible devolve false para
--       ela (a fila do Asaas não a pega) e o gatilho novo eva_diretoria_fine_hold_guard recusa a cobrança. Aviso
--       diretoria_multa_retida em eva_data_quality_issues para o financeiro. Com a flag ligada,
--       repetir o cancelamento solta a multa (e a assinatura retida), igual ao que já existia.
--     * Flag ligada: a multa vai para a fila que já existe (NA_FILA).
--     * Dispensa: cobrar_multa=false exige o motivo da dispensa (3 a 500), gravado na decisão.
--     * eva_diretoria_cancel_plan_quote ganha accessUntil (agora), o destino da multa
--       (SEM_MULTA, ASAAS ou CONFERENCIA) e canWaive. A tela mostra antes de confirmar.
--     * eva_funil_acao_etapa: nova assinatura com p_cobrar_multa e p_motivo_dispensa. A antiga
--       (4 argumentos) continua e chama a nova sem decisão: se há multa, recusa com
--       funil_multa_decisao em vez de cobrar.
-- M1. private.eva_is_diretoria(empresa, usuário): a única definição, decisão do dono (27/10):
--     "Diretoria são os C-Level" = usuário ativo (perfil ativo, conta não apagada, não bloqueada,
--     não anônima), membro ativo da empresa ativa e com papel C-Level (user_roles c_level ou
--     membro com role c_level). Substitui:
--     * private.eva_patient_principal_assert (F7 e as RPCs da Diretoria MobiMedical): saem o
--       org.manage e o "dono único"; continua exigindo a MobiMedical configurada e o comando;
--     * private.eva_diretoria_actor_assert (mesclar, arquivar, encerrar vínculo);
--     * private.eva_campaign_is_director (F5);
--     * o trecho c_level de private.eva_n4_finance_reader/writer (N4); o acesso do financeiro
--       (eva_finance_can_access, finance.dre.read) fica igual.
--     Os 3 C-Level de produção (todos com user_roles c_level e membros ativos da MobiMedical)
--     passam em todas; quem passava antes continua passando (o antigo exigia c_level do dono único).
--
-- SECURITY DEFINER (justificativa): eva_is_diretoria lê auth.users, user_roles e
-- crm_empresa_members, que os papéis da API não leem; sem EXECUTE para nenhum papel da API. As RPCs
-- públicas trocadas mantêm search_path vazio e EXECUTE só para authenticated. Nenhum provedor é
-- chamado, nenhuma flag é ligada, nenhum dado é apagado.

begin;

-- Corpo vivo conferido: só troca se for o mesmo que está em produção (md5 do prosrc, 27/10).
create function pg_temp.eva_a1_expect(p_fn regprocedure, p_md5 text)
returns void language plpgsql as $$
begin
  if (select md5(prosrc) from pg_proc where oid=p_fn) is distinct from p_md5 then
    raise exception 'A1: % mudou desde a revisão; refazer sobre o corpo novo', p_fn;
  end if;
end $$;
select pg_temp.eva_a1_expect('private.eva_patient_principal_assert(uuid)','27c9ce1282e960e08e4f1d5e91de7d0c');
select pg_temp.eva_a1_expect('private.eva_diretoria_actor_assert(uuid)','66368aa7a0c54ff47ffe9c192a5884b9');
select pg_temp.eva_a1_expect('private.eva_campaign_is_director(uuid,uuid)','5d95b7223d7e2b206443b38ab5b36d6e');
select pg_temp.eva_a1_expect('private.eva_n4_finance_reader(uuid)','225a35a3905c18ab709628b601d5e4ed');
select pg_temp.eva_a1_expect('private.eva_n4_finance_writer(uuid)','cc8be9ae8b992ae2c2b06694de6b5889');
select pg_temp.eva_a1_expect('private.eva_finance_installment_collectible(uuid)','bd192d921ee5f4e11421eddd455d5d13');
select pg_temp.eva_a1_expect('public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean)','68ab55c01529449c5e48c8701f53ac04');
select pg_temp.eva_a1_expect('public.eva_diretoria_cancel_plan_quote(uuid,uuid)','532327f65a32d3a1c8bb3d99709922f1');
select pg_temp.eva_a1_expect('public.eva_funil_acao_etapa(uuid,text,text,boolean)','bfc83a5fdf29512d6c9e867801f69dbc');

-- ── M1. Definição única de Diretoria ─────────────────────────────────────────────────────
create function private.eva_is_diretoria(p_empresa uuid, p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select coalesce(p_empresa is not null and p_user is not null
    and (exists(select 1 from public.profiles pr where pr.id=p_user and pr.active)
      or coalesce(private.eva_profile_is_active(p_user),false))
    and exists(select 1 from auth.users u where u.id=p_user and u.deleted_at is null
      and (u.banned_until is null or u.banned_until<=pg_catalog.now()) and not coalesce(u.is_anonymous,false))
    and coalesce(private.eva_is_member(p_empresa,p_user),false)
    and (exists(select 1 from public.user_roles r where r.user_id=p_user and r.role::text='c_level')
      or exists(select 1 from public.crm_empresa_members m where m.empresa_id=p_empresa and m.user_id=p_user
        and m.active and m.role='c_level')),
  false);
$$;
revoke all on function private.eva_is_diretoria(uuid,uuid) from public,anon,authenticated,service_role;
comment on function private.eva_is_diretoria(uuid,uuid) is
  'Diretoria = C-Level (decisão do dono, 27/10): usuário ativo, membro ativo da empresa e com papel c_level. Fonte única (20261028290000).';

create or replace function private.eva_patient_principal_assert(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
declare v_product uuid; v_actor uuid:=auth.uid(); v_count integer;
begin
 -- 20261028290000: a Diretoria é a definição única private.eva_is_diretoria.
 if v_actor is null or not coalesce(private.eva_is_diretoria(p_empresa,v_actor),false) then
  raise exception 'patient_principal_access_denied' using errcode='42501';
 end if;
 select count(*),(array_agg(cfg.product_id))[1] into v_count,v_product
 from public.eva_clinic_product_config cfg join public.crm_empresas e on e.id=cfg.empresa_id and e.active
 join public.eva_products p on p.id=cfg.product_id and p.code='MOBIMEDICAL' and p.status='active'
 where cfg.empresa_id=p_empresa and cfg.provider_key='MOBIMEDICAL';
 if v_count<>1 then raise exception 'patient_principal_access_denied' using errcode='42501'; end if;
 if not exists(select 1 from public.eva_command_catalog where command_type='patient.principal.bind' and domain='PATIENT'
   and record_type='PRINCIPAL_BINDING' and mutation_mode='CUSTOM' and required_capability='org.manage'
   and risk_class='HIGH' and requires_human_approval and not external_effect and active) then
  raise exception 'patient_principal_access_denied' using errcode='42501';
 end if;
 return v_product;
end; $$;
revoke all on function private.eva_patient_principal_assert(uuid) from public,anon,authenticated,service_role;

create or replace function private.eva_diretoria_actor_assert(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
declare v_actor uuid:=auth.uid();
begin
  -- 20261028290000: a Diretoria é a definição única private.eva_is_diretoria.
  if p_empresa is null or v_actor is null
    or not exists(select 1 from public.crm_empresas where id=p_empresa and active)
    or not coalesce(private.eva_is_diretoria(p_empresa,v_actor),false) then
    raise exception 'Só a Diretoria pode fazer esta ação.' using errcode='42501', hint='diretoria_sem_acesso';
  end if;
  return v_actor;
end; $$;
revoke all on function private.eva_diretoria_actor_assert(uuid) from public,anon,authenticated,service_role;

create or replace function private.eva_campaign_is_director(p_empresa_id uuid, p_user_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  -- 20261028290000: a Diretoria é a definição única private.eva_is_diretoria.
  select coalesce(private.eva_is_diretoria(p_empresa_id,p_user_id),false);
$$;
revoke all on function private.eva_campaign_is_director(uuid,uuid) from public,anon,authenticated;

create or replace function private.eva_n4_finance_reader(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_empresa_id is not null and auth.uid() is not null and (
    private.eva_finance_can_access(p_empresa_id, false)
    or private.eva_has_capability(p_empresa_id, auth.uid(), 'finance.dre.read')
    -- 20261028290000: a Diretoria é a definição única private.eva_is_diretoria.
    or coalesce(private.eva_is_diretoria(p_empresa_id, auth.uid()), false));
$$;
revoke all on function private.eva_n4_finance_reader(uuid) from public, anon, authenticated, service_role;

create or replace function private.eva_n4_finance_writer(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_empresa_id is not null and auth.uid() is not null and (
    private.eva_finance_can_access(p_empresa_id, true)
    -- 20261028290000: a Diretoria é a definição única private.eva_is_diretoria.
    or coalesce(private.eva_is_diretoria(p_empresa_id, auth.uid()), false));
$$;
revoke all on function private.eva_n4_finance_writer(uuid) from public, anon, authenticated, service_role;

-- ── A1. Multa: decisão gravada e retenção atrás da flag ─────────────────────────────────
alter table private.eva_diretoria_client_cancellations
  add column fine_cents bigint not null default 0 check (fine_cents>=0),
  add column fine_effect text not null default 'SEM_MULTA'
    check (fine_effect in ('SEM_MULTA','DISPENSADA','NA_FILA','RETIDA_FLAG')),
  add column fee_waiver_reason text check (fee_waiver_reason is null or length(btrim(fee_waiver_reason)) between 3 and 500);

-- Decisões que já existem: a multa criada antes desta migration seguiu a regra antiga (fila).
update private.eva_diretoria_client_cancellations m
   set fine_cents=coalesce(x.fine_cents,0),
       fine_effect=case when x.fee_waived then 'DISPENSADA' when coalesce(x.fine_cents,0)>0 then 'NA_FILA' else 'SEM_MULTA' end
  from private.eva_finance_contract_cancellations x
 where x.id=m.contract_cancellation_id;

create index eva_diretoria_client_cancellations_fine_held_idx
  on private.eva_diretoria_client_cancellations(contract_cancellation_id) where fine_effect='RETIDA_FLAG';

insert into public.eva_reason_codes(code,domain,title,risk_class,active)
values('DIRETORIA_FINE_WAIVED','FINANCE','Multa de fidelidade dispensada pela Diretoria','HIGH',true)
on conflict(code) do nothing;

-- Multa retida (flag desligada) não é cobrável: a fila do Asaas (eva_finance_contract_provider_claim)
-- não a pega, e o gatilho abaixo recusa qualquer cobrança dela.
create or replace function private.eva_finance_installment_collectible(p_installment_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.eva_finance_installments n
    join public.eva_finance_contracts c on c.id=n.contract_id and c.empresa_id=n.empresa_id
    where n.id=p_installment_id and (c.billing_mode='PREPAID'
      or exists(select 1 from private.eva_finance_postpaid_billing_acceptances a where a.contract_id=c.id)))
    -- 20261028290000: multa do cancelamento pela Diretoria retida para conferência.
    and not exists(select 1 from private.eva_finance_contract_cancellations x
      join private.eva_diretoria_client_cancellations m on m.contract_cancellation_id=x.id and m.fine_effect='RETIDA_FLAG'
      where x.fine_installment_id=p_installment_id);
$$;
revoke all on function private.eva_finance_installment_collectible(uuid) from public,anon,authenticated,service_role;

-- Barreira no banco: nenhuma cobrança de multa retida entra na fila do Asaas, por nenhum caminho.
create function private.eva_diretoria_fine_hold_guard()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if new.kind='CONTRACT_FINE' and exists(select 1 from private.eva_finance_contract_cancellations x
      join private.eva_diretoria_client_cancellations m on m.contract_cancellation_id=x.id and m.fine_effect='RETIDA_FLAG'
      where x.fine_installment_id=new.installment_id) then
    raise exception 'diretoria_fine_held' using errcode='42501',
      detail='Multa do cancelamento pela Diretoria retida para conferência (eva.diretoria_cancel_asaas desligada).';
  end if;
  return new;
end; $$;
revoke all on function private.eva_diretoria_fine_hold_guard() from public,anon,authenticated,service_role;
create trigger eva_diretoria_fine_hold_guard
  before insert or update of installment_id,kind on private.eva_finance_contract_provider_charges
  for each row execute function private.eva_diretoria_fine_hold_guard();

-- Prévia: o que vai acontecer (multa, para onde ela vai, até quando tem acesso), sem gravar nada.
create or replace function public.eva_diretoria_cancel_plan_quote(p_empresa uuid, p_lead_or_contract uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); t jsonb; q jsonb; v_fine bigint;
  v_flag boolean:=private.eva_patient_plan_flag(p_empresa,'eva.diretoria_cancel_asaas');
begin
  t:=private.eva_diretoria_cancel_target(p_empresa,v_product,p_lead_or_contract);
  if t->>'contractId' is not null then q:=private.eva_finance_contract_fidelity_quote((t->>'contractId')::uuid,now()); end if;
  v_fine:=coalesce((q->>'fineCents')::bigint,0);
  return jsonb_build_object('clientId',t->'clientId','contractId',t->'contractId','courtesyId',t->'courtesyId',
    'courtesyStatus',t->'courtesyStatus',
    'statusNow',public.eva_client_status_resolve(p_empresa,(t->>'clientId')::uuid)->>'status',
    'fineCents',v_fine,'fineReason',q->>'fineReason','remainingMonths',(q->>'remainingMonths')::integer,
    'monthlyAmountCents',(q->>'monthlyAmountCents')::bigint,
    'canWaive',v_fine>0,
    'fineDestination',case when v_fine=0 then 'SEM_MULTA' when v_flag then 'ASAAS' else 'CONFERENCIA' end,
    'canCancel',t->>'contractId' is not null or t->>'courtesyStatus' in ('ATIVA','CANCELADA')
      or exists(select 1 from private.eva_diretoria_client_cancellations m where m.empresa_id=p_empresa
        and m.product_id=v_product and m.client_id=(t->>'clientId')::uuid),
    'accessCut','NOW','accessUntil',now(),'externalEffects',false);
end; $$;
revoke all on function public.eva_diretoria_cancel_plan_quote(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_diretoria_cancel_plan_quote(uuid,uuid) to authenticated;

-- Cancelar pela Diretoria, com o motivo da dispensa (5 argumentos, todos obrigatórios).
create function public.eva_diretoria_cancel_plan(p_empresa uuid, p_lead_or_contract uuid, p_reason text,
  p_apply_fee boolean, p_waive_reason text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); v_actor uuid:=auth.uid();
  t jsonb; v_client uuid; v_contract uuid; v_courtesy uuid; v_courtesy_status text; m private.eva_diretoria_client_cancellations;
  x private.eva_finance_contract_cancellations; q jsonb; v_before text; v_after text; v_asaas text:='NAO_PRECISA'; v_lsx text;
  v_flag boolean:=private.eva_patient_plan_flag(p_empresa,'eva.diretoria_cancel_asaas'); v_event uuid; v_released integer:=0;
  v_live_sub boolean:=false; v_fine bigint:=0; v_fine_effect text:='SEM_MULTA'; v_fine_released boolean:=false;
  v_waive_reason text:=nullif(btrim(coalesce(p_waive_reason,'')),'');
begin
  if length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
    raise exception 'Escreva o motivo do cancelamento.' using errcode='22023', hint='diretoria_cancelar_motivo';
  end if;
  if p_apply_fee is null then
    raise exception 'Diga se a multa da fidelidade será cobrada.' using errcode='22023', hint='diretoria_cancelar_multa';
  end if;
  t:=private.eva_diretoria_cancel_target(p_empresa,v_product,p_lead_or_contract);
  v_client:=(t->>'clientId')::uuid;
  perform 1 from public.crm_leads where id=v_client and empresa_id=p_empresa for update;
  t:=private.eva_diretoria_cancel_target(p_empresa,v_product,p_lead_or_contract);
  v_contract:=nullif(t->>'contractId','')::uuid; v_courtesy:=nullif(t->>'courtesyId','')::uuid; v_courtesy_status:=t->>'courtesyStatus';

  -- Já cancelado pela Diretoria: devolve o registro; com a flag ligada, solta o que ficou retido
  -- (assinatura no Asaas e multa para conferência).
  select * into m from private.eva_diretoria_client_cancellations
    where empresa_id=p_empresa and product_id=v_product and client_id=v_client for update;
  if m.id is not null and v_contract is null and (v_courtesy_status is distinct from 'ATIVA') then
    if m.asaas_effect='RETIDO_FLAG' and v_flag then
      insert into private.eva_finance_contract_provider_cancels(empresa_id,cancellation_id,contract_id,subscription_id,account_ref,provider_subscription_id)
      select x2.empresa_id,x2.id,x2.contract_id,sub.id,sub.account_ref,sub.provider_subscription_id
        from private.eva_finance_contract_cancellations x2
        join private.eva_patient_plan_subscriptions sub on sub.contract_id=x2.contract_id and sub.empresa_id=x2.empresa_id
        where x2.id=m.contract_cancellation_id and sub.provider_subscription_id is not null
          and not exists(select 1 from private.eva_finance_contract_provider_cancels k where k.cancellation_id=x2.id)
      on conflict do nothing;
      get diagnostics v_released=row_count;
      update private.eva_diretoria_client_cancellations set asaas_effect='NA_FILA',updated_at=now() where id=m.id returning * into m;
      update public.eva_data_quality_issues set status='RESOLVED',resolved_at=now()
        where empresa_id=p_empresa and entity_type='finance.contract_cancellation' and entity_id=m.contract_cancellation_id
          and issue_code='diretoria_cancel_asaas_retido' and status='OPEN';
    end if;
    if m.fine_effect='RETIDA_FLAG' and v_flag then
      update private.eva_diretoria_client_cancellations set fine_effect='NA_FILA',updated_at=now() where id=m.id returning * into m;
      update public.eva_data_quality_issues set status='RESOLVED',resolved_at=now()
        where empresa_id=p_empresa and entity_type='finance.contract_cancellation' and entity_id=m.contract_cancellation_id
          and issue_code='diretoria_multa_retida' and status='OPEN';
      v_fine_released:=true;
    end if;
    return jsonb_build_object('status','CANCELADO','clientId',v_client,'contractId',m.contract_id,'courtesyId',m.courtesy_id,
      'asaas',m.asaas_effect,'lsx',m.lsx_effect,'multa',m.fine_effect,'fineCents',m.fine_cents,
      'released',v_released>0 or v_fine_released,
      'statusAfter',public.eva_client_status_resolve(p_empresa,v_client)->>'status','replayed',true,'externalEffects',false);
  end if;
  if v_contract is null and v_courtesy_status is distinct from 'ATIVA' and v_courtesy_status is distinct from 'CANCELADA' then
    raise exception 'Este cliente não tem plano nem cortesia para cancelar.' using errcode='22023', hint='diretoria_cancelar_sem_plano';
  end if;

  -- A multa pela regra (fidelity_quote); dispensar exige motivo.
  if v_contract is not null then
    q:=private.eva_finance_contract_fidelity_quote(v_contract,now());
    v_fine:=coalesce((q->>'fineCents')::bigint,0);
  end if;
  if v_fine>0 and not p_apply_fee and coalesce(length(v_waive_reason),0) not between 3 and 500 then
    raise exception 'Escreva o motivo para dispensar a multa.' using errcode='22023', hint='diretoria_cancelar_motivo_dispensa';
  end if;
  v_fine_effect:=case when v_fine=0 then 'SEM_MULTA' when not p_apply_fee then 'DISPENSADA'
    when v_flag then 'NA_FILA' else 'RETIDA_FLAG' end;

  v_before:=public.eva_client_status_resolve(p_empresa,v_client)->>'status';
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa,v_product,'client',v_client,'plan.cancelled','DIRETORIA_PLAN_CANCEL',
    jsonb_build_object('empresa_id',p_empresa,'client_id',v_client,'actor',v_actor,'source','diretoria',
      'contract_id',v_contract,'courtesy_id',case when v_courtesy_status in ('ATIVA','CANCELADA') then v_courtesy end,
      'apply_fee',p_apply_fee,'fine_cents',v_fine,'fine_effect',v_fine_effect,'access','NOW'),v_actor)
  returning id into v_event;
  if v_fine_effect='DISPENSADA' then
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
    values(p_empresa,v_product,'client',v_client,'plan.fine_waived','DIRETORIA_FINE_WAIVED',
      jsonb_build_object('empresa_id',p_empresa,'client_id',v_client,'actor',v_actor,'contract_id',v_contract,
        'fine_cents',v_fine,'source','diretoria'),v_actor);
  end if;

  -- A decisão vem antes do efeito: a função de status já lê CANCELADO no evento da cortesia, e a
  -- retenção da multa já vale quando a parcela nasce.
  insert into private.eva_diretoria_client_cancellations(empresa_id,product_id,client_id,contract_id,courtesy_id,reason,apply_fee,
    asaas_effect,lsx_effect,status_before,actor_user_id,event_id,fine_cents,fine_effect,fee_waiver_reason)
  values(p_empresa,v_product,v_client,v_contract,case when v_courtesy_status in ('ATIVA','CANCELADA') then v_courtesy end,
    btrim(p_reason),p_apply_fee,'NAO_PRECISA','PENDENTE',v_before,v_actor,v_event,v_fine,v_fine_effect,
    case when v_fine_effect='DISPENSADA' then v_waive_reason end)
  on conflict(empresa_id,product_id,client_id) do update set
    contract_id=coalesce(excluded.contract_id,private.eva_diretoria_client_cancellations.contract_id),
    courtesy_id=coalesce(excluded.courtesy_id,private.eva_diretoria_client_cancellations.courtesy_id),
    reason=excluded.reason,apply_fee=excluded.apply_fee,event_id=excluded.event_id,
    fine_cents=case when excluded.contract_id is not null then excluded.fine_cents else private.eva_diretoria_client_cancellations.fine_cents end,
    fine_effect=case when excluded.contract_id is not null then excluded.fine_effect else private.eva_diretoria_client_cancellations.fine_effect end,
    fee_waiver_reason=case when excluded.contract_id is not null then excluded.fee_waiver_reason
      else private.eva_diretoria_client_cancellations.fee_waiver_reason end,
    updated_at=now()
  returning * into m;

  if v_contract is not null then
    select coalesce(sub.provider_subscription_id is not null and sub.status<>'CANCELLED',false) into v_live_sub
      from private.eva_patient_plan_subscriptions sub where sub.contract_id=v_contract;
    x:=private.eva_finance_contract_cancel_apply(v_contract,v_actor,'DIRETORIA',q,true,not p_apply_fee,v_flag,btrim(p_reason),
      null,null,null);
    -- A retenção depende do vínculo decisão -> cancelamento: grava antes de qualquer outra leitura.
    update private.eva_diretoria_client_cancellations set contract_cancellation_id=x.id,updated_at=now()
      where id=m.id returning * into m;
    v_asaas:=case when not coalesce(v_live_sub,false) then 'NAO_PRECISA' when v_flag then 'NA_FILA' else 'RETIDO_FLAG' end;
    if v_asaas='RETIDO_FLAG' then
      insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
      values(p_empresa,v_product,'finance.contract_cancellation',x.id,'diretoria_cancel_asaas_retido','WARNING',
        jsonb_build_object('contractId',v_contract,'cancellationId',x.id,'flag','eva.diretoria_cancel_asaas'))
      on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
    end if;
    if v_fine_effect='RETIDA_FLAG' then
      insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
      values(p_empresa,v_product,'finance.contract_cancellation',x.id,'diretoria_multa_retida','WARNING',
        jsonb_build_object('contractId',v_contract,'cancellationId',x.id,'installmentId',x.fine_installment_id,
          'fineCents',x.fine_cents,'flag','eva.diretoria_cancel_asaas'))
      on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
    end if;
  end if;

  if v_courtesy_status='ATIVA' then
    -- Mesma RPC da tela de cortesia (encerra, ledger courtesy.revoked e fila LSX da cortesia).
    perform public.eva_clinic_courtesy_close(p_empresa,v_courtesy,btrim(p_reason),'CANCELADA');
    v_lsx:='FILA_CORTESIA';
  else
    v_lsx:=case when v_contract is not null then 'CONCILIACAO_FINANCEIRA' else 'JA_ENCERRADO' end;
  end if;
  update private.eva_diretoria_client_cancellations set contract_cancellation_id=coalesce(x.id,contract_cancellation_id),
    asaas_effect=v_asaas,lsx_effect=v_lsx,updated_at=now() where id=m.id returning * into m;

  -- A cortesia já gravou o status.changed (fonte 'diretoria') com o estado final; sem duplicar.
  if exists(select 1 from public.eva_event_ledger e where e.empresa_id=p_empresa and e.aggregate_type='client'
      and e.aggregate_id=v_client and e.event_type='status.changed' and e.occurred_at>=now()) then
    v_after:=public.eva_client_status_resolve(p_empresa,v_client)->>'status';
  else
    v_after:=private.eva_client_status_record_change(p_empresa,v_client,v_before,v_event,'diretoria');
  end if;
  return jsonb_build_object('status','CANCELADO','clientId',v_client,'contractId',v_contract,'courtesyId',m.courtesy_id,
    'cancellationId',x.id,'fineCents',coalesce(x.fine_cents,0),'fineReason',x.fine_reason,'feeWaived',coalesce(x.fee_waived,false),
    'multa',v_fine_effect,'fineHeld',v_fine_effect='RETIDA_FLAG',
    'accessUntil',coalesce(x.access_until,now()),'asaas',v_asaas,'lsx',v_lsx,'statusBefore',v_before,'statusAfter',v_after,
    'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean,text) from public,anon,service_role;
grant execute on function public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean,text) to authenticated;

-- A assinatura antiga (4 argumentos) continua e repassa sem motivo de dispensa.
create or replace function public.eva_diretoria_cancel_plan(p_empresa uuid, p_lead_or_contract uuid, p_reason text,
  p_apply_fee boolean default true)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
begin
  return public.eva_diretoria_cancel_plan(p_empresa,p_lead_or_contract,p_reason,p_apply_fee,null::text);
end; $$;
revoke all on function public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean) from public,anon,service_role;
grant execute on function public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean) to authenticated;

-- ── A1. Quadro do CRM: decisão da multa explícita ───────────────────────────────────────
create function public.eva_funil_acao_etapa(p_lead uuid, p_etapa text, p_motivo text, p_confirmar boolean,
  p_cobrar_multa boolean, p_motivo_dispensa text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare l public.crm_leads; s public.pipeline_stages; v_diretoria boolean:=false; v_resultado jsonb; v_nova text; v_previa jsonb;
begin
  select * into l from public.crm_leads where id=p_lead;
  if l.id is null or not coalesce(private.eva_is_member(l.empresa_id,auth.uid()),false) then
    raise exception 'Contato não encontrado ou fora da sua empresa.' using errcode='42501', hint='funil_sem_acesso';
  end if;
  select * into s from public.pipeline_stages where pipeline_id=l.pipeline_id and funnel_key=upper(btrim(coalesce(p_etapa,'')));
  if s.id is null then
    raise exception 'Etapa do funil inválida.' using errcode='22023', hint='funil_etapa_invalida';
  end if;
  if s.funnel_mode='AUTOMATICA' then
    raise exception 'A etapa "%" muda sozinha pelo pagamento. Não dá para mover à mão.', s.name
      using errcode='42501', hint='funil_etapa_automatica';
  end if;
  if s.funnel_mode<>'ACAO' then
    raise exception 'A etapa "%" é livre: mova o contato direto no quadro.', s.name using errcode='22023', hint='funil_etapa_livre';
  end if;
  begin
    perform private.eva_patient_principal_assert(l.empresa_id);
    v_diretoria:=true;
  exception when others then v_diretoria:=false;
  end;
  if s.funnel_key='DEGUSTACAO' then
    -- Regras de hoje da degustação (flag, carteira do vendedor, ex-cliente, uma por cliente).
    v_resultado:=public.eva_clinic_degustacao_grant(l.empresa_id,l.id,
      case when v_diretoria then 'DIRETORIA' else 'VENDEDOR' end,null,p_motivo);
  elsif s.funnel_key='CORTESIA' then
    if not v_diretoria then
      raise exception 'Só a Diretoria concede cortesia.' using errcode='42501', hint='funil_so_diretoria';
    end if;
    v_resultado:=public.eva_clinic_courtesy_set(l.empresa_id,array[l.id],true,p_motivo,30);
  elsif s.funnel_key='CANCELADO' then
    if not v_diretoria then
      raise exception 'Só a Diretoria cancela um cliente.' using errcode='42501', hint='funil_so_diretoria';
    end if;
    if not coalesce(p_confirmar,false) then
      raise exception 'Confirme o cancelamento antes de continuar.' using errcode='22023', hint='funil_confirmar';
    end if;
    -- 20261028290000 (A1): com multa de fidelidade, a Diretoria decide (cobrar ou dispensar com
    -- motivo) depois de ver a prévia; sem decisão, nada é cobrado nem cancelado.
    v_previa:=public.eva_diretoria_cancel_plan_quote(l.empresa_id,l.id);
    if coalesce((v_previa->>'fineCents')::bigint,0)>0 and p_cobrar_multa is null then
      raise exception 'Este cliente tem multa de fidelidade. Veja a prévia e escolha cobrar ou dispensar a multa.'
        using errcode='22023', hint='funil_multa_decisao';
    end if;
    v_resultado:=public.eva_diretoria_cancel_plan(l.empresa_id,l.id,p_motivo,coalesce(p_cobrar_multa,true),p_motivo_dispensa);
  end if;
  v_nova:=private.eva_funil_sync_lead(l.id);
  return jsonb_build_object('leadId',l.id,'etapa',s.funnel_key,
    'etapaAtual',coalesce(v_nova,(select x.funnel_key from public.pipeline_stages x join public.crm_leads y on y.stage_id=x.id where y.id=l.id)),
    'resultado',coalesce(v_resultado,'{}'::jsonb));
end; $$;
revoke all on function public.eva_funil_acao_etapa(uuid,text,text,boolean,boolean,text) from public,anon,service_role;
grant execute on function public.eva_funil_acao_etapa(uuid,text,text,boolean,boolean,text) to authenticated;

create or replace function public.eva_funil_acao_etapa(p_lead uuid, p_etapa text, p_motivo text default null,
  p_confirmar boolean default false)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
begin
  -- 20261028290000 (A1): a mesma ação, sem decisão de multa (Cancelado com multa recusa).
  return public.eva_funil_acao_etapa(p_lead,p_etapa,p_motivo,p_confirmar,null::boolean,null::text);
end; $$;
revoke all on function public.eva_funil_acao_etapa(uuid,text,text,boolean) from public,anon,service_role;
grant execute on function public.eva_funil_acao_etapa(uuid,text,text,boolean) to authenticated;

commit;
