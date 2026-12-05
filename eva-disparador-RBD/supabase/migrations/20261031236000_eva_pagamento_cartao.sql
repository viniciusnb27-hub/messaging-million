-- F10 (Trem 47): cartão de crédito recorrente pela fatura do Asaas, pagamento numa tela só
-- no portal e aviso de recusa de cobrança no cartão. Tudo atrás de flags DESLIGADAS.
--
-- Cartão: a assinatura mensal do Asaas é criada com billingType CREDIT_CARD e SEM dados de
-- cartão. O paciente informa o cartão na própria fatura do Asaas (invoiceUrl), que guarda o
-- token; as próximas mensalidades são cobradas no mesmo cartão pelo Asaas. A EVA nunca recebe,
-- grava ou registra número, validade ou CVV. Com eva.pagamento_cartao desligada, o pedido de
-- cartão é recusado (patient_subscription_card_disabled) e o PIX segue exatamente como hoje.
-- O cartão também exige eva.asaas_cartao_confirmado (F1: baixa no PAYMENT_CONFIRMED do cartão);
-- sem ela o 1º pagamento só baixaria no RECEIVED (~D+30) e o paciente pagaria sem acesso, então o
-- pedido é recusado (patient_subscription_card_requires_confirmed). Com as duas desligadas, igual:
-- toda assinatura existente e toda assinatura nova sem pedido de cartão fica com
-- billing_type = 'PIX' (padrão da coluna).
--
-- Aviso de recusa (decisão do dono 29/10: "cartão vencendo" = aviso na recusa de cobrança no
-- cartão): o Asaas não informa a validade do cartão, mas avisa a recusa
-- (PAYMENT_CREDIT_CARD_CAPTURE_REFUSED / PAYMENT_REPROVED_BY_RISK_ANALYSIS), que a caixa de
-- eventos já guarda. O tick só lê a caixa e grava um evento no eva_event_ledger
-- (patient.card.charge_refused, motivo PAYMENT_CARD_REFUSED) para a régua/Flow do CRM.
-- Não envia nada a ninguém.
--
-- SECURITY DEFINER (justificativa): as funções leem o schema private (assinaturas, caixa de
-- eventos, flags), que nenhum papel da API alcança. search_path vazio, nomes qualificados.
-- eva_patient_payment_options: só a sessão do paciente (private.eva_patient_auth_session_allowed).
-- eva_patient_card_refusal_tick: só service_role (o agendador) e confere auth.role().
begin;

-- dono: a Diretoria (dono da Eva) liga e desliga eva.pagamento_cartao por empresa, com o financeiro.
-- dono: a Diretoria (dono da Eva) liga e desliga eva.checkout_tela_unica por empresa.
-- dono: a Diretoria (dono da Eva) liga e desliga eva.pagamento_cartao_aviso_recusa por empresa.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.pagamento_cartao', false, '{}'::jsonb),
       ('eva.checkout_tela_unica', false, '{}'::jsonb),
       ('eva.pagamento_cartao_aviso_recusa', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

insert into public.eva_reason_codes(code, domain, title, risk_class, active)
values ('PAYMENT_CARD_REFUSED', 'FINANCE', 'Cobrança da mensalidade recusada no cartão de crédito', 'MEDIUM', true)
on conflict (code) do nothing;

-- Forma de pagamento da assinatura. Padrão PIX: nada do que existe muda.
alter table private.eva_patient_plan_subscriptions
  add column if not exists billing_type text not null default 'PIX'
    check (billing_type in ('PIX', 'CREDIT_CARD'));

-- Troca de texto exata na função atual (mesmo padrão de 20261024220300 e 20261027190000):
-- falha se o trecho não existir uma vez só, e confere que a segurança da função não mudou.
create function private.eva_f10_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'f10_patch_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'f10_patch_security_changed: %', p_target;
  end if;
end; $$;
revoke all on function private.eva_f10_patch(regprocedure, text, text) from public, anon, authenticated, service_role;

-- 1. claim: o comando interno do pagamento não recebe a chave nova.
select private.eva_f10_patch('public.eva_patient_plan_subscription_command(uuid,text,jsonb)',
 $old$result:=public.eva_patient_plan_checkout_command(p_actor_user_id,'claim',p_input);$old$,
 $new$if p_input ? 'billingType' and coalesce(p_input->>'billingType','') not in ('PIX','CREDIT_CARD') then
   raise exception 'patient_subscription_billing_type_invalid' using errcode='22023'; end if;
  result:=public.eva_patient_plan_checkout_command(p_actor_user_id,'claim',p_input-'billingType');$new$);

-- 2. claim: a forma de pagamento é decidida uma vez, na criação da assinatura, e só vira
--    cartão com a flag ligada. Assinatura já existente mantém a forma que tem.
select private.eva_f10_patch('public.eva_patient_plan_subscription_command(uuid,text,jsonb)',
 $old$values(i.contract_id,i.id,i.empresa_id,i.product_id,p_actor_user_id,i.external_reference,n.amount_cents,n.due_date) returning * into s;$old$,
 $new$values(i.contract_id,i.id,i.empresa_id,i.product_id,p_actor_user_id,i.external_reference,n.amount_cents,n.due_date) returning * into s;
   -- 20261031236000: cartão recorrente pela fatura do Asaas, só com eva.pagamento_cartao.
   if p_input->>'billingType'='CREDIT_CARD' then
    if not coalesce(private.eva_chips_flag(i.empresa_id,'eva.pagamento_cartao'),false) then
     raise exception 'patient_subscription_card_disabled' using errcode='42501'; end if;
    if not coalesce(private.eva_chips_flag(i.empresa_id,'eva.asaas_cartao_confirmado'),false) then
     raise exception 'patient_subscription_card_requires_confirmed' using errcode='55000'; end if;
    update private.eva_patient_plan_subscriptions set billing_type='CREDIT_CARD' where id=s.id returning * into s;
   end if;$new$);

-- 3. context: devolve a forma gravada (era sempre PIX).
select private.eva_f10_patch('public.eva_patient_plan_subscription_command(uuid,text,jsonb)',
 $old$'accountRef',s.account_ref,'status',i.status,'cycle','MONTHLY','billingType','PIX'); end if;$old$,
 $new$'accountRef',s.account_ref,'status',i.status,'cycle','MONTHLY','billingType',s.billing_type); end if;$new$);

-- 4. finish/reconcile: o recibo do Asaas tem de bater com a forma gravada.
select private.eva_f10_patch('public.eva_patient_plan_subscription_command(uuid,text,jsonb)',
 $old$p_input->>'billingType' is distinct from 'PIX'$old$,
 $new$p_input->>'billingType' is distinct from s.billing_type$new$);

drop function private.eva_f10_patch(regprocedure, text, text);

-- Opções de pagamento que o portal mostra. Erro ou flag desligada = fluxo de hoje (só PIX).
create function public.eva_patient_payment_options()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_scope jsonb; v_empresa uuid;
begin
  if not coalesce(private.eva_patient_auth_session_allowed(), false) then
    raise exception 'patient_plan_access_denied' using errcode='42501';
  end if;
  v_scope := private.eva_patient_plan_scope(auth.uid(), false);
  v_empresa := (v_scope->>'empresaId')::uuid;
  return jsonb_build_object(
    -- Cartão só aparece se a baixa no PAYMENT_CONFIRMED do cartão (F1) também estiver ligada.
    'cardEnabled', coalesce(private.eva_chips_flag(v_empresa, 'eva.pagamento_cartao'), false)
      and coalesce(private.eva_chips_flag(v_empresa, 'eva.asaas_cartao_confirmado'), false),
    'singleScreen', coalesce(private.eva_chips_flag(v_empresa, 'eva.checkout_tela_unica'), false),
    'externalEffects', false);
end; $$;
revoke all on function public.eva_patient_payment_options() from public, anon, service_role;
grant execute on function public.eva_patient_payment_options() to authenticated;

-- Um aviso por evento de recusa da caixa (nunca dois).
create table private.eva_patient_card_refusal_notices (
  id uuid primary key default gen_random_uuid(),
  inbox_id uuid not null unique references private.eva_finance_asaas_event_inbox(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  subscription_id uuid not null references private.eva_patient_plan_subscriptions(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  provider_payment_id text not null,
  event_type text not null check (event_type in ('PAYMENT_CREDIT_CARD_CAPTURE_REFUSED', 'PAYMENT_REPROVED_BY_RISK_ANALYSIS')),
  ledger_event_id uuid not null,
  created_at timestamptz not null default now()
);
alter table private.eva_patient_card_refusal_notices enable row level security;
revoke all on private.eva_patient_card_refusal_notices from public, anon, authenticated, service_role;
create policy eva_patient_card_refusal_notices_finance_read on private.eva_patient_card_refusal_notices
  for select to authenticated using ((select private.eva_n4_finance_reader(empresa_id)));

-- Cursor por empresa: cada rodada lê só os eventos de recusa novos (received_at, id) daquela
-- empresa. Na primeira rodada com a flag ligada, começa dos últimos 30 dias.
create table private.eva_patient_card_refusal_cursors (
  empresa_id uuid primary key references public.crm_empresas(id) on delete restrict,
  last_received_at timestamptz not null,
  last_inbox_id uuid not null,
  updated_at timestamptz not null default now()
);
alter table private.eva_patient_card_refusal_cursors enable row level security;
revoke all on private.eva_patient_card_refusal_cursors from public, anon, authenticated, service_role;
create policy eva_patient_card_refusal_cursors_finance_read on private.eva_patient_card_refusal_cursors
  for select to authenticated using ((select private.eva_n4_finance_reader(empresa_id)));

-- Índice parcial só dos eventos de recusa (aditivo; não muda nada na caixa nem no worker).
create index if not exists eva_finance_asaas_event_inbox_card_refusal_idx
  on private.eva_finance_asaas_event_inbox (empresa_id, received_at, id)
  where normalized_event->>'eventType' in ('PAYMENT_CREDIT_CARD_CAPTURE_REFUSED', 'PAYMENT_REPROVED_BY_RISK_ANALYSIS');

-- Lê a caixa de eventos (sem alterar nada nela) e grava o evento da recusa no ledger.
create function public.eva_patient_card_refusal_tick(p_limit integer default 100)
returns jsonb language plpgsql security definer set search_path='' as $$
declare e record; r record; v_event uuid; v_noticed integer := 0; v_scanned integer := 0;
  v_cursor private.eva_patient_card_refusal_cursors;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_card_refusal_access_denied' using errcode='42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 500 then
    raise exception 'patient_card_refusal_invalid_input' using errcode='22023';
  end if;
  for e in
    select co.id from public.crm_empresas co
     where co.active and coalesce(private.eva_chips_flag(co.id, 'eva.pagamento_cartao_aviso_recusa'), false)
     order by co.id
  loop
    select * into v_cursor from private.eva_patient_card_refusal_cursors where empresa_id=e.id for update;
    for r in
      select x.id as inbox_id, x.received_at, x.account_ref, x.normalized_event->>'eventType' as event_type,
             x.normalized_event->>'paymentId' as payment_id, x.normalized_event->>'dueDate' as due_date,
             x.normalized_event->>'subscriptionId' as provider_subscription_id
        from private.eva_finance_asaas_event_inbox x
       where x.empresa_id=e.id
         and x.normalized_event->>'eventType' in ('PAYMENT_CREDIT_CARD_CAPTURE_REFUSED', 'PAYMENT_REPROVED_BY_RISK_ANALYSIS')
         and (case when v_cursor.empresa_id is null then x.received_at >= now() - interval '30 days'
                   else (x.received_at, x.id) > (v_cursor.last_received_at, v_cursor.last_inbox_id) end)
       order by x.received_at, x.id
       limit p_limit
    loop
      v_scanned := v_scanned + 1;
      insert into private.eva_patient_card_refusal_cursors(empresa_id, last_received_at, last_inbox_id)
      values (e.id, r.received_at, r.inbox_id)
      on conflict (empresa_id) do update set last_received_at=excluded.last_received_at,
        last_inbox_id=excluded.last_inbox_id, updated_at=now();
      continue when exists (select 1 from private.eva_patient_card_refusal_notices n where n.inbox_id=r.inbox_id);
      declare s private.eva_patient_plan_subscriptions; c public.eva_finance_contracts;
      begin
        select * into s from private.eva_patient_plan_subscriptions
         where empresa_id=e.id and account_ref=r.account_ref and provider_subscription_id=r.provider_subscription_id
           and billing_type='CREDIT_CARD' and status<>'CANCELLED';
        if s.id is null then continue; end if;
        select * into c from public.eva_finance_contracts where id=s.contract_id and empresa_id=s.empresa_id;
        if c.id is null or c.cancelled_at is not null then continue; end if;
        insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
        values (e.id, s.product_id, 'finance.contract', s.contract_id, 'patient.card.charge_refused', 'PAYMENT_CARD_REFUSED',
          jsonb_build_object('motivo', 'cartao_recusado', 'contractId', s.contract_id, 'clientId', c.source_lead_id,
            'subscriptionId', s.id, 'providerPaymentId', r.payment_id, 'dueDate', r.due_date,
            'providerEvent', r.event_type, 'externalEffects', false))
        returning id into v_event;
        insert into private.eva_patient_card_refusal_notices(inbox_id, empresa_id, subscription_id, contract_id, provider_payment_id, event_type, ledger_event_id)
        values (r.inbox_id, e.id, s.id, s.contract_id, r.payment_id, r.event_type, v_event);
        v_noticed := v_noticed + 1;
      end;
    end loop;
  end loop;
  return jsonb_build_object('noticed', v_noticed, 'scanned', v_scanned, 'externalEffects', false);
end; $$;
revoke all on function public.eva_patient_card_refusal_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_patient_card_refusal_tick(integer) to service_role;

notify pgrst, 'reload schema';
commit;
