-- Cobrança de provedor sem webhook: registro da cobrança, sincronização por consulta e rota real.
--
-- Genérico por provider_key, como a caixa de eventos de 20261107120000. O provedor fala com a EVA
-- só pelo adapter; aqui o banco guarda a trava contra cobrar duas vezes e decide quem é atendido.
--
-- O que entra (só aditivo):
-- * flag eva.gateway_charge_sync, desligada: sem ela nenhuma cobrança é consultada nem reservada, e
--   a conta do provedor não conta como atendida. Soma-se a eva_billing_providers.enabled, a
--   eva.<provider_key>_gateway e a eva.gateway_event_processing, todas desligadas.
-- * private.eva_gateway_charges: uma linha por cobrança avulsa, gravada antes do envio. A API não
--   tem idempotência, então a linha é a trava: uma referência, um envio, nunca outro.
--   DISPATCHING -> OPEN | FAILED | REVIEW; OPEN -> PAID | CANCELLED | EXPIRED | REVIEW. REVIEW só
--   sai pela mão de uma pessoa: o envio pode ter criado a cobrança e não há busca por referência.
-- * public.eva_gateway_charge_reserve e _finish: emissão. public.eva_gateway_charge_sync_due,
--   _deliver e _note: sincronização. Todas só service_role.
-- * eva_gateway_charge_sync_deliver grava na caixa o evento canônico, com event_type próprio
--   ('gateway.charge.synced') e chave por cobrança e status: a mesma leitura repetida não duplica.
--   O webhook grava sempre 'gateway.webhook.received', então um corpo recebido de fora nunca passa
--   por evento de sincronização.
-- * eva_gateway_event_claim: mesmo corpo de 20261107120000, mais o campo origin.
-- * eva_gateway_event_finish: mesmo corpo de 20261107120000, mais o alerta da baixa sem recebível.
-- * eva_payment_route_inputs e eva_product_subscription_route: mesmo corpo de 20261106153020. A
--   conta padrão e o Asaas seguem presos a inboxAccountRef; conta de provedor com fonte própria é
--   atendida quando private.eva_gateway_account_served diz, porque não passa pelo worker do Asaas.
--
-- Baixa e recebível: a baixa continua só em private.eva_gateway_charge_settlements. Não há vínculo
-- seguro com eva_finance_installments: nenhuma cobrança deste registro nasce de uma parcela, e o
-- recebível pede o líquido do provedor, que a consulta da cobrança não traz. Cada baixa gera o
-- alerta cobranca_travada (gateway_settlement_unlinked) para uma pessoa conciliar.
--
-- Nenhum provedor chamado, nenhuma flag ligada, nenhum dado existente alterado.
-- dono: Diretoria (Ederson) liga eva.gateway_charge_sync por empresa quando o provedor for autorizado.
-- SECURITY DEFINER (justificativa): cobrança, caixa e contas ficam em private, fora do alcance da
-- API. search_path vazio e nomes qualificados; as públicas exigem service_role e o GRANT é só dele.
-- Rollback: forward-fix (desligar a flag; as cobranças e os eventos ficam guardados).
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled) values
  ('eva.gateway_charge_sync', false) -- dono: consulta de cobranças no provedor
on conflict (flag_key) do nothing;

create table private.eva_gateway_charges (
  id uuid primary key default gen_random_uuid(),
  provider_key text not null references private.eva_billing_providers(code) on delete restrict,
  billing_account_id uuid not null references private.eva_billing_accounts(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  external_reference text not null check (external_reference ~ '^[A-Za-z0-9._:-]{1,255}$'),
  external_charge_id text check (external_charge_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  amount_cents bigint not null check (amount_cents > 0),
  due_date date not null,
  method text not null check (method in ('PIX', 'BOLETO')),
  status text not null default 'DISPATCHING'
    check (status in ('DISPATCHING', 'OPEN', 'FAILED', 'REVIEW', 'PAID', 'CANCELLED', 'EXPIRED')),
  review_reason text check (review_reason ~ '^[a-z0-9_]{1,80}$'),
  payment_url text check (char_length(payment_url) <= 2000 and payment_url ~ '^https://[^[:space:][:cntrl:]]+$'),
  sync_failures integer not null default 0 check (sync_failures >= 0),
  last_sync_error text check (last_sync_error ~ '^[a-z0-9_]{1,80}$'),
  last_synced_at timestamptz,
  next_sync_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (billing_account_id, external_reference),
  unique (billing_account_id, external_charge_id),
  check (status not in ('OPEN', 'PAID', 'CANCELLED', 'EXPIRED') or external_charge_id is not null),
  check ((status = 'OPEN') = (next_sync_at is not null)),
  check ((status = 'REVIEW') = (review_reason is not null))
);
create index eva_gateway_charges_sync_idx
  on private.eva_gateway_charges(provider_key, next_sync_at) where status = 'OPEN';
create index eva_gateway_charges_stale_idx
  on private.eva_gateway_charges(provider_key, created_at) where status = 'DISPATCHING';

alter table private.eva_gateway_charges enable row level security;
alter table private.eva_gateway_charges force row level security;
revoke all on table private.eva_gateway_charges from public, anon, authenticated, service_role;
create policy eva_gateway_charges_deny_all on private.eva_gateway_charges
  as restrictive for all to public using (false) with check (false);
comment on table private.eva_gateway_charges is
  'Uma cobrança avulsa por referência da conta. Sem documento nem nome do pagador. REVIEW não libera outro envio.';

-- A sincronização pode ler esta conta? Vale também para conta suspensa: a cobrança dela segue viva.
-- SECURITY DEFINER (justificativa): lê flags e provedores em private; sem GRANT, só as RPCs abaixo.
create function private.eva_gateway_account_sync_enabled(p_billing_account_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
    select exists (select 1 from private.eva_event_sources s
                    where s.code = a.gateway and s.kind = 'provider')
       and exists (select 1 from private.eva_billing_providers p
                    where p.code = a.gateway and p.enabled)
       and coalesce(private.eva_patient_plan_flag(a.empresa_id, 'eva' || '.' || a.gateway || '_gateway'), false)
       and coalesce(private.eva_patient_plan_flag(a.empresa_id, 'eva.gateway_event_processing'), false)
       and coalesce(private.eva_patient_plan_flag(a.empresa_id, 'eva.gateway_charge_sync'), false)
      from private.eva_billing_accounts a where a.id = p_billing_account_id), false);
$$;
revoke all on function private.eva_gateway_account_sync_enabled(uuid) from public, anon, authenticated, service_role;

-- Conta que recebe cobrança nova: ativa e com a sincronização ligada. O Asaas não tem fonte de
-- provedor, então nunca passa aqui e continua atendido só por inboxAccountRef.
-- SECURITY DEFINER (justificativa): lê a conta em private; sem GRANT, só as RPCs abaixo.
create function private.eva_gateway_account_served(p_billing_account_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select a.status = 'active' from private.eva_billing_accounts a
                    where a.id = p_billing_account_id), false)
     and private.eva_gateway_account_sync_enabled(p_billing_account_id);
$$;
revoke all on function private.eva_gateway_account_served(uuid) from public, anon, authenticated, service_role;

-- Trava a cobrança para conferência humana e abre o alerta, uma vez só. Sem dado do pagador.
-- SECURITY DEFINER (justificativa): grava em private e no alerta; sem GRANT, só as RPCs abaixo.
create function private.eva_gateway_charge_hold(p_charge_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare c private.eva_gateway_charges;
begin
  update private.eva_gateway_charges
     set status = 'REVIEW', review_reason = p_reason, next_sync_at = null, updated_at = now()
   where id = p_charge_id
  returning * into strict c;
  perform private.eva_cobranca_travada(c.empresa_id, null, 'finance.gateway_charge', c.id, p_reason,
    jsonb_build_object('providerKey', c.provider_key, 'amountCents', c.amount_cents, 'dueDate', c.due_date));
end;
$$;
revoke all on function private.eva_gateway_charge_hold(uuid, text) from public, anon, authenticated, service_role;

-- Reserva antes do envio. Só RESERVED autoriza um envio; qualquer repetição devolve o estado atual.
-- SECURITY DEFINER (justificativa): grava em private; EXECUTE só service_role e checa auth.role().
create function public.eva_gateway_charge_reserve(p_billing_account_id uuid, p_input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  a private.eva_billing_accounts;
  c private.eva_gateway_charges;
  v_amount bigint;
  v_due date;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_input is null or jsonb_typeof(p_input) <> 'object'
     or coalesce(p_input->>'externalReference', '') !~ '^[A-Za-z0-9._:-]{1,255}$'
     or coalesce(p_input->>'amountCents', '') !~ '^[1-9][0-9]{0,15}$'
     or coalesce(p_input->>'dueDate', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
     or coalesce(p_input->>'method', '') not in ('PIX', 'BOLETO') then
    raise exception 'eva_gateway_charge_invalid_input' using errcode = '22023';
  end if;
  v_amount := (p_input->>'amountCents')::bigint;
  v_due := (p_input->>'dueDate')::date;

  select * into a from private.eva_billing_accounts where id = p_billing_account_id;
  if a.id is null or not private.eva_gateway_account_served(a.id) then
    return jsonb_build_object('status', 'DISABLED', 'chargeId', null, 'externalEffects', false);
  end if;

  insert into private.eva_gateway_charges(provider_key, billing_account_id, empresa_id,
    external_reference, amount_cents, due_date, method)
  values (a.gateway, a.id, a.empresa_id, p_input->>'externalReference', v_amount, v_due, p_input->>'method')
  on conflict (billing_account_id, external_reference) do nothing
  returning * into c;
  if c.id is not null then
    return jsonb_build_object('status', 'RESERVED', 'chargeId', c.id, 'externalEffects', false);
  end if;

  select * into strict c from private.eva_gateway_charges g
   where g.billing_account_id = a.id and g.external_reference = p_input->>'externalReference';
  if c.amount_cents is distinct from v_amount or c.due_date is distinct from v_due
     or c.method is distinct from p_input->>'method' then
    return jsonb_build_object('status', 'CONFLICT', 'chargeId', c.id, 'externalEffects', false);
  end if;
  return jsonb_build_object('status', c.status, 'chargeId', c.id, 'paymentUrl', c.payment_url,
                            'externalEffects', false);
end;
$$;

-- Resultado do envio. Só DISPATCHING muda: o que a varredura já travou não volta sozinho.
-- SECURITY DEFINER (justificativa): grava em private; EXECUTE só service_role e checa auth.role().
create function public.eva_gateway_charge_finish(p_charge_id uuid, p_outcome text, p_input jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c private.eva_gateway_charges;
  v_url text := p_input->>'paymentUrl';
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_outcome is null or p_outcome not in ('OPEN', 'FAILED', 'UNCERTAIN')
     or (p_outcome = 'OPEN'
         and coalesce(p_input->>'externalChargeId', '') !~ '^[^[:space:][:cntrl:]]{1,255}$') then
    raise exception 'eva_gateway_charge_invalid_finish' using errcode = '22023';
  end if;
  select * into c from private.eva_gateway_charges where id = p_charge_id for update;
  if c.id is null then
    raise exception 'eva_gateway_charge_not_found' using errcode = 'P0002';
  end if;
  if c.status <> 'DISPATCHING' then
    return jsonb_build_object('status', c.status, 'externalEffects', false);
  end if;

  if p_outcome = 'FAILED' then
    update private.eva_gateway_charges set status = 'FAILED', updated_at = now() where id = c.id;
    return jsonb_build_object('status', 'FAILED', 'externalEffects', false);
  end if;
  if p_outcome = 'UNCERTAIN' then
    perform private.eva_gateway_charge_hold(c.id, 'gateway_charge_outcome_unknown');
    return jsonb_build_object('status', 'REVIEW', 'externalEffects', false);
  end if;

  begin
    update private.eva_gateway_charges
       set status = 'OPEN', external_charge_id = p_input->>'externalChargeId',
           payment_url = case when char_length(v_url) <= 2000 and v_url ~ '^https://[^[:space:][:cntrl:]]+$' then v_url end,
           next_sync_at = now() + interval '1 minute', updated_at = now()
     where id = c.id;
  exception when unique_violation then
    -- O provedor devolveu um id que a conta já usa: não há como dizer qual cobrança é esta.
    perform private.eva_gateway_charge_hold(c.id, 'gateway_charge_id_conflict');
    return jsonb_build_object('status', 'REVIEW', 'externalEffects', false);
  end;
  return jsonb_build_object('status', 'OPEN', 'externalEffects', false);
end;
$$;

-- Lote de cobranças a consultar. next_sync_at serve de reserva: se o worker cair, a cobrança volta.
-- Antes, trava o envio que nunca teve resultado gravado: a cobrança pode existir no provedor.
-- SECURITY DEFINER (justificativa): lê e grava em private; EXECUTE só service_role e checa auth.role().
create function public.eva_gateway_charge_sync_due(p_provider_key text, p_limit integer default 25)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stale uuid;
  v_items jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'eva_gateway_charge_invalid_limit' using errcode = '22023';
  end if;

  for v_stale in
    select g.id from private.eva_gateway_charges g
     where g.provider_key = p_provider_key and g.status = 'DISPATCHING'
       and g.created_at < now() - interval '15 minutes'
     order by g.created_at, g.id
     for update skip locked
     limit p_limit
  loop
    perform private.eva_gateway_charge_hold(v_stale, 'gateway_charge_dispatch_lost');
  end loop;

  with picked as (
    select g.id
      from private.eva_gateway_charges g
     where g.provider_key = p_provider_key
       and g.status = 'OPEN'
       and g.next_sync_at <= now()
       and private.eva_gateway_account_sync_enabled(g.billing_account_id)
     order by g.next_sync_at, g.id
     for update of g skip locked
     limit p_limit
  ), leased as (
    update private.eva_gateway_charges g
       set next_sync_at = now() + interval '5 minutes', updated_at = now()
      from picked
     where g.id = picked.id
    returning g.id, g.empresa_id, g.billing_account_id, g.external_charge_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'chargeId', l.id,
           'empresaId', l.empresa_id,
           'environment', a.environment,
           'billingAccountId', l.billing_account_id,
           'accountRef', a.account_ref,
           'externalChargeId', l.external_charge_id)), '[]'::jsonb)
    into v_items
    from leased l
    join private.eva_billing_accounts a on a.id = l.billing_account_id;
  return jsonb_build_object('items', v_items, 'externalEffects', false);
end;
$$;

-- Entrega o evento canônico na caixa. Idempotente por cobrança e status (event_key); valor diferente
-- do cobrado não vira evento: fica para uma pessoa. Quem dá a baixa continua sendo o _finish.
-- SECURITY DEFINER (justificativa): grava na caixa e em private; EXECUTE só service_role e checa auth.role().
create function public.eva_gateway_charge_sync_deliver(p_charge_id uuid, p_canonical jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c private.eva_gateway_charges;
  v_event_type text := p_canonical->>'eventType';
  v_status text;
  v_occurred_at timestamptz;
  v_raw bytea;
  v_sha text;
  v_event_id uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  v_status := case
    when v_event_type in ('PAYMENT_CONFIRMED', 'PAYMENT_SETTLED') then 'PAID'
    when v_event_type = 'CHARGE_CANCELLED' then 'CANCELLED'
    when v_event_type = 'CHARGE_EXPIRED' then 'EXPIRED'
  end;
  if p_canonical is null or jsonb_typeof(p_canonical) <> 'object' or v_status is null
     or coalesce(p_canonical->>'amountCents', '') !~ '^[1-9][0-9]{0,15}$' then
    raise exception 'eva_gateway_charge_invalid_event' using errcode = '22023';
  end if;
  begin
    v_occurred_at := (p_canonical->>'occurredAt')::timestamptz;
  exception when others then
    v_occurred_at := null;
  end;

  select * into c from private.eva_gateway_charges where id = p_charge_id for update;
  if c.id is null then
    raise exception 'eva_gateway_charge_not_found' using errcode = 'P0002';
  end if;
  if v_occurred_at is null
     or p_canonical->>'eventId' is distinct from 'sync:' || c.id::text || ':' || v_event_type
     or p_canonical->>'externalChargeId' is distinct from c.external_charge_id then
    raise exception 'eva_gateway_charge_invalid_event' using errcode = '22023';
  end if;
  if c.status <> 'OPEN' then
    return jsonb_build_object('delivered', false, 'status', c.status, 'externalEffects', false);
  end if;
  if (p_canonical->>'amountCents')::bigint is distinct from c.amount_cents then
    perform private.eva_gateway_charge_hold(c.id, 'gateway_charge_amount_mismatch');
    return jsonb_build_object('delivered', false, 'status', 'REVIEW', 'externalEffects', false);
  end if;

  v_raw := convert_to(p_canonical::text, 'UTF8');
  v_sha := encode(extensions.digest(v_raw, 'sha256'), 'hex');
  insert into private.eva_event_inbox(source, event_type, event_key, empresa_id, billing_account_id, occurred_at, payload)
  values (c.provider_key, 'gateway.charge.synced',
          c.billing_account_id::text || ':' || c.id::text || ':' || v_event_type,
          c.empresa_id, c.billing_account_id, v_occurred_at,
          jsonb_build_object('chargeId', c.id, 'eventType', v_event_type))
  on conflict (source, event_type, event_key) do nothing
  returning id into v_event_id;
  if v_event_id is not null then
    insert into private.eva_gateway_event_envelopes(event_id, provider_key, billing_account_id, payload_sha256, raw_body)
    values (v_event_id, c.provider_key, c.billing_account_id, v_sha, v_raw);
  end if;

  update private.eva_gateway_charges
     set status = v_status, next_sync_at = null, last_synced_at = now(), sync_failures = 0,
         last_sync_error = null, updated_at = now()
   where id = c.id;
  return jsonb_build_object('delivered', v_event_id is not null, 'status', v_status, 'externalEffects', false);
end;
$$;

-- Leitura sem novidade ou que falhou. Falha espera mais a cada vez, até 6 h, e depois de 20 seguidas
-- abre o alerta, sem fechar a cobrança: ela pode ter sido paga, e a consulta segue.
-- SECURITY DEFINER (justificativa): grava em private; EXECUTE só service_role e checa auth.role().
create function public.eva_gateway_charge_sync_note(p_charge_id uuid, p_outcome text, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c private.eva_gateway_charges;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_outcome is null or p_outcome not in ('PENDING', 'FAILED')
     or coalesce(p_reason, '') !~ '^([a-z0-9_]{1,80})?$' then
    raise exception 'eva_gateway_charge_invalid_note' using errcode = '22023';
  end if;
  select * into c from private.eva_gateway_charges where id = p_charge_id for update;
  if c.id is null then
    raise exception 'eva_gateway_charge_not_found' using errcode = 'P0002';
  end if;
  if c.status <> 'OPEN' then
    return jsonb_build_object('status', c.status, 'externalEffects', false);
  end if;

  if p_outcome = 'PENDING' then
    update private.eva_gateway_charges
       set sync_failures = 0, last_sync_error = null, last_synced_at = now(),
           next_sync_at = now() + interval '10 minutes', updated_at = now()
     where id = c.id;
    return jsonb_build_object('status', 'OPEN', 'externalEffects', false);
  end if;

  update private.eva_gateway_charges
     set sync_failures = c.sync_failures + 1, last_sync_error = nullif(p_reason, ''),
         last_synced_at = now(),
         next_sync_at = now() + least(interval '6 hours', interval '1 minute' * power(2, least(c.sync_failures, 9))),
         updated_at = now()
   where id = c.id;
  if c.sync_failures + 1 >= 20 then
    perform private.eva_cobranca_travada(c.empresa_id, null, 'finance.gateway_charge', c.id,
      'gateway_charge_sync_failing',
      jsonb_build_object('providerKey', c.provider_key, 'failures', c.sync_failures + 1));
  end if;
  return jsonb_build_object('status', 'OPEN', 'externalEffects', false);
end;
$$;

revoke all on function public.eva_gateway_charge_reserve(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.eva_gateway_charge_finish(uuid, text, jsonb) from public, anon, authenticated;
revoke all on function public.eva_gateway_charge_sync_due(text, integer) from public, anon, authenticated;
revoke all on function public.eva_gateway_charge_sync_deliver(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.eva_gateway_charge_sync_note(uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_gateway_charge_reserve(uuid, jsonb) to service_role;
grant execute on function public.eva_gateway_charge_finish(uuid, text, jsonb) to service_role;
grant execute on function public.eva_gateway_charge_sync_due(text, integer) to service_role;
grant execute on function public.eva_gateway_charge_sync_deliver(uuid, jsonb) to service_role;
grant execute on function public.eva_gateway_charge_sync_note(uuid, text, text) to service_role;

-- Mesmo corpo de 20261107120000, mais o campo origin: só o banco diz de onde o evento veio.
-- SECURITY DEFINER (justificativa): lê a caixa em private; EXECUTE só service_role e checa auth.role().
create or replace function public.eva_gateway_event_claim(p_provider_key text, p_limit integer default 25)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_events jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'eva_event_inbox_invalid_limit' using errcode = '22023';
  end if;
  with picked as (
    select i.id
      from private.eva_event_inbox i
     where i.source = p_provider_key
       and i.status in ('RECEIVED', 'WAITING')
       and i.next_attempt_at <= now()
       and coalesce(private.eva_patient_plan_flag(i.empresa_id, 'eva.gateway_event_processing'), false)
     order by i.next_attempt_at, i.received_at, i.id
     for update of i skip locked
     limit p_limit
  ), claimed as (
    update private.eva_event_inbox i
       set attempts = i.attempts + 1,
           next_attempt_at = now() + interval '5 minutes',
           updated_at = now()
      from picked
     where i.id = picked.id
    returning i.id, i.event_type
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', e.event_id,
           'rawBodyBase64', replace(encode(e.raw_body, 'base64'), E'\n', ''),
           'headers', e.request_headers,
           'origin', case when c.event_type = 'gateway.charge.synced' then 'sync' else 'webhook' end)), '[]'::jsonb)
    into v_events
    from claimed c
    join private.eva_gateway_event_envelopes e on e.event_id = c.id;
  return jsonb_build_object('events', v_events, 'externalEffects', false);
end;
$$;
revoke all on function public.eva_gateway_event_claim(text, integer) from public, anon, authenticated;
grant execute on function public.eva_gateway_event_claim(text, integer) to service_role;

-- Mesmo corpo de 20261107120000, mais o alerta da baixa sem recebível.
-- SECURITY DEFINER (justificativa): grava a baixa em private; EXECUTE só service_role e checa auth.role().
create or replace function public.eva_gateway_event_finish(
  p_event_id uuid,
  p_status text,
  p_reason text,
  p_canonical jsonb default null,
  p_effect text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event private.eva_event_inbox;
  v_envelope private.eva_gateway_event_envelopes;
  v_status text := p_status;
  v_reason text := p_reason;
  v_provider_event_id text := p_canonical->>'eventId';
  v_event_type text := p_canonical->>'eventType';
  v_charge text := p_canonical->>'externalChargeId';
  v_amount_text text := p_canonical->>'amountCents';
  v_amount bigint;
  v_occurred_at timestamptz;
  v_existing_amount bigint;
  v_settlement_id uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_status is null or p_status not in ('WAITING', 'DEAD', 'PROCESSED')
     or coalesce(p_reason, '') !~ '^([a-z0-9_]{1,80})?$'
     or (p_status = 'PROCESSED') is distinct from (p_effect is not null)
     or coalesce(p_effect, 'charge_settlement') <> 'charge_settlement' then
    raise exception 'eva_gateway_event_invalid_finish' using errcode = '22023';
  end if;

  select * into v_event from private.eva_event_inbox where id = p_event_id for update;
  select * into v_envelope from private.eva_gateway_event_envelopes where event_id = p_event_id;
  if v_event.id is null or v_envelope.event_id is null then
    raise exception 'eva_gateway_event_not_found' using errcode = 'P0002';
  end if;
  -- PROCESSED, IGNORED e DEAD não mudam aqui: reprocessar evento fechado não tem efeito.
  if v_event.status not in ('RECEIVED', 'WAITING') then
    return jsonb_build_object('status', v_event.status, 'settled', false, 'externalEffects', false);
  end if;

  if p_canonical is not null then
    begin
      v_occurred_at := (p_canonical->>'occurredAt')::timestamptz;
    exception when others then
      v_occurred_at := null;
    end;
    if coalesce(v_provider_event_id, '') !~ '^[A-Za-z0-9._:-]{1,255}$'
       or coalesce(v_event_type, '') !~ '^[A-Za-z0-9._:-]{1,120}$'
       or coalesce(v_charge, 'none') !~ '^[^[:space:][:cntrl:]]{1,255}$'
       or coalesce(v_amount_text, '1') !~ '^[1-9][0-9]{0,15}$'
       or v_occurred_at is null then
      v_status := 'DEAD';
      v_reason := 'canonical_event_invalid';
    else
      v_amount := v_amount_text::bigint;
      begin
        update private.eva_gateway_event_envelopes
           set provider_event_id = v_provider_event_id, canonical_event_type = v_event_type,
               external_charge_id = v_charge, amount_cents = v_amount, verified_at = now()
         where event_id = p_event_id;
      exception when unique_violation then
        -- Mesmo id do provedor com outro corpo: é a reentrega de um evento que a caixa já tem.
        v_status := 'IGNORED';
        v_reason := 'duplicate_provider_event';
      end;
    end if;
  elsif v_status = 'PROCESSED' then
    v_status := 'DEAD';
    v_reason := 'canonical_event_invalid';
  end if;

  if v_status = 'PROCESSED' then
    if not coalesce(private.eva_patient_plan_flag(v_event.empresa_id, 'eva.gateway_event_processing'), false) then
      v_status := 'WAITING';
      v_reason := 'event_processing_disabled';
    elsif not exists (select 1 from private.eva_billing_providers p
                       where p.code = v_envelope.provider_key and p.enabled) then
      v_status := 'WAITING';
      v_reason := 'provider_disabled';
    elsif v_amount is null or v_charge is null then
      v_status := 'DEAD';
      v_reason := 'settlement_fields_missing';
    else
      insert into private.eva_gateway_charge_settlements(source_event_id, provider_key,
        billing_account_id, empresa_id, external_charge_id, amount_cents, occurred_at)
      values (p_event_id, v_envelope.provider_key, v_envelope.billing_account_id, v_event.empresa_id,
              v_charge, v_amount, v_occurred_at)
      on conflict (billing_account_id, external_charge_id) do nothing
      returning id into v_settlement_id;
      if v_settlement_id is not null then
        -- Sem vínculo seguro com a parcela: a baixa fica registrada e uma pessoa concilia.
        perform private.eva_cobranca_travada(v_event.empresa_id, null, 'finance.gateway_settlement',
          v_settlement_id, 'gateway_settlement_unlinked',
          jsonb_build_object('providerKey', v_envelope.provider_key, 'amountCents', v_amount));
      end if;
      if v_settlement_id is null then
        select s.amount_cents into v_existing_amount from private.eva_gateway_charge_settlements s
         where s.billing_account_id = v_envelope.billing_account_id
           and s.external_charge_id = v_charge;
        if v_existing_amount is distinct from v_amount then
          v_status := 'DEAD';
          v_reason := 'settlement_amount_conflict';
        else
          -- Confirmado e liquidado da mesma cobrança: nunca uma segunda baixa.
          v_status := 'IGNORED';
          v_reason := 'charge_already_settled';
        end if;
      end if;
    end if;
  end if;

  update private.eva_event_inbox set
    status = v_status,
    last_error = nullif(v_reason, ''),
    occurred_at = coalesce(v_occurred_at, occurred_at),
    next_attempt_at = case when v_status = 'WAITING'
      then now() + least(interval '6 hours', interval '1 minute' * power(2, least(v_event.attempts, 9)))
      else next_attempt_at end,
    processed_at = case when v_status = 'WAITING' then null else now() end,
    updated_at = now()
  where id = p_event_id;

  return jsonb_build_object('status', v_status, 'settled', v_settlement_id is not null,
                            'externalEffects', false);
end;
$$;
revoke all on function public.eva_gateway_event_finish(uuid, text, text, jsonb, text) from public, anon, authenticated;
grant execute on function public.eva_gateway_event_finish(uuid, text, text, jsonb, text) to service_role;

-- Mesmo corpo de 20261106153020, mais eventsServed em cada conta.
-- SECURITY DEFINER (justificativa): lê regra, contas e provedores em private; EXECUTE só service_role (edge eva-product-checkout) e checa auth.role().
create or replace function public.eva_payment_route_inputs(p_product_code text, p_charge_kind text, p_seller_empresa_id uuid, p_environment text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_enabled boolean; v_rule private.eva_payment_route_rules;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501'; end if;
  if p_seller_empresa_id is null or p_product_code is null or p_charge_kind is null
    or p_environment is null or p_environment not in ('sandbox', 'production') then
    raise exception 'payment_route_invalid_input' using errcode = '22023'; end if;
  v_enabled := coalesce(private.eva_patient_plan_flag(p_seller_empresa_id, 'eva.payment_routing'), false);
  if v_enabled then
    select * into v_rule from private.eva_payment_route_rules r
    where r.active and r.product_code = p_product_code and r.charge_kind = p_charge_kind
      and r.environment = p_environment;
  end if;
  return jsonb_build_object(
    'flagEnabled', v_enabled,
    'rule', case when v_rule.id is not null then jsonb_build_object('id', v_rule.id,
      'receiverEmpresaId', v_rule.receiver_empresa_id, 'billingAccountId', v_rule.billing_account_id) end,
    'accounts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'empresaId', a.empresa_id,
        'gateway', a.gateway, 'environment', a.environment, 'status', a.status, 'accountRef', a.account_ref,
        'eventsServed', private.eva_gateway_account_served(a.id))
        order by a.created_at, a.id)
      from private.eva_billing_accounts a
      where a.environment = p_environment
        and a.empresa_id in (p_seller_empresa_id, v_rule.receiver_empresa_id)), '[]'::jsonb),
    'enabledProviders', coalesce((select jsonb_agg(p.code order by p.code)
      from private.eva_billing_providers p where p.enabled), '[]'::jsonb),
    'defaultAccountOwnerEmpresaId', private.eva_billing_default_account_owner());
end; $$;
revoke all on function public.eva_payment_route_inputs(text, text, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_payment_route_inputs(text, text, uuid, text) to service_role;

-- Mesmo corpo de 20261106153020; conta atendida é inboxAccountRef ou a de provedor com sincronização.
-- SECURITY DEFINER (justificativa): grava em tabela privada e confere contas em private; EXECUTE só service_role (edge eva-product-checkout) e checa auth.role().
create or replace function public.eva_product_subscription_route(p_actor_user_id uuid, p_subscription_id uuid, p_route jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_receiver uuid; v_account uuid; v_rule uuid; v_served text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  select * into s from private.eva_product_subscriptions where id = p_subscription_id for update;
  -- Mesma regra do comando de serviço: o ator da assinatura ou outro dono ativo da loja.
  if s.id is null or (s.actor_user_id is distinct from p_actor_user_id and not exists (
    select 1 from pedidos.memberships m where m.restaurant_id = s.restaurant_id and m.status = 'active'
      and m.role = 'merchant_owner' and m.user_id = coalesce(private.eva_resolve_profile_user_id(p_actor_user_id), p_actor_user_id))) then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  if p_route is null or p_route = 'null'::jsonb
    or s.status not in ('DRAFT', 'FAILED') or s.provider_subscription_id is not null then
    return private.eva_product_subscription_route_json(s);
  end if;
  if jsonb_typeof(p_route) is distinct from 'object'
    or coalesce(p_route ->> 'kind', '') not in ('default_account', 'billing_account')
    or coalesce(p_route ->> 'reason', '') not in ('flag_off', 'no_active_account', 'active_account', 'rule')
    or coalesce(p_route ->> 'environment', '') not in ('sandbox', 'production')
    or coalesce(p_route ->> 'receiverEmpresaId', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_route ->> 'billingAccountId', '00000000-0000-0000-0000-000000000000') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_route ->> 'ruleId', '00000000-0000-0000-0000-000000000000') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_route ->> 'accountRef', '') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    raise exception 'product_subscription_route_invalid' using errcode = '22023'; end if;
  v_receiver := (p_route ->> 'receiverEmpresaId')::uuid;
  v_account := (p_route ->> 'billingAccountId')::uuid;
  v_rule := (p_route ->> 'ruleId')::uuid;
  -- Recebedor diferente da vendedora só com regra ativa que diga isso.
  if v_rule is null then
    if v_receiver is distinct from s.empresa_id then
      raise exception 'product_subscription_route_invalid' using errcode = '22023'; end if;
  elsif not exists (select 1 from private.eva_payment_route_rules r
    where r.id = v_rule and r.active and r.product_code = s.product_code and r.charge_kind = 'SUBSCRIPTION'
      and r.environment = p_route ->> 'environment' and r.receiver_empresa_id = v_receiver
      and (r.billing_account_id is null or r.billing_account_id is not distinct from v_account)) then
    raise exception 'product_subscription_route_invalid' using errcode = '22023';
  end if;
  if p_route ->> 'kind' = 'billing_account' then
    if not exists (select 1 from private.eva_billing_accounts a
      join private.eva_billing_providers p on p.code = a.gateway and p.enabled
      where a.id = v_account and a.empresa_id = v_receiver and a.status = 'active'
        and a.gateway = p_route ->> 'gateway' and a.environment = p_route ->> 'environment'
        and a.account_ref = p_route ->> 'accountRef') then
      raise exception 'product_subscription_route_invalid' using errcode = '22023'; end if;
  elsif v_account is not null or p_route ->> 'gateway' is distinct from 'asaas'
    or v_receiver is distinct from private.eva_billing_default_account_owner() then
    -- A conta padrão é da MobiMedical: nenhuma outra empresa recebe por ela.
    raise exception 'product_subscription_route_invalid' using errcode = '22023';
  end if;
  select f.value ->> 'inboxAccountRef' into v_served from pedidos_private.runtime_flags f where f.key = 'eva_paid_checkout';
  if p_route ->> 'accountRef' is distinct from v_served
    and not (p_route ->> 'kind' = 'billing_account' and private.eva_gateway_account_served(v_account)) then
    raise exception 'product_subscription_route_unattended' using errcode = '22023'; end if;
  update private.eva_product_subscriptions set route_kind = p_route ->> 'kind', route_reason = p_route ->> 'reason',
    route_receiver_empresa_id = v_receiver, route_gateway = p_route ->> 'gateway',
    route_environment = p_route ->> 'environment', route_billing_account_id = v_account,
    route_account_ref = p_route ->> 'accountRef', route_rule_id = v_rule, routed_at = now(),
    version = version + 1, updated_at = now()
  where id = s.id returning * into s;
  perform private.eva_product_subscription_record(s.id, 'routed', jsonb_build_object('kind', s.route_kind,
    'reason', s.route_reason, 'receiverEmpresaId', s.route_receiver_empresa_id, 'gateway', s.route_gateway,
    'environment', s.route_environment, 'billingAccountId', s.route_billing_account_id, 'ruleId', s.route_rule_id),
    p_actor_user_id);
  return private.eva_product_subscription_route_json(s);
end; $$;
revoke all on function public.eva_product_subscription_route(uuid, uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_route(uuid, uuid, jsonb) to service_role;

commit;
