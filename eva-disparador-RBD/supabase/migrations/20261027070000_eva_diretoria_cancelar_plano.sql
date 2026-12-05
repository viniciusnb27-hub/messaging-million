-- Telas F7 (26/10): a Diretoria cancela o plano de um cliente (pedido 15 do dono).
--
-- Antes: só existia public.eva_patient_plan_cancel, do próprio cliente no portal. O funil (#886)
-- recusava "Cancelado" com funil_cancelamento_indisponivel, e a cortesia encerrada pela Diretoria
-- como CANCELADA virava OPORTUNIDADE (caso dos 3 clientes "não contatar").
--
-- O que muda:
-- 1. A regra do cancelamento sai do corpo do paciente para um núcleo único,
--    private.eva_finance_contract_cancel_apply. O paciente continua idêntico (mesmos checks, mesma
--    resposta; md5 do corpo de produção conferido antes de trocar). A fidelidade de 12 meses e a
--    multa de 30% continuam só em private.eva_finance_contract_fidelity_quote: nada é recalculado.
-- 2. public.eva_diretoria_cancel_plan(empresa, lead ou contrato, motivo, cobrar_multa default true):
--    só Diretoria (private.eva_patient_principal_assert: perfil ativo, membro da empresa com
--    org.manage e C-Level, re-checado no banco). Cancela o contrato com o acesso cortado na hora
--    (decisão do dono 26/10), dependentes do plano encerrados no mesmo instante, multa pela regra
--    (ou dispensada com motivo), e/ou encerra a cortesia ativa como CANCELADA. Grava a decisão em
--    private.eva_diretoria_client_cancellations e o evento plan.cancelled no eva_event_ledger, e o
--    status.changed sai pela função única. Idempotente: repetir devolve replayed=true.
--    Efeitos externos pela fila que já existe:
--      * Asaas (cancelar a assinatura): private.eva_finance_contract_provider_cancels, a mesma fila
--        do cancelamento do paciente, só com o flag NOVO eva.diretoria_cancel_asaas LIGADO (nasce
--        desligado). Desligado: fica HELD, com aviso eva_data_quality_issues para o financeiro; ao
--        ligar, repetir a chamada solta a fila.
--      * LSX (inativar vidas): a cortesia enfileira na fila da cortesia (eva.clinic_courtesy) e o
--        contrato segue a reconciliação financeira; o status CANCELADO aplica na LSX pela
--        eva.lsx_status_autoapply. Todos já existem e estão desligados por padrão.
-- 3. public.eva_client_status_resolve: cortesia encerrada pela Diretoria POR CANCELAMENTO (registro
--    em eva_diretoria_client_cancellations para aquela cortesia) é CANCELADO. Cortesia que só venceu
--    ou foi encerrada sem esse registro continua OPORTUNIDADE (decisão do dono, 26/10).
-- 4. #886: se public.eva_funil_acao_etapa existir, a etapa Cancelado passa a chamar a RPC acima no
--    lugar do funil_cancelamento_indisponivel (troca exata de texto; sem o #886 nada acontece).
--
-- SECURITY DEFINER (justificativa): as RPCs públicas leem e gravam tabelas do schema private (contratos,
-- cancelamentos, assinaturas, cortesias) que o authenticated não lê; o ator é checado no corpo.
-- search_path vazio; EXECUTE só para authenticated; os helpers private não têm EXECUTE para papéis
-- da API. Nenhum provedor é chamado aqui, nenhum segredo, nenhum flag ligado.

begin;

-- Patch exato de texto num corpo vivo: exatamente uma ocorrência, o resto igual.
create function private.eva_f7_patch(p_fn regprocedure, p_old text, p_new text, p_required boolean default true)
returns boolean language plpgsql set search_path='' as $$
declare v_def text:=pg_catalog.pg_get_functiondef(p_fn); v_count integer;
begin
  v_count:=(pg_catalog.length(v_def)-pg_catalog.length(pg_catalog.replace(v_def,p_old,'')))/greatest(pg_catalog.length(p_old),1);
  if v_count<>1 then
    if p_required then raise exception 'eva_f7_patch_anchor_% (found % in %)',pg_catalog.left(p_old,40),v_count,p_fn; end if;
    return false;
  end if;
  execute pg_catalog.replace(v_def,p_old,p_new);
  return true;
end; $$;
revoke all on function private.eva_f7_patch(regprocedure,text,text,boolean) from public,anon,authenticated,service_role;

-- ── 1. Vocabulário: flag, motivos e comandos ─────────────────────────────────────────────
-- dono: a Diretoria (dono da Eva) liga e desliga eva.diretoria_cancel_asaas por empresa, com o financeiro.
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.diretoria_cancel_asaas',false) on conflict(flag_key) do nothing;

insert into public.eva_reason_codes(code,domain,title,risk_class,active)
values('DIRETORIA_PLAN_CANCEL','FINANCE','Cancelamento de plano pela Diretoria','HIGH',true)
on conflict(code) do nothing;

-- ── 2. Cancelamento: canal DIRETORIA, multa dispensada e motivo ──────────────────────────
alter table private.eva_finance_contract_cancellations
  drop constraint eva_finance_contract_cancellations_channel_check,
  add constraint eva_finance_contract_cancellations_channel_check check (channel in ('PATIENT_PORTAL','DIRETORIA')),
  add column fee_waived boolean not null default false,
  add column cancel_reason text check (cancel_reason is null or length(btrim(cancel_reason)) between 3 and 500),
  add constraint eva_finance_contract_cancellations_diretoria_reason
    check (channel<>'DIRETORIA' or cancel_reason is not null),
  add constraint eva_finance_contract_cancellations_waiver_diretoria
    check (not fee_waived or (channel='DIRETORIA' and fine_cents=0));

-- ── 3. Núcleo único do cancelamento (corpo do paciente, parametrizado) ───────────────────
-- O contrato já foi autorizado pelo chamador. p_cut_access_now: a Diretoria corta na hora;
-- o paciente mantém o ciclo pago. p_provider_cancel_allowed: marca a assinatura Asaas na fila.
create function private.eva_finance_contract_cancel_apply(
  p_contract_id uuid, p_actor uuid, p_channel text, p_quote jsonb, p_cut_access_now boolean,
  p_waive_fee boolean, p_provider_cancel_allowed boolean, p_reason text,
  p_session uuid, p_user_agent text, p_ip_hash text)
returns private.eva_finance_contract_cancellations
language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; x private.eva_finance_contract_cancellations;
  q jsonb:=p_quote; v_product uuid; v_access timestamptz; v_now timestamptz:=now();
  v_fine bigint; v_fine_installment uuid; v_id uuid:=gen_random_uuid(); today date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
  if p_actor is null or p_channel is null or p_channel not in ('PATIENT_PORTAL','DIRETORIA') or q is null then
    raise exception 'patient_plan_cancel_invalid_request' using errcode='22023';
  end if;
  select * into c from public.eva_finance_contracts where id=p_contract_id for update;
  if c.id is null or c.cancelled_at is not null or c.status not in ('draft','active','suspended') then
    raise exception 'patient_plan_not_cancellable' using errcode='42501';
  end if;
  select * into s from private.eva_patient_plan_subscriptions where contract_id=c.id for update;
  -- End of the paid cycle: the latest paid coverage of this contract.
  if c.billing_mode='POSTPAID' then
    v_access:=case when c.fidelity_starts_on is null then v_now
      else ((date_trunc('month',today)+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo') end;
  else
    select max(t) into v_access from (
      select p.coverage_until t from private.eva_patient_plan_subscription_periods p where p.subscription_id=s.id and p.status='RECEIVED'
      union all
      select ent.valid_until from public.eva_clinic_entitlements ent
        join private.eva_clinic_received_entitlements receipt on receipt.entitlement_id=ent.id
        join public.eva_finance_payments pay on pay.id=receipt.payment_id and pay.status='confirmed'
        join public.eva_finance_installments n on n.id=pay.installment_id and n.contract_id=c.id
        where ent.status='ACTIVE' and ent.entitlement_type='PA') paid;
  end if;
  v_access:=greatest(coalesce(v_access,v_now),v_now);
  -- CDC art. 49: a withdrawal undoes the purchase, so the paid cycle ends now.
  -- 26/10 (dono): cancelado pela Diretoria perde o acesso na hora.
  if q->>'fineReason'='WITHDRAWAL_PERIOD' or coalesce(p_cut_access_now,false) then v_access:=v_now; end if;
  v_fine:=case when coalesce(p_waive_fee,false) then 0 else (q->>'fineCents')::bigint end;
  if v_fine>0 then
    insert into public.eva_finance_installments(empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
    values(c.empresa_id,c.id,coalesce((select max(installment_number) from public.eva_finance_installments where contract_id=c.id),0)+1,
      private.eva_br_add_business_days(today,5),v_fine,'pending','eva_contract_fine',v_id::text)
    returning id into v_fine_installment;
  end if;
  insert into private.eva_finance_contract_cancellations(id,empresa_id,contract_id,requested_by_user_id,channel,cancelled_at,access_until,
    as_of_date,billing_mode,fidelity_starts_on,fidelity_ends_on,months_used,remaining_months,monthly_amount_cents,fine_bps,
    fine_cents,fine_reason,fine_installment_id,quote_sha256,terms_version_id,provider_cancellation_pending,native_session_id,
    user_agent,ip_hash,fee_waived,cancel_reason)
  values(v_id,c.empresa_id,c.id,p_actor,p_channel,v_now,v_access,(q->>'asOf')::date,c.billing_mode,c.fidelity_starts_on,c.fidelity_ends_on,
    (q->>'monthsUsed')::integer,(q->>'remainingMonths')::integer,c.monthly_amount_cents,3000,v_fine,q->>'fineReason',
    v_fine_installment,q->>'quoteSha256',c.terms_version_id,
    coalesce(p_provider_cancel_allowed,false) and coalesce(s.provider_subscription_id is not null and s.status<>'CANCELLED',false),
    p_session,p_user_agent,p_ip_hash,coalesce(p_waive_fee,false) and coalesce((q->>'fineCents')::bigint,0)>0,
    nullif(btrim(coalesce(p_reason,'')),''))
  returning * into x;
  if x.fine_reason='WITHDRAWAL_PERIOD' then
    insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
    values(c.empresa_id,'finance.contract_cancellation',x.id,'withdrawal_refund_required','ERROR',
      jsonb_build_object('contractId',c.id,'cancelledAt',x.cancelled_at,'payments',coalesce((
        select jsonb_agg(jsonb_build_object('paymentId',pay.id,'provider',pay.provider,'providerPaymentId',pay.provider_payment_id,
          'amountCents',pay.amount_cents,'paidAt',pay.paid_at) order by pay.paid_at)
        from public.eva_finance_payments pay join public.eva_finance_installments n on n.id=pay.installment_id
        where n.contract_id=c.id and pay.status='confirmed'),'[]'::jsonb)))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
  end if;
  -- A withdrawal (20261023110400) or a Diretoria cancel ends the paid PA with the access.
  if x.fine_reason='WITHDRAWAL_PERIOD' or coalesce(p_cut_access_now,false) then
    update public.eva_clinic_entitlements ent
      set status='EXPIRED',
          valid_until=greatest(ent.valid_from,least(coalesce(ent.valid_until,x.access_until),x.access_until)),
          updated_at=now()
      from private.eva_clinic_received_entitlements receipt
        join public.eva_finance_payments pay on pay.id=receipt.payment_id and pay.status='confirmed'
        join public.eva_finance_installments n on n.id=pay.installment_id and n.contract_id=c.id
      where receipt.entitlement_id=ent.id and ent.entitlement_type='PA' and ent.status='ACTIVE';
  end if;
  v_product:=coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',
    (select o.sale_product_id::text from public.eva_finance_offers o where o.id=c.offer_id))::uuid;
  if s.id is not null and s.status<>'CANCELLED' then
    update private.eva_patient_plan_subscriptions set status='CANCELLED',version=version+1,updated_at=now() where id=s.id;
  end if;
  update public.eva_finance_contracts set status='cancelled',cancelled_at=coalesce(cancelled_at,x.cancelled_at),
    cancellation_reason=coalesce(cancellation_reason,case p_channel when 'DIRETORIA' then 'DIRETORIA' else 'CUSTOMER_REQUEST' end),
    updated_at=now() where id=c.id;
  -- Dependents keep the plan until the same cutoff.
  update public.eva_client_relationships set status='ENDED',valid_until=x.access_until
    where empresa_id=c.empresa_id and product_id=v_product and responsible_client_id=c.source_lead_id
      and relationship_type='DEPENDENT' and status='ACTIVE' and metadata->>'patientPlanContractId'=c.id::text;
  if s.id is not null then
    perform private.eva_patient_plan_subscription_record(s.id,'cancelled',jsonb_build_object(
      'providerCancellationPending',x.provider_cancellation_pending,'cancellationId',x.id,'fineCents',x.fine_cents,
      'accessUntil',x.access_until)||case when p_channel='DIRETORIA' then jsonb_build_object('channel','DIRETORIA') else '{}'::jsonb end);
  end if;
  return x;
end; $$;
revoke all on function private.eva_finance_contract_cancel_apply(uuid,uuid,text,jsonb,boolean,boolean,boolean,text,uuid,text,text)
  from public,anon,authenticated,service_role;

-- O cancelamento do paciente passa a usar o núcleo. Mesma assinatura, checks e resposta.
do $$
begin
  if (select md5(prosrc) from pg_proc where oid='public.eva_patient_plan_cancel(uuid,text,text,text)'::regprocedure)
     is distinct from '17563b074510bfefe863f0219a96036e' then
    raise exception 'eva_patient_plan_cancel changed since 20261023110400; refazer o F7 sobre o corpo novo';
  end if;
end $$;

create or replace function public.eva_patient_plan_cancel(p_contract_id uuid, p_quote_sha256 text, p_user_agent text default null, p_ip_hash text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts:=private.eva_patient_contract_holder(p_contract_id);
  x private.eva_finance_contract_cancellations; q jsonb; v_session text:=auth.jwt()->>'session_id'; v_agent text;
begin
  if coalesce(p_quote_sha256,'') !~ '^[0-9a-f]{64}$' or (p_ip_hash is not null and p_ip_hash !~ '^[0-9a-f]{64}$') then
    raise exception 'patient_plan_cancel_invalid_request' using errcode='22023';
  end if;
  select * into c from public.eva_finance_contracts where id=c.id for update;
  select * into x from private.eva_finance_contract_cancellations where contract_id=c.id;
  if x.id is not null then
    if x.requested_by_user_id is distinct from uid then raise exception 'patient_contract_access_denied' using errcode='42501'; end if;
    return jsonb_build_object('status','CANCELLED','contractId',c.id,'cancelledAt',x.cancelled_at,'accessUntil',x.access_until,
      'fineCents',x.fine_cents,'remainingMonths',x.remaining_months,'fineReason',x.fine_reason,
      'fineInstallmentId',x.fine_installment_id,'providerCancellationPending',x.provider_cancellation_pending,
      'replayed',true,'externalEffects',false);
  end if;
  if c.cancelled_at is not null or c.status not in ('draft','active','suspended') then
    raise exception 'patient_plan_not_cancellable' using errcode='42501';
  end if;
  q:=private.eva_finance_contract_fidelity_quote(c.id,now());
  if q->>'quoteSha256' is distinct from p_quote_sha256 then
    raise exception 'patient_plan_cancel_quote_changed' using errcode='22023';
  end if;
  v_agent:=nullif(left(btrim(regexp_replace(coalesce(p_user_agent,''),'[[:cntrl:]]','','g')),512),'');
  x:=private.eva_finance_contract_cancel_apply(c.id,uid,'PATIENT_PORTAL',q,false,false,true,null,
    case when coalesce(v_session,'') ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then v_session::uuid end,
    v_agent,p_ip_hash);
  return jsonb_build_object('status','CANCELLED','contractId',c.id,'cancelledAt',x.cancelled_at,'accessUntil',x.access_until,
    'fineCents',x.fine_cents,'remainingMonths',x.remaining_months,'fineReason',x.fine_reason,
    'fineInstallmentId',x.fine_installment_id,'providerCancellationPending',x.provider_cancellation_pending,
    'replayed',false,'externalEffects',false);
end; $$;
-- Mesma ACL de antes (create or replace já mantém; repetido para ficar explícito).
revoke all on function public.eva_patient_plan_cancel(uuid,text,text,text) from public,anon,service_role;
grant execute on function public.eva_patient_plan_cancel(uuid,text,text,text) to authenticated;

-- ── 4. Decisão da Diretoria (fonte do CANCELADO da cortesia) ─────────────────────────────
create table private.eva_diretoria_client_cancellations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  client_id uuid not null references public.crm_leads(id) on delete restrict,
  contract_id uuid references public.eva_finance_contracts(id) on delete restrict,
  contract_cancellation_id uuid references private.eva_finance_contract_cancellations(id) on delete restrict,
  courtesy_id uuid references private.eva_clinic_courtesies(id) on delete restrict,
  reason text not null check (length(btrim(reason)) between 3 and 500),
  apply_fee boolean not null,
  asaas_effect text not null check (asaas_effect in ('NAO_PRECISA','NA_FILA','RETIDO_FLAG')),
  lsx_effect text not null check (lsx_effect ~ '^[A-Z_]{2,40}$'),
  status_before text,
  actor_user_id uuid not null references auth.users(id),
  event_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (contract_id is not null or courtesy_id is not null)
);
create unique index eva_diretoria_client_cancellations_client_uq
  on private.eva_diretoria_client_cancellations(empresa_id,product_id,client_id);
create index eva_diretoria_client_cancellations_courtesy_idx
  on private.eva_diretoria_client_cancellations(courtesy_id) where courtesy_id is not null;
alter table private.eva_diretoria_client_cancellations enable row level security;
create policy eva_diretoria_client_cancellations_deny on private.eva_diretoria_client_cancellations
  for all using (false) with check (false);
revoke all on private.eva_diretoria_client_cancellations from public,anon,authenticated,service_role;

-- Alvo: o contrato cancelável e a cortesia do cliente (um id de contrato ou de lead).
create function private.eva_diretoria_cancel_target(p_empresa uuid, p_product uuid, p_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_client uuid; v_contract uuid; k private.eva_clinic_courtesies; st jsonb; v_n integer;
begin
  select c.source_lead_id,c.id into v_client,v_contract from public.eva_finance_contracts c
    where c.id=p_id and c.empresa_id=p_empresa;
  if v_contract is null then
    select l.id into v_client from public.crm_leads l where l.id=p_id and l.empresa_id=p_empresa;
  end if;
  if v_client is null then
    raise exception 'Cliente ou contrato não encontrado nesta empresa.' using errcode='42501', hint='diretoria_cancelar_sem_acesso';
  end if;
  if v_contract is not null then
    if not exists(select 1 from public.eva_finance_contracts c where c.id=v_contract and c.cancelled_at is null
        and c.status in ('draft','active','suspended')) then
      v_contract:=null;
    end if;
  else
    st:=private.eva_patient_plan_financial_state(p_empresa,p_product,v_client);
    select c.id into v_contract from public.eva_finance_contracts c
      where c.id=nullif(st->>'contractId','')::uuid and c.empresa_id=p_empresa and c.source_lead_id=v_client
        and c.cancelled_at is null and c.status in ('draft','active','suspended');
    if v_contract is null then
      select count(*)::integer,(array_agg(c.id order by c.created_at desc))[1] into v_n,v_contract
        from public.eva_finance_contracts c
        where c.empresa_id=p_empresa and c.source_lead_id=v_client and c.cancelled_at is null
          and c.status in ('draft','active','suspended')
          and (c.commercial_snapshot ? 'patientPlan' or c.billing_mode='POSTPAID')
          and coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',
            (select o.sale_product_id::text from public.eva_finance_offers o where o.id=c.offer_id))=p_product::text;
      if v_n>1 then
        raise exception 'Este cliente tem mais de um plano aberto. Escolha o contrato a cancelar.' using errcode='22023',
          hint='diretoria_cancelar_varios_contratos';
      end if;
    end if;
  end if;
  select * into k from private.eva_clinic_courtesies where empresa_id=p_empresa and product_id=p_product and client_id=v_client;
  -- Cortesia que só venceu (ATIVA com a data passada) não é cancelada: segue OPORTUNIDADE.
  return jsonb_build_object('clientId',v_client,'contractId',v_contract,'courtesyId',k.id,
    'courtesyStatus',case when k.status='ATIVA' and k.ends_at<=now() then 'VENCIDA' else k.status end);
end; $$;
revoke all on function private.eva_diretoria_cancel_target(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Prévia para a tela: o que vai ser cancelado e a multa pela regra (sem gravar nada).
create function public.eva_diretoria_cancel_plan_quote(p_empresa uuid, p_lead_or_contract uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); t jsonb; q jsonb;
begin
  t:=private.eva_diretoria_cancel_target(p_empresa,v_product,p_lead_or_contract);
  if t->>'contractId' is not null then q:=private.eva_finance_contract_fidelity_quote((t->>'contractId')::uuid,now()); end if;
  return jsonb_build_object('clientId',t->'clientId','contractId',t->'contractId','courtesyId',t->'courtesyId',
    'courtesyStatus',t->'courtesyStatus',
    'statusNow',public.eva_client_status_resolve(p_empresa,(t->>'clientId')::uuid)->>'status',
    'fineCents',coalesce((q->>'fineCents')::bigint,0),'fineReason',q->>'fineReason','remainingMonths',(q->>'remainingMonths')::integer,
    'canCancel',t->>'contractId' is not null or t->>'courtesyStatus' in ('ATIVA','CANCELADA')
      or exists(select 1 from private.eva_diretoria_client_cancellations m where m.empresa_id=p_empresa
        and m.product_id=v_product and m.client_id=(t->>'clientId')::uuid),
    'accessCut','NOW','externalEffects',false);
end; $$;
revoke all on function public.eva_diretoria_cancel_plan_quote(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_diretoria_cancel_plan_quote(uuid,uuid) to authenticated;

-- ── 5. RPC: cancelar plano pela Diretoria ────────────────────────────────────────────────
create function public.eva_diretoria_cancel_plan(p_empresa uuid, p_lead_or_contract uuid, p_reason text,
  p_apply_fee boolean default true)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); v_actor uuid:=auth.uid();
  t jsonb; v_client uuid; v_contract uuid; v_courtesy uuid; v_courtesy_status text; m private.eva_diretoria_client_cancellations;
  x private.eva_finance_contract_cancellations; q jsonb; v_before text; v_after text; v_asaas text:='NAO_PRECISA'; v_lsx text;
  v_flag boolean:=private.eva_patient_plan_flag(p_empresa,'eva.diretoria_cancel_asaas'); v_event uuid; v_released integer:=0;
  v_live_sub boolean:=false;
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

  -- Já cancelado pela Diretoria: devolve o registro; com o flag ligado, solta a fila do Asaas retida.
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
    return jsonb_build_object('status','CANCELADO','clientId',v_client,'contractId',m.contract_id,'courtesyId',m.courtesy_id,
      'asaas',m.asaas_effect,'lsx',m.lsx_effect,'released',v_released>0,
      'statusAfter',public.eva_client_status_resolve(p_empresa,v_client)->>'status','replayed',true,'externalEffects',false);
  end if;
  if v_contract is null and v_courtesy_status is distinct from 'ATIVA' and v_courtesy_status is distinct from 'CANCELADA' then
    raise exception 'Este cliente não tem plano nem cortesia para cancelar.' using errcode='22023', hint='diretoria_cancelar_sem_plano';
  end if;

  v_before:=public.eva_client_status_resolve(p_empresa,v_client)->>'status';
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa,v_product,'client',v_client,'plan.cancelled','DIRETORIA_PLAN_CANCEL',
    jsonb_build_object('empresa_id',p_empresa,'client_id',v_client,'actor',v_actor,'source','diretoria',
      'contract_id',v_contract,'courtesy_id',case when v_courtesy_status in ('ATIVA','CANCELADA') then v_courtesy end,
      'apply_fee',p_apply_fee,'access','NOW'),v_actor)
  returning id into v_event;

  -- A decisão vem antes do efeito: a função de status já lê CANCELADO no evento da cortesia.
  insert into private.eva_diretoria_client_cancellations(empresa_id,product_id,client_id,contract_id,courtesy_id,reason,apply_fee,
    asaas_effect,lsx_effect,status_before,actor_user_id,event_id)
  values(p_empresa,v_product,v_client,v_contract,case when v_courtesy_status in ('ATIVA','CANCELADA') then v_courtesy end,
    btrim(p_reason),p_apply_fee,'NAO_PRECISA','PENDENTE',v_before,v_actor,v_event)
  on conflict(empresa_id,product_id,client_id) do update set
    contract_id=coalesce(excluded.contract_id,private.eva_diretoria_client_cancellations.contract_id),
    courtesy_id=coalesce(excluded.courtesy_id,private.eva_diretoria_client_cancellations.courtesy_id),
    reason=excluded.reason,apply_fee=excluded.apply_fee,event_id=excluded.event_id,updated_at=now()
  returning * into m;

  if v_contract is not null then
    q:=private.eva_finance_contract_fidelity_quote(v_contract,now());
    select coalesce(sub.provider_subscription_id is not null and sub.status<>'CANCELLED',false) into v_live_sub
      from private.eva_patient_plan_subscriptions sub where sub.contract_id=v_contract;
    x:=private.eva_finance_contract_cancel_apply(v_contract,v_actor,'DIRETORIA',q,true,not p_apply_fee,v_flag,btrim(p_reason),
      null,null,null);
    v_asaas:=case when not coalesce(v_live_sub,false) then 'NAO_PRECISA' when v_flag then 'NA_FILA' else 'RETIDO_FLAG' end;
    if v_asaas='RETIDO_FLAG' then
      insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
      values(p_empresa,v_product,'finance.contract_cancellation',x.id,'diretoria_cancel_asaas_retido','WARNING',
        jsonb_build_object('contractId',v_contract,'cancellationId',x.id,'flag','eva.diretoria_cancel_asaas'))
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
    'accessUntil',coalesce(x.access_until,now()),'asaas',v_asaas,'lsx',v_lsx,'statusBefore',v_before,'statusAfter',v_after,
    'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean) from public,anon,service_role;
grant execute on function public.eva_diretoria_cancel_plan(uuid,uuid,text,boolean) to authenticated;

-- ── 6. Status: cortesia cancelada pela Diretoria é CANCELADO ────────────────────────────
select private.eva_f7_patch('public.eva_client_status_resolve(uuid,uuid)'::regprocedure,
$o$    -- The courtesy ended without a paid plan: an opportunity, never CANCELADO.
    v_status:='OPORTUNIDADE';
    v_since:=least((st->>'courtesyUntil')::timestamptz,pg_catalog.now());$o$,
$n$    -- The courtesy ended without a paid plan: an opportunity, never CANCELADO.
    v_status:='OPORTUNIDADE';
    v_since:=least((st->>'courtesyUntil')::timestamptz,pg_catalog.now());
    -- 20261027070000 (F7): the Diretoria cancelled this courtesy (eva_diretoria_cancel_plan): CANCELADO.
    if exists(select 1 from private.eva_diretoria_client_cancellations m
        where m.empresa_id=p_empresa and m.client_id=p_client_id and m.courtesy_id=nullif(st->>'clinicCourtesyId','')::uuid) then
      v_status:='CANCELADO';
      select m.created_at into v_since from private.eva_diretoria_client_cancellations m
        where m.empresa_id=p_empresa and m.client_id=p_client_id and m.courtesy_id=nullif(st->>'clinicCourtesyId','')::uuid;
    end if;$n$);

-- ── 7. #886: a etapa Cancelado do funil chama a RPC (só se o funil existir) ─────────────
do $$
begin
  if to_regprocedure('public.eva_funil_acao_etapa(uuid,text,text,boolean)') is null then
    raise notice 'F7: eva_funil_acao_etapa ausente (#886 fora da base); nada a ligar';
    return;
  end if;
  perform private.eva_f7_patch('public.eva_funil_acao_etapa(uuid,text,text,boolean)'::regprocedure,
$o$    raise exception 'O cancelamento pela Diretoria ainda não está disponível. Hoje o cliente cancela pelo portal; a etapa muda sozinha quando isso acontecer.'
      using errcode='0A000', hint='funil_cancelamento_indisponivel';$o$,
$n$    -- 20261027070000 (F7): cancelamento pela Diretoria (acesso cortado na hora, multa pela regra).
    v_resultado:=public.eva_diretoria_cancel_plan(l.empresa_id,l.id,p_motivo,true);$n$);
  perform private.eva_f7_patch('public.eva_funil_acao_etapa(uuid,text,text,boolean)'::regprocedure,
$o$    -- Não existe RPC de cancelamento pela Diretoria: o único cancelamento é o do cliente no
    -- portal (eva_patient_plan_cancel, com a multa de fidelidade). Recusa sem efeito até a
    -- frente Financeiro publicar a RPC; a etapa muda sozinha quando o contrato for cancelado.
$o$,'',false);
  raise notice 'F7: eva_funil_acao_etapa ligada a eva_diretoria_cancel_plan';
end $$;

drop function private.eva_f7_patch(regprocedure,text,text,boolean);

commit;
