-- Trem vender, frente cobranca (2.4-G): no 1º pagamento atrasado, o ciclo se ancora na data do
-- pagamento. Flag nova eva.cobranca_ancora_pagamento, desligada.
--
-- A regra diz "a data desse pagamento vira o vencimento mensal" (docs/empresa/financeiro.md §4.2). O
-- código fixa o vencimento na data do checkout: PIX de 02/11 pago em 28/11 cobre até 02/12, 4 dias por
-- um mês inteiro, e pago em 05/12 não cobre nada, porque o direito nasce EXPIRED.
--
-- Com a flag ligada, quando a 1ª cobrança é paga depois do vencimento:
--   1. A cobertura do período 0 vai até a data do pagamento + 1 mês (00:00 de São Paulo). O direito de
--      PA do pagamento acompanha. Os dependentes copiam depois, em eva_patient_plan_project_contract.
--   2. A assinatura grava anchor_due_date, e os períodos seguintes contam a partir dessa data.
--   3. Uma linha entra na fila eva_patient_plan_subscription_anchors, e o worker move o nextDueDate no
--      Asaas. O efeito externo pede também a permissão de checkout e a conexão única de produção.
--
-- Roda em eva_patient_plan_subscription_project_receipts, depois da baixa, só com pagamento confirmado.
-- Antes disso, um HELD posterior moveria a cobertura de algo não pago.
--
-- Pagou no vencimento ou antes: nada muda (decisão conservadora, sem POST no Asaas).
-- Reativação (pagou depois de cancelado) tem regra própria e não passa por aqui.
--
-- Cobrança do ciclo antigo já gerada: nunca é apagada sozinha. O worker abre alerta (MANUAL) e, se o
-- evento dela chegar, o período recusa e o evento fica HELD subscription_period_conflict.
--
-- SECURITY DEFINER (justificativa): as funções leem e gravam o schema private (períodos, assinaturas,
-- fila), sem grant para papéis da API; search_path vazio. As duas RPCs públicas só atendem
-- service_role. Os remendos mantêm OID, dono e GRANT. Migration só aditiva.
--
-- dono: a Diretoria liga eva.cobranca_ancora_pagamento por empresa depois de testar o nextDueDate no sandbox do Asaas.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.cobranca_ancora_pagamento', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

alter table private.eva_patient_plan_subscriptions add column if not exists anchor_due_date date;

create table private.eva_patient_plan_subscription_anchors (
  subscription_id uuid primary key references private.eva_patient_plan_subscriptions(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  account_ref text not null,
  anchor_due_date date not null,
  status text not null default 'PENDING' check (status in ('PENDING', 'APPLIED', 'MANUAL')),
  attempts integer not null default 0 check (attempts >= 0),
  last_code text check (last_code is null or last_code ~ '^[a-z0-9_]{1,80}$'),
  next_attempt_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index eva_patient_plan_subscription_anchors_due_idx
  on private.eva_patient_plan_subscription_anchors(empresa_id, account_ref, next_attempt_at) where status = 'PENDING';
alter table private.eva_patient_plan_subscription_anchors enable row level security;
create policy eva_patient_plan_subscription_anchors_no_direct_access on private.eva_patient_plan_subscription_anchors
  for all using (false) with check (false);
revoke all on private.eva_patient_plan_subscription_anchors from public, anon, authenticated, service_role;

create function private.eva_patient_plan_subscription_anchor(p_period_id uuid, p_inbox_id uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare p private.eva_patient_plan_subscription_periods; s private.eva_patient_plan_subscriptions;
  v_payment uuid; v_paid date; v_anchor date; v_until timestamptz;
begin
  select * into p from private.eva_patient_plan_subscription_periods where id = p_period_id for update;
  if p.id is null or p.period_no <> 0 or p.status is distinct from 'RECEIVED' then return false; end if;
  select * into s from private.eva_patient_plan_subscriptions where id = p.subscription_id for update;
  if s.id is null or s.status = 'CANCELLED' or s.anchor_due_date is not null
     or not private.eva_chips_flag(s.empresa_id, 'eva.cobranca_ancora_pagamento') then
    return false;
  end if;
  select pay.id, (pay.paid_at at time zone 'America/Sao_Paulo')::date into v_payment, v_paid
    from public.eva_finance_payments pay
   where pay.installment_id = p.installment_id and pay.provider = 'asaas'
     and pay.provider_payment_id = p.provider_payment_id and pay.status = 'confirmed';
  if v_payment is null or v_paid is null or v_paid <= p.due_date then return false; end if;

  v_anchor := (v_paid + interval '1 month')::date;
  v_until := v_anchor::timestamp at time zone 'America/Sao_Paulo';
  update private.eva_patient_plan_subscription_periods set coverage_until = v_until where id = p.id;
  update private.eva_patient_plan_subscriptions set anchor_due_date = v_anchor, version = version + 1, updated_at = now()
   where id = s.id;
  -- Pago depois do fim do período, o direito nasceu EXPIRED: volta a valer até a nova data.
  update public.eva_clinic_entitlements ent
     set valid_until = v_until, status = case when ent.status = 'EXPIRED' then 'ACTIVE' else ent.status end, updated_at = now()
    from private.eva_clinic_received_entitlements receipt
   where receipt.entitlement_id = ent.id and receipt.payment_id = v_payment and ent.status in ('ACTIVE', 'EXPIRED');
  insert into private.eva_patient_plan_subscription_anchors(subscription_id, empresa_id, product_id, account_ref, anchor_due_date)
  values (s.id, s.empresa_id, s.product_id, s.account_ref, v_anchor)
  on conflict (subscription_id) do nothing;
  perform private.eva_patient_plan_subscription_record(s.id, 'anchored',
    jsonb_build_object('periodId', p.id, 'inboxId', p_inbox_id, 'paidOn', v_paid, 'anchorDueDate', v_anchor));
  return true;
end; $$;
revoke all on function private.eva_patient_plan_subscription_anchor(uuid, uuid)
  from public, anon, authenticated, service_role;

create function public.eva_patient_plan_subscription_anchor_claim(p_empresa_id uuid, p_account_ref text, p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_rows jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or coalesce(p_account_ref, '') !~ '^[^[:space:][:cntrl:]]{1,255}$'
     or p_limit is null or p_limit not between 1 and 50 then
    raise exception 'subscription_anchor_invalid' using errcode='22023';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.cobranca_ancora_pagamento') then return '[]'::jsonb; end if;
  with claimed as (
    select a.subscription_id from private.eva_patient_plan_subscription_anchors a
     where a.empresa_id = p_empresa_id and a.account_ref = p_account_ref
       and a.status = 'PENDING' and a.next_attempt_at <= now()
     order by a.next_attempt_at, a.subscription_id
     for update skip locked
     limit p_limit
  ), updated as (
    update private.eva_patient_plan_subscription_anchors a
       set attempts = a.attempts + 1, updated_at = now(),
           next_attempt_at = now() + least(interval '6 hours', interval '5 minutes' * power(2, least(a.attempts, 7)))
      from claimed where a.subscription_id = claimed.subscription_id
    returning a.*
  )
  select coalesce(jsonb_agg(jsonb_build_object('subscriptionId', u.subscription_id,
      'providerSubscriptionId', s.provider_subscription_id, 'providerCustomerId', s.provider_customer_id,
      'externalReference', s.external_reference, 'nextDueDate', u.anchor_due_date)), '[]'::jsonb)
    into v_rows
    from updated u join private.eva_patient_plan_subscriptions s on s.id = u.subscription_id;
  return v_rows;
end; $$;
revoke all on function public.eva_patient_plan_subscription_anchor_claim(uuid, text, integer) from public, anon, authenticated;
grant execute on function public.eva_patient_plan_subscription_anchor_claim(uuid, text, integer) to service_role;

create function public.eva_patient_plan_subscription_anchor_finish(p_subscription_id uuid, p_outcome text, p_code text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare a private.eva_patient_plan_subscription_anchors; v_status text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_outcome is null or p_outcome not in ('APPLIED', 'RETRY', 'MANUAL')
     or coalesce(p_code, '') !~ '^[a-z0-9_]{1,80}$' then
    raise exception 'subscription_anchor_invalid' using errcode='22023';
  end if;
  select * into a from private.eva_patient_plan_subscription_anchors where subscription_id = p_subscription_id for update;
  if a.subscription_id is null or a.status <> 'PENDING' then
    raise exception 'subscription_anchor_invalid' using errcode='22023';
  end if;
  v_status := case when p_outcome = 'APPLIED' then 'APPLIED'
    when p_outcome = 'MANUAL' or a.attempts >= 10 then 'MANUAL' else 'PENDING' end;
  update private.eva_patient_plan_subscription_anchors set status = v_status, last_code = p_code, updated_at = now()
   where subscription_id = a.subscription_id;
  if v_status = 'MANUAL' then
    perform private.eva_cobranca_travada(a.empresa_id, a.product_id, 'finance.patient_subscription', a.subscription_id,
      'ancora_vencimento_manual', jsonb_build_object('code', p_code, 'attempts', a.attempts, 'anchorDueDate', a.anchor_due_date));
  end if;
  return jsonb_build_object('status', v_status, 'externalEffects', false);
end; $$;
revoke all on function public.eva_patient_plan_subscription_anchor_finish(uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_patient_plan_subscription_anchor_finish(uuid, text, text) to service_role;

-- Remendos de uma linha: falham se o trecho não aparecer exatamente uma vez.
do $patch$
declare v_target regprocedure; v_def text; v_acl aclitem[]; v_owner oid; v_old text; v_new text; v_item record;
begin
  for v_item in
    select * from (values
      ('private.eva_patient_plan_subscription_period(uuid,text,date)',
       $o$if expected_date is distinct from p_due_date then raise exception 'patient_subscription_period_invalid' using errcode='22023'; end if;$o$,
       $n$-- 20261109110004: ciclo ancorado no 1º pagamento. Cobrança do ciclo antigo é conflito.
 if s.anchor_due_date is not null and p_due_date>=s.anchor_due_date then
  period_no:=1+(extract(year from p_due_date)::integer-extract(year from s.anchor_due_date)::integer)*12
    +extract(month from p_due_date)::integer-extract(month from s.anchor_due_date)::integer;
  expected_date:=(s.anchor_due_date+make_interval(months=>period_no-1))::date;
  deadline:=((s.anchor_due_date+make_interval(months=>period_no))::date::timestamp at time zone 'America/Sao_Paulo');
 elsif s.anchor_due_date is not null and p_due_date>s.first_due_date then
  raise exception 'patient_subscription_period_invalid' using errcode='22023';
 end if;
 if expected_date is distinct from p_due_date then raise exception 'patient_subscription_period_invalid' using errcode='22023'; end if;$n$),
      ('private.eva_patient_plan_subscription_project_receipts(uuid[])',
       $o$perform private.eva_patient_plan_subscription_record(item.subscription_id,'received',jsonb_build_object('periodId',item.id,'inboxId',item.inbox_id));$o$,
       $n$perform private.eva_patient_plan_subscription_record(item.subscription_id,'received',jsonb_build_object('periodId',item.id,'inboxId',item.inbox_id));
  perform private.eva_patient_plan_subscription_anchor(item.id,item.inbox_id);$n$)
    ) as t(target, old_text, new_text)
  loop
    v_target := v_item.target::regprocedure; v_old := v_item.old_text; v_new := v_item.new_text;
    v_def := pg_catalog.pg_get_functiondef(v_target);
    select p.proacl, p.proowner into v_acl, v_owner from pg_catalog.pg_proc p where p.oid = v_target;
    if strpos(v_def, v_old) = 0 or strpos(substr(v_def, strpos(v_def, v_old) + length(v_old)), v_old) > 0 then
      raise exception 'subscription_anchor_patch_mismatch: %', v_target;
    end if;
    execute replace(v_def, v_old, v_new);
    if not exists (select 1 from pg_catalog.pg_proc p where p.oid = v_target
        and p.proacl is not distinct from v_acl and p.proowner = v_owner) then
      raise exception 'subscription_anchor_patch_identity_changed: %', v_target;
    end if;
  end loop;
end;
$patch$;

notify pgrst, 'reload schema';
commit;
