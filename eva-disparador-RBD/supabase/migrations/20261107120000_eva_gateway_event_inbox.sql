-- Caixa de eventos de gateway: fonte própria por provedor em private.eva_event_inbox.
--
-- Genérica por provider_key (eva_billing_providers.code): serve a qualquer gateway que não seja o
-- Asaas, que continua na caixa dele. O tipo de evento é aberto (cobrança hoje; conta, transferência
-- e pagamento de saída depois). Só a baixa de cobrança tem efeito nesta versão.
--
-- O que entra (só aditivo):
-- * flag eva.gateway_event_processing, desligada: sem ela nenhum evento é lido nem baixado. A
--   gravação continua atrás da flag de cada provedor (eva.<provider_key>_gateway), também desligada.
-- * fonte kind = 'provider' para cada provedor que não seja Asaas (o desenho de 20261023130700).
-- * private.eva_gateway_event_envelopes: corpo bruto, em bytes exatos, e cabeçalhos filtrados, para
--   conferir a assinatura de novo no reprocessamento; depois da conferência, o evento canônico.
--   O corpo só entra e sai por RPC de service_role; nem service_role lê a tabela direto.
-- * private.eva_gateway_charge_settlements: uma baixa por cobrança da conta (único no banco). É o
--   registro do efeito; ligar esse registro ao recebível depende do vínculo da cobrança no provedor.
-- * public.eva_gateway_event_receive, _claim e _finish (só service_role).
-- * public.eva_event_inbox_process: mesmo corpo de 20261023130700; a única mudança é pular as fontes
--   de provedor, porque a assinatura só é conferida fora do banco, pelo adapter. Sem isso uma rodada
--   geral marcaria o evento como IGNORED 'no_handler'.
--
-- O evento é deduplicado na entrada pelo sha256 do corpo, porque o formato do provedor ainda não é
-- conhecido; id e tipo só existem depois de verifyWebhook. A deduplicação pelo id do provedor
-- acontece no _finish. A trava eva_billing_providers.enabled = false impede baixa mesmo com a flag
-- ligada.
--
-- A RPC de webhook de 20261031231000 deixa de ter chamador depois do deploy da Edge. Fica no banco
-- porque a Edge publicada ainda a chama até o próximo release.
--
-- Nenhum provedor chamado, nenhuma flag ligada, nenhum dado existente alterado.
-- dono: Diretoria (Ederson) liga as flags por empresa quando o adapter real existir.
-- SECURITY DEFINER (justificativa): caixa, corpo e contas ficam em private, fora do alcance da API.
-- search_path vazio e nomes qualificados; as públicas exigem service_role e o GRANT é só dele.
-- Rollback: forward-fix (desligar a flag; os eventos ficam guardados e pendentes).
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled) values
  ('eva.gateway_event_processing', false) -- dono: leitura da caixa e baixa de cobrança
on conflict (flag_key) do nothing;

insert into private.eva_event_sources(code, kind, billing_provider)
select p.code, 'provider', p.code
  from private.eva_billing_providers p
 where p.code <> 'asaas' and p.code ~ '^[a-z][a-z0-9_]{1,30}$'
on conflict (code) do nothing;

create table private.eva_gateway_event_envelopes (
  event_id uuid primary key references private.eva_event_inbox(id) on delete restrict,
  provider_key text not null references private.eva_billing_providers(code) on delete restrict,
  billing_account_id uuid not null references private.eva_billing_accounts(id) on delete restrict,
  payload_sha256 text not null check (payload_sha256 ~ '^[0-9a-f]{64}$'),
  raw_body bytea not null check (octet_length(raw_body) between 1 and 65536),
  -- Só cabeçalhos sem cara de credencial: a Edge retira token, cookie, chave e IP antes de gravar.
  request_headers jsonb not null default '{}'::jsonb
    check (jsonb_typeof(request_headers) = 'object' and octet_length(request_headers::text) <= 16384),
  -- Preenchidos depois de verifyWebhook. canonical_event_type é aberto de propósito, e cobrança e
  -- valor são opcionais porque evento de conta ou de transferência não tem cobrança.
  provider_event_id text check (provider_event_id ~ '^[A-Za-z0-9._:-]{1,255}$'),
  canonical_event_type text check (canonical_event_type ~ '^[A-Za-z0-9._:-]{1,120}$'),
  external_charge_id text check (external_charge_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  amount_cents bigint check (amount_cents is null or amount_cents > 0),
  verified_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index eva_gateway_event_envelopes_provider_event_uidx
  on private.eva_gateway_event_envelopes(billing_account_id, provider_event_id)
  where provider_event_id is not null;

create table private.eva_gateway_charge_settlements (
  id uuid primary key default gen_random_uuid(),
  source_event_id uuid not null unique references private.eva_event_inbox(id) on delete restrict,
  provider_key text not null references private.eva_billing_providers(code) on delete restrict,
  billing_account_id uuid not null references private.eva_billing_accounts(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  external_charge_id text not null check (external_charge_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  amount_cents bigint not null check (amount_cents > 0),
  occurred_at timestamptz not null,
  created_at timestamptz not null default now(),
  unique (billing_account_id, external_charge_id)
);

alter table private.eva_gateway_event_envelopes enable row level security;
alter table private.eva_gateway_event_envelopes force row level security;
alter table private.eva_gateway_charge_settlements enable row level security;
alter table private.eva_gateway_charge_settlements force row level security;
revoke all on table private.eva_gateway_event_envelopes, private.eva_gateway_charge_settlements
  from public, anon, authenticated, service_role;
create policy eva_gateway_event_envelopes_deny_all on private.eva_gateway_event_envelopes
  as restrictive for all to public using (false) with check (false);
create policy eva_gateway_charge_settlements_deny_all on private.eva_gateway_charge_settlements
  as restrictive for all to public using (false) with check (false);
comment on table private.eva_gateway_event_envelopes is
  'Corpo bruto e evento canônico de gateway. Pode ter dado pessoal: nunca em log nem em tela.';
comment on table private.eva_gateway_charge_settlements is
  'Uma baixa por cobrança da conta de gateway. Efeito único, garantido pelo banco.';

-- Entrada. Conta desconhecida, encerrada ou flag desligada respondem igual (nada gravado).
create or replace function public.eva_gateway_event_receive(
  p_provider_key text,
  p_account_ref text,
  p_token_sha256 text,
  p_payload_sha256 text,
  p_raw_body_base64 text,
  p_request_headers jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account private.eva_billing_accounts;
  v_raw bytea;
  v_event_id uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_account from private.eva_billing_accounts a
   where a.gateway = p_provider_key and a.account_ref = p_account_ref;
  if v_account.id is null or v_account.status = 'closed'
     or not exists (select 1 from private.eva_event_sources s
                     where s.code = p_provider_key and s.kind = 'provider')
     or not coalesce(private.eva_patient_plan_flag(v_account.empresa_id,
                     'eva' || '.' || p_provider_key || '_gateway'), false) then
    return jsonb_build_object('accepted', false, 'reason', 'disabled');
  end if;
  if v_account.webhook_token_sha256 is null or p_token_sha256 is null
     or p_token_sha256 is distinct from v_account.webhook_token_sha256 then
    return jsonb_build_object('accepted', false, 'reason', 'unauthorized');
  end if;

  begin
    v_raw := decode(coalesce(p_raw_body_base64, ''), 'base64');
  exception when others then
    return jsonb_build_object('accepted', false, 'reason', 'invalid');
  end;
  if octet_length(v_raw) not between 1 and 65536
     or coalesce(p_payload_sha256, '') !~ '^[0-9a-f]{64}$'
     or encode(extensions.digest(v_raw, 'sha256'), 'hex') is distinct from p_payload_sha256
     or p_request_headers is null or jsonb_typeof(p_request_headers) <> 'object'
     or octet_length(p_request_headers::text) > 16384 then
    return jsonb_build_object('accepted', false, 'reason', 'invalid');
  end if;

  insert into private.eva_event_inbox(source, event_type, event_key, empresa_id, billing_account_id, payload)
  values (p_provider_key, 'gateway.webhook.received', v_account.id::text || ':' || p_payload_sha256,
          v_account.empresa_id, v_account.id, jsonb_build_object('payloadSha256', p_payload_sha256))
  on conflict (source, event_type, event_key) do nothing
  returning id into v_event_id;
  if v_event_id is null then
    return jsonb_build_object('accepted', true, 'duplicate', true, 'externalEffects', false);
  end if;

  insert into private.eva_gateway_event_envelopes(event_id, provider_key, billing_account_id,
    payload_sha256, raw_body, request_headers)
  values (v_event_id, p_provider_key, v_account.id, p_payload_sha256, v_raw, p_request_headers);
  return jsonb_build_object('accepted', true, 'duplicate', false, 'externalEffects', false);
end;
$$;

-- Leitura em lote. next_attempt_at serve de reserva: se o processador cair, o evento volta sozinho.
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
    returning i.id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', e.event_id,
           'rawBodyBase64', replace(encode(e.raw_body, 'base64'), E'\n', ''),
           'headers', e.request_headers)), '[]'::jsonb)
    into v_events
    from claimed c
    join private.eva_gateway_event_envelopes e on e.event_id = c.id;
  return jsonb_build_object('events', v_events, 'externalEffects', false);
end;
$$;

-- Fecha uma tentativa. WAITING = pendente, sem limite de tempo: adapter bloqueado não vira DEAD.
-- O banco tem a palavra final sobre a baixa: flag, provedor ligado, id repetido e cobrança repetida.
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

-- Mesmo corpo de 20261023130700, mais o filtro das fontes de provedor.
create or replace function public.eva_event_inbox_process(p_source text default null, p_limit integer default 100)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event private.eva_event_inbox;
  v_result text[];
  v_claimed integer := 0;
  v_processed integer := 0;
  v_waiting integer := 0;
  v_ignored integer := 0;
  v_dead integer := 0;
  v_status text;
  v_error text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'eva_event_inbox_invalid_limit' using errcode = '22023';
  end if;

  for v_event in
    select * from private.eva_event_inbox
    where status in ('RECEIVED', 'WAITING')
      and next_attempt_at <= now()
      and (p_source is null or source = p_source)
      and source not in (select s.code from private.eva_event_sources s where s.kind = 'provider')
    order by next_attempt_at, received_at, id
    for update skip locked
    limit p_limit
  loop
    v_claimed := v_claimed + 1;
    begin
      v_result := private.eva_event_inbox_handle(v_event);
      v_status := v_result[1];
      v_error := v_result[2];
    exception when others then
      v_status := 'WAITING';
      v_error := left('error_' || sqlstate || ': ' || sqlerrm, 300);
    end;

    if v_status = 'WAITING' and (v_event.attempts + 1 >= 40 or v_event.received_at < now() - interval '7 days') then
      v_status := 'DEAD';
    end if;

    update private.eva_event_inbox set
      status = v_status,
      attempts = attempts + 1,
      last_error = v_error,
      next_attempt_at = case when v_status = 'WAITING'
        then now() + least(interval '6 hours', interval '1 minute' * power(2, least(v_event.attempts, 9)))
        else next_attempt_at end,
      processed_at = case when v_status in ('PROCESSED', 'IGNORED', 'DEAD') then now() else null end,
      updated_at = now()
    where id = v_event.id;

    case v_status
      when 'PROCESSED' then v_processed := v_processed + 1;
      when 'WAITING' then v_waiting := v_waiting + 1;
      when 'IGNORED' then v_ignored := v_ignored + 1;
      else v_dead := v_dead + 1;
    end case;
  end loop;

  return jsonb_build_object('claimed', v_claimed, 'processed', v_processed, 'waiting', v_waiting,
    'ignored', v_ignored, 'dead', v_dead, 'externalEffects', false);
end;
$$;

revoke all on function public.eva_gateway_event_receive(text, text, text, text, text, jsonb) from public, anon, authenticated;
revoke all on function public.eva_gateway_event_claim(text, integer) from public, anon, authenticated;
revoke all on function public.eva_gateway_event_finish(uuid, text, text, jsonb, text) from public, anon, authenticated;
revoke all on function public.eva_event_inbox_process(text, integer) from public, anon, authenticated;
grant execute on function public.eva_gateway_event_receive(text, text, text, text, text, jsonb) to service_role;
grant execute on function public.eva_gateway_event_claim(text, integer) to service_role;
grant execute on function public.eva_gateway_event_finish(uuid, text, text, jsonb, text) to service_role;
grant execute on function public.eva_event_inbox_process(text, integer) to service_role;

commit;
