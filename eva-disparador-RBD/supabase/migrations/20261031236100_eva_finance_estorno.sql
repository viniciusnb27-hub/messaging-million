-- F10 (Trem 47): estorno/reembolso com aprovação de supervisor ou Diretoria. Flag DESLIGADA.
--
-- Fluxo: o financeiro pede (quem pediu, valor, motivo) → um supervisor ou a Diretoria aprova
-- ou recusa (nunca quem pediu) → a Edge eva-finance-refund executa no Asaas, só com a
-- permissão de efeito que já existe (EVA_ASAAS_CHECKOUT_ENABLED + autorização por empresa e
-- produto). Sem essa permissão nada sai da EVA e o pedido volta para "aprovado".
-- Resultado incerto (rede/5xx) fica UNKNOWN e só é conferido por GET; nunca um segundo POST.
-- O pagamento em si (eva_finance_payments.status = refunded) continua sendo marcado só pela
-- caixa de eventos do Asaas (PAYMENT_REFUNDED), como hoje: esta tabela é o pedido e a trilha.
-- Só a conta da EVA: pagamento de contrato com conta de cobrança própria (eva_billing_accounts,
-- CNPJ do cliente) é recusado (finance_refund_customer_billing_account); a chave da EVA nunca
-- estorna dinheiro de outra carteira. Resultado incerto sem saída: o aprovador fecha o pedido
-- (eva_finance_refund_resolve) depois de conferir no Asaas, com motivo.
--
-- SECURITY DEFINER (justificativa): a tabela fica no schema private, que nenhum papel da API
-- alcança. Cada RPC pública confere dentro: pedir = financeiro com escrita ou Diretoria da
-- empresa (private.eva_n4_finance_writer); decidir = supervisor ou c_level ativo da empresa,
-- ou o dono único (private.eva_finance_refund_approver), e nunca quem pediu; listar = leitura
-- financeira (private.eva_n4_finance_reader); executar = financeiro com escrita, com a flag.
-- O registro do resultado do Asaas é só do service_role (a Edge). search_path vazio.
begin;

-- dono: a Diretoria (dono da Eva) liga e desliga eva.finance_estorno por empresa, com o financeiro.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.finance_estorno', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

insert into public.eva_reason_codes(code, domain, title, risk_class, active)
values ('FINANCE_REFUND', 'FINANCE', 'Estorno ou reembolso de pagamento com aprovação', 'HIGH', true)
on conflict (code) do nothing;

create table private.eva_finance_refund_requests (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  payment_id uuid not null references public.eva_finance_payments(id) on delete restrict,
  provider text not null,
  provider_payment_id text not null check (provider_payment_id ~ '^[A-Za-z0-9_-]{1,100}$'),
  amount_cents bigint not null check (amount_cents > 0),
  full_refund boolean not null,
  reason text not null check (char_length(btrim(reason)) between 5 and 500),
  status text not null default 'REQUESTED' check (status in
    ('REQUESTED', 'APPROVED', 'REJECTED', 'DISPATCHING', 'REFUNDED', 'FAILED', 'UNKNOWN')),
  requested_by uuid not null references auth.users(id) on delete restrict,
  requested_at timestamptz not null default now(),
  decided_by uuid references auth.users(id) on delete restrict,
  decided_at timestamptz,
  decision_note text check (decision_note is null or char_length(decision_note) <= 500),
  dispatched_by uuid references auth.users(id) on delete restrict,
  dispatched_at timestamptz,
  provider_status text check (provider_status is null or provider_status ~ '^[A-Z_]{1,40}$'),
  error_code text check (error_code is null or error_code ~ '^[a-z0-9_]{1,80}$'),
  version integer not null default 1,
  updated_at timestamptz not null default now(),
  -- Quem pede nunca aprova o próprio pedido.
  check (decided_by is null or decided_by <> requested_by),
  check ((status in ('REQUESTED')) = (decided_by is null))
);
-- Um pedido aberto por pagamento.
create unique index eva_finance_refund_requests_open_uidx on private.eva_finance_refund_requests(payment_id)
  where status in ('REQUESTED', 'APPROVED', 'DISPATCHING', 'UNKNOWN');
create index eva_finance_refund_requests_empresa_idx on private.eva_finance_refund_requests(empresa_id, requested_at desc);
alter table private.eva_finance_refund_requests enable row level security;
revoke all on private.eva_finance_refund_requests from public, anon, authenticated, service_role;
create policy eva_finance_refund_requests_finance_read on private.eva_finance_refund_requests
  for select to authenticated using ((select private.eva_n4_finance_reader(empresa_id)));

-- Mesma definição de supervisor da F1 (autorização do pós-pago): supervisor com equipe ativa
-- (private.eva_has_supervised_team), Diretoria (c_level ativo da empresa) ou o dono único.
create function private.eva_finance_refund_approver(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_empresa_id is not null and auth.uid() is not null
    and private.eva_profile_is_active(auth.uid()) and (
      private.eva_is_active_single_owner(auth.uid())
      or exists (select 1 from public.crm_empresa_members m
                  where m.empresa_id=p_empresa_id and m.user_id=auth.uid() and m.active and m.role='c_level')
      or coalesce(private.eva_has_supervised_team(p_empresa_id, auth.uid()), false));
$$;

-- Contrato com conta de cobrança própria (CNPJ do cliente): fora do estorno pela EVA.
create function private.eva_finance_refund_customer_account(p_payment_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists (select 1 from public.eva_finance_payments p
    join public.eva_finance_installments i on i.id=p.installment_id
    join public.eva_finance_contracts c on c.id=i.contract_id
   where p.id=p_payment_id and c.billing_account_id is not null);
$$;
revoke all on function private.eva_finance_refund_customer_account(uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_finance_refund_approver(uuid) from public, anon, authenticated, service_role;

create function private.eva_finance_refund_event(p_request private.eva_finance_refund_requests, p_event text, p_actor uuid, p_extra jsonb default '{}'::jsonb)
returns void language sql security definer set search_path='' as $$
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_request.empresa_id, 'finance.refund_request', p_request.id, 'finance.refund.'||p_event, 'FINANCE_REFUND',
    jsonb_build_object('paymentId', p_request.payment_id, 'amountCents', p_request.amount_cents,
      'fullRefund', p_request.full_refund, 'status', p_request.status, 'requestedBy', p_request.requested_by,
      'decidedBy', p_request.decided_by, 'externalEffects', false) || coalesce(p_extra, '{}'::jsonb),
    p_actor);
$$;
revoke all on function private.eva_finance_refund_event(private.eva_finance_refund_requests, text, uuid, jsonb) from public, anon, authenticated, service_role;

-- Pedir o estorno de um pagamento confirmado (total ou parcial).
create function public.eva_finance_refund_request(p_empresa_id uuid, p_payment_id uuid, p_amount_cents bigint, p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare p public.eva_finance_payments; v_done bigint; r private.eva_finance_refund_requests;
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_n4_finance_writer(p_empresa_id) then
    raise exception 'finance_refund_access_denied' using errcode='42501';
  end if;
  if not coalesce(private.eva_chips_flag(p_empresa_id, 'eva.finance_estorno'), false) then
    raise exception 'finance_refund_disabled' using errcode='55000';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) not between 5 and 500 then
    raise exception 'finance_refund_reason_required' using errcode='22023';
  end if;
  select * into p from public.eva_finance_payments where id=p_payment_id and empresa_id=p_empresa_id for update;
  if p.id is null or p.status <> 'confirmed' or lower(p.provider) <> 'asaas'
     or coalesce(p.provider_payment_id, '') !~ '^[A-Za-z0-9_-]{1,100}$' then
    raise exception 'finance_refund_payment_not_refundable' using errcode='22023';
  end if;
  if private.eva_finance_refund_customer_account(p.id) then
    raise exception 'finance_refund_customer_billing_account' using errcode='22023';
  end if;
  select coalesce(sum(amount_cents), 0) into v_done from private.eva_finance_refund_requests
   where payment_id=p.id and status='REFUNDED';
  if p_amount_cents is null or p_amount_cents <= 0 or p_amount_cents > p.amount_cents - v_done then
    raise exception 'finance_refund_amount_invalid' using errcode='22023';
  end if;
  begin
    insert into private.eva_finance_refund_requests(empresa_id, payment_id, provider, provider_payment_id, amount_cents, full_refund, reason, requested_by)
    values (p_empresa_id, p.id, p.provider, p.provider_payment_id, p_amount_cents, v_done = 0 and p_amount_cents = p.amount_cents, btrim(p_reason), auth.uid())
    returning * into r;
  exception when unique_violation then
    raise exception 'finance_refund_already_open' using errcode='23505';
  end;
  perform private.eva_finance_refund_event(r, 'requested', auth.uid(), jsonb_build_object('reason', r.reason));
  return jsonb_build_object('id', r.id, 'status', r.status, 'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_refund_request(uuid, uuid, bigint, text) from public, anon, service_role;
grant execute on function public.eva_finance_refund_request(uuid, uuid, bigint, text) to authenticated;

-- Aprovar ou recusar: supervisor ou Diretoria, nunca quem pediu.
create function public.eva_finance_refund_decide(p_request_id uuid, p_approve boolean, p_note text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_finance_refund_requests;
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  select * into r from private.eva_finance_refund_requests where id=p_request_id for update;
  if r.id is null or not private.eva_finance_refund_approver(r.empresa_id) then
    raise exception 'finance_refund_access_denied' using errcode='42501';
  end if;
  if r.requested_by = auth.uid() then
    raise exception 'finance_refund_self_approval' using errcode='42501';
  end if;
  if p_approve is null or r.status <> 'REQUESTED' then
    raise exception 'finance_refund_not_pending' using errcode='22023';
  end if;
  if p_note is not null and char_length(p_note) > 500 then
    raise exception 'finance_refund_note_too_long' using errcode='22023';
  end if;
  update private.eva_finance_refund_requests
     set status=case when p_approve then 'APPROVED' else 'REJECTED' end, decided_by=auth.uid(), decided_at=now(),
         decision_note=nullif(btrim(coalesce(p_note, '')), ''), version=version+1, updated_at=now()
   where id=r.id returning * into r;
  perform private.eva_finance_refund_event(r, case when p_approve then 'approved' else 'rejected' end, auth.uid(),
    jsonb_build_object('note', r.decision_note));
  return jsonb_build_object('id', r.id, 'status', r.status, 'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_refund_decide(uuid, boolean, text) from public, anon, service_role;
grant execute on function public.eva_finance_refund_decide(uuid, boolean, text) to authenticated;

-- Lista para a tela (sem nome, CPF ou telefone: só números do contrato e valores).
create function public.eva_finance_refund_list(p_empresa_id uuid, p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_n4_finance_reader(p_empresa_id) then
    raise exception 'finance_refund_access_denied' using errcode='42501';
  end if;
  return jsonb_build_object(
    'enabled', coalesce(private.eva_chips_flag(p_empresa_id, 'eva.finance_estorno'), false),
    'canRequest', private.eva_n4_finance_writer(p_empresa_id),
    'canDecide', private.eva_finance_refund_approver(p_empresa_id),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', r.id, 'paymentId', r.payment_id, 'contractNumber', c.contract_number,
        'paymentAmountCents', p.amount_cents, 'amountCents', r.amount_cents, 'fullRefund', r.full_refund,
        'reason', r.reason, 'status', r.status, 'requestedAt', r.requested_at,
        'requestedByMe', r.requested_by = auth.uid(), 'decidedAt', r.decided_at,
        'decisionNote', r.decision_note, 'providerStatus', r.provider_status, 'errorCode', r.error_code)
        order by r.requested_at desc)
      from (select * from private.eva_finance_refund_requests x where x.empresa_id=p_empresa_id
             order by x.requested_at desc limit greatest(1, least(coalesce(p_limit, 50), 200))) r
      join public.eva_finance_payments p on p.id=r.payment_id
      left join public.eva_finance_installments i on i.id=p.installment_id
      left join public.eva_finance_contracts c on c.id=i.contract_id), '[]'::jsonb),
    -- Pagamentos confirmados no Asaas nos últimos 90 dias que ainda podem ser estornados.
    'refundable', coalesce((
      select jsonb_agg(jsonb_build_object('paymentId', q.id, 'contractNumber', q.contract_number,
          'paidAt', q.paid_at, 'amountCents', q.amount_cents, 'refundedCents', q.refunded,
          'openRequest', q.open_request) order by q.paid_at desc)
      from (select p.id, c.contract_number, p.paid_at, p.amount_cents,
                   coalesce((select sum(x.amount_cents) from private.eva_finance_refund_requests x
                              where x.payment_id=p.id and x.status='REFUNDED'), 0) as refunded,
                   exists (select 1 from private.eva_finance_refund_requests x where x.payment_id=p.id
                            and x.status in ('REQUESTED', 'APPROVED', 'DISPATCHING', 'UNKNOWN')) as open_request
              from public.eva_finance_payments p
              left join public.eva_finance_installments i on i.id=p.installment_id
              left join public.eva_finance_contracts c on c.id=i.contract_id
             where p.empresa_id=p_empresa_id and p.status='confirmed' and p.provider='asaas'
               and p.paid_at >= now() - interval '90 days'
               and (c.id is null or c.billing_account_id is null)
             order by p.paid_at desc limit 100) q), '[]'::jsonb),
    'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_refund_list(uuid, integer) from public, anon, service_role;
grant execute on function public.eva_finance_refund_list(uuid, integer) to authenticated;

-- Execução (Edge eva-finance-refund, com a sessão de quem executa): reserva o pedido aprovado.
-- UNKNOWN volta como RECONCILE: a Edge só consulta o Asaas (GET), nunca outro POST.
create function public.eva_finance_refund_dispatch_claim(p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_finance_refund_requests; v_product text; v_mode text;
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  select * into r from private.eva_finance_refund_requests where id=p_request_id for update;
  if r.id is null or not private.eva_n4_finance_writer(r.empresa_id) then
    raise exception 'finance_refund_access_denied' using errcode='42501';
  end if;
  if not coalesce(private.eva_chips_flag(r.empresa_id, 'eva.finance_estorno'), false) then
    raise exception 'finance_refund_disabled' using errcode='55000';
  end if;
  if private.eva_finance_refund_customer_account(r.payment_id) then
    raise exception 'finance_refund_customer_billing_account' using errcode='22023';
  end if;
  if r.status = 'APPROVED' then v_mode := 'DISPATCH';
  elsif r.status in ('UNKNOWN', 'DISPATCHING') and r.dispatched_at < now() - interval '2 minutes' then v_mode := 'RECONCILE';
  else raise exception 'finance_refund_not_dispatchable' using errcode='22023';
  end if;
  select pr.code into v_product from public.eva_finance_payments p
    join public.eva_finance_installments i on i.id=p.installment_id
    join public.eva_finance_contracts c on c.id=i.contract_id
    join public.eva_products pr on pr.id=c.product_id
   where p.id=r.payment_id;
  update private.eva_finance_refund_requests
     set status='DISPATCHING', dispatched_by=auth.uid(), dispatched_at=now(), version=version+1, updated_at=now()
   where id=r.id returning * into r;
  perform private.eva_finance_refund_event(r, 'dispatching', auth.uid(), jsonb_build_object('mode', v_mode));
  return jsonb_build_object('id', r.id, 'mode', v_mode, 'empresaId', r.empresa_id, 'productCode', v_product,
    'providerPaymentId', r.provider_payment_id, 'amountCents', r.amount_cents, 'fullRefund', r.full_refund,
    'version', r.version);
end; $$;
revoke all on function public.eva_finance_refund_dispatch_claim(uuid) from public, anon, service_role;
grant execute on function public.eva_finance_refund_dispatch_claim(uuid) to authenticated;

-- Saída humana para o incerto: o aprovador confere no painel do Asaas e fecha o pedido.
create function public.eva_finance_refund_resolve(p_request_id uuid, p_outcome text, p_note text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_finance_refund_requests;
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  select * into r from private.eva_finance_refund_requests where id=p_request_id for update;
  if r.id is null or not private.eva_finance_refund_approver(r.empresa_id) then
    raise exception 'finance_refund_access_denied' using errcode='42501';
  end if;
  -- Quem pediu o estorno nunca fecha o próprio pedido incerto: outra pessoa confere.
  if r.requested_by = auth.uid() then
    raise exception 'finance_refund_self_resolve' using errcode='42501';
  end if;
  if p_outcome is null or p_outcome not in ('REFUNDED', 'FAILED') then
    raise exception 'finance_refund_outcome_invalid' using errcode='22023';
  end if;
  if char_length(btrim(coalesce(p_note, ''))) not between 5 and 500 then
    raise exception 'finance_refund_reason_required' using errcode='22023';
  end if;
  if not (r.status = 'UNKNOWN' or (r.status = 'DISPATCHING' and r.dispatched_at < now() - interval '10 minutes')) then
    raise exception 'finance_refund_not_unknown' using errcode='22023';
  end if;
  update private.eva_finance_refund_requests
     set status=p_outcome, error_code=case when p_outcome='FAILED' then 'refund_resolved_by_hand' else null end,
         version=version+1, updated_at=now()
   where id=r.id returning * into r;
  perform private.eva_finance_refund_event(r, 'resolved', auth.uid(),
    jsonb_build_object('outcome', p_outcome, 'note', btrim(p_note), 'resolvedBy', auth.uid()));
  return jsonb_build_object('id', r.id, 'status', r.status, 'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_refund_resolve(uuid, text, text) from public, anon, service_role;
grant execute on function public.eva_finance_refund_resolve(uuid, text, text) to authenticated;

-- Resultado do Asaas, gravado só pela Edge (service_role).
--   RELEASED = nada saiu da EVA (sem permissão de efeito/conexão) → volta para APPROVED.
create function public.eva_finance_refund_dispatch_finish(p_request_id uuid, p_version integer, p_outcome text,
  p_provider_status text default null, p_error_code text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_finance_refund_requests;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'finance_refund_access_denied' using errcode='42501';
  end if;
  if p_outcome is null or p_outcome not in ('REFUNDED', 'FAILED', 'UNKNOWN', 'RELEASED') then
    raise exception 'finance_refund_outcome_invalid' using errcode='22023';
  end if;
  select * into r from private.eva_finance_refund_requests where id=p_request_id for update;
  if r.id is null or r.status <> 'DISPATCHING' or r.version is distinct from p_version then
    raise exception 'finance_refund_not_dispatching' using errcode='22023';
  end if;
  update private.eva_finance_refund_requests
     set status=case p_outcome when 'RELEASED' then 'APPROVED' else p_outcome end,
         provider_status=case when p_provider_status ~ '^[A-Z_]{1,40}$' then p_provider_status else provider_status end,
         error_code=case when p_error_code ~ '^[a-z0-9_]{1,80}$' then p_error_code else null end,
         version=version+1, updated_at=now()
   where id=r.id returning * into r;
  perform private.eva_finance_refund_event(r, lower(p_outcome), r.dispatched_by,
    jsonb_build_object('providerStatus', r.provider_status, 'errorCode', r.error_code,
      'externalEffects', p_outcome in ('REFUNDED', 'UNKNOWN')));
  return jsonb_build_object('id', r.id, 'status', r.status);
end; $$;
revoke all on function public.eva_finance_refund_dispatch_finish(uuid, integer, text, text, text) from public, anon, authenticated;
grant execute on function public.eva_finance_refund_dispatch_finish(uuid, integer, text, text, text) to service_role;

notify pgrst, 'reload schema';
commit;
