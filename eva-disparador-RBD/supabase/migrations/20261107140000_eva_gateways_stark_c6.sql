-- Gateways Stark e C6 ao lado dos gateways que já existem, DESLIGADOS.
--
-- O que entra (só aditivo/compensatório):
-- 1. provedores `stark` e `c6` em private.eva_billing_providers com enabled = false (o gatilho
--    eva_billing_account_provider_disabled impede conta ativa e a rota ignora provedor desligado);
-- 2. `stark` no catálogo public.eva_finance_gateway_provider_catalog (lifecycle disabled,
--    external_calls_enabled = false) e no CHECK de provider_key (lista padrão + todo valor que já
--    exista na tabela); `c6` já está no CHECK, e a linha do catálogo só é criada se faltar;
-- 3. flags eva.stark_gateway e eva.c6_gateway, desligadas (molde da flag do gateway anterior: webhook
--    do provedor grava eventos, sem processar). eva.gateway_por_empresa continua sendo a da tela;
-- 4. fonte de evento kind = 'provider' para cada um (eva_event_sources), para a caixa de eventos
--    de gateway (20261107120000) aceitar o provedor quando a flag e o enabled forem ligados;
-- 5. eva_gateway_token_save recriada com o mesmo corpo de 20261031231000 e duas mudanças só para
--    stark e c6, cujo segredo é um JSON compacto com várias credenciais (ID do projeto e chave;
--    client id, client secret, certificado e chave): o limite do segredo sobe para 16384 e os
--    "4 últimos" deixam de vir do próprio segredo (viraria pedaço de chave) e passam a ser o final
--    do SHA-256 dele, só uma impressão digital para a Diretoria saber que o segredo mudou. Para
--    todos os gateways, a Diretoria também é exigida na empresa dona da conta, e não só na empresa
--    informada por quem chama;
-- 6. eva_gateway_event_claim recriada com a conta do evento (account_ref e ambiente): quem confere a
--    assinatura precisa saber de qual conta o evento veio, e o evento não diz;
-- 7. eva_gateway_event_finish recriada com uma trava: baixa só de cobrança que a conta emitiu, com o
--    mesmo valor; fora disso o evento fica WAITING. O gateway sem webhook ligado só chega à baixa pela sincronização,
--    que nasce de uma linha de eva_gateway_charges com o valor já conferido, e o webhook dela segue
--    bloqueado no adapter: a trava não muda esse caminho. O Asaas tem caixa própria.
--
-- Nenhum provedor chamado, nenhuma flag ligada, nenhum dado existente alterado.
-- dono: Diretoria (Ederson) liga provedor e flags por empresa quando o adapter real existir.
-- SECURITY DEFINER (justificativa): eva_gateway_token_save grava no Vault e em private, fora do
-- alcance da API; search_path vazio, nomes qualificados, só Diretoria da empresa com a flag
-- eva.gateway_por_empresa ligada, e GRANT só para authenticated (sem public/anon).
-- eva_gateway_event_claim e eva_gateway_event_finish leem e gravam em private; EXECUTE só
-- service_role e ambas checam auth.role().
-- Rollback: forward-fix (provedores continuam desligados; nada a desfazer).
begin;

-- ── 1. Flags desligadas ─────────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults(flag_key, enabled) values
  ('eva.stark_gateway', false), -- dono: webhook da Stark grava eventos (sem processar)
  ('eva.c6_gateway', false)     -- dono: webhook do C6 grava eventos (sem processar)
on conflict (flag_key) do nothing;

-- ── 2. Provedores desligados ────────────────────────────────────────────────────────────────
insert into private.eva_billing_providers(code, name, enabled)
values ('stark', 'Stark', false), ('c6', 'C6', false)
on conflict (code) do nothing;

insert into private.eva_event_sources(code, kind, billing_provider)
values ('stark', 'provider', 'stark'), ('c6', 'provider', 'c6')
on conflict (code) do nothing;

-- ── 3. Catálogo ─────────────────────────────────────────────────────────────────────────────
do $$
declare
  v_constraint record;
  v_list text;
begin
  for v_constraint in
    select c.conname
      from pg_catalog.pg_constraint c
     where c.conrelid = 'public.eva_finance_gateway_provider_catalog'::regclass
       and c.contype = 'c'
       and pg_catalog.pg_get_constraintdef(c.oid) ilike '%provider_key%'
       and pg_catalog.pg_get_constraintdef(c.oid) not ilike '%external_calls_enabled%'
  loop
    execute format('alter table public.eva_finance_gateway_provider_catalog drop constraint %I',
                   v_constraint.conname);
  end loop;
  select string_agg(pg_catalog.quote_literal(k.provider_key), ', ' order by k.provider_key)
    into v_list
    from (
      select unnest(array['asaas', 'mercado_pago', 'c6', 'stark']) as provider_key
      union
      select c.provider_key from public.eva_finance_gateway_provider_catalog c
    ) k;
  execute format(
    'alter table public.eva_finance_gateway_provider_catalog
       add constraint eva_finance_gateway_provider_catalog_provider_key_check
       check (provider_key in (%s))', v_list);
end;
$$;

insert into public.eva_finance_gateway_provider_catalog(provider_key, display_name, lifecycle_state,
                                                        external_calls_enabled, guidance)
values
  ('stark', 'Stark', 'disabled', false,
   'Alternativa ao Asaas, desligada. Chamadas reais bloqueadas até o sandbox oficial.'),
  ('c6', 'C6', 'disabled', false,
   'Alternativa ao Asaas, desligada. Chamadas reais bloqueadas até o sandbox oficial.')
on conflict (provider_key) do nothing;

-- ── 4. Token da conta: Stark e C6 guardam um JSON com várias credenciais ─────────────────────
create or replace function public.eva_gateway_token_save(
  p_empresa_id uuid,
  p_billing_account_id uuid,
  p_token text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := private.eva_gateway_assert_diretoria(p_empresa_id);
  v_reason text := btrim(coalesce(p_reason, ''));
  v_token text := btrim(coalesce(p_token, ''));
  v_account private.eva_billing_accounts;
  v_secret_id uuid;
  v_row private.eva_billing_account_secrets;
  v_multi boolean;
  v_last4 text;
begin
  if char_length(v_reason) < 5 or char_length(v_reason) > 300 then
    raise exception 'gateway_reason_required' using errcode = '22023';
  end if;
  select * into v_account from private.eva_billing_accounts a where a.id = p_billing_account_id;
  if v_account.id is null then
    raise exception 'gateway_account_not_found' using errcode = 'P0002';
  end if;
  -- A conta informada pode ser de outra empresa: vale a Diretoria da dona dela.
  perform private.eva_gateway_assert_diretoria(v_account.empresa_id);
  v_multi := v_account.gateway in ('stark', 'c6');
  if char_length(v_token) < 8 or char_length(v_token) > (case when v_multi then 16384 else 4096 end)
     or v_token ~ '[[:cntrl:][:space:]]' then
    raise exception 'gateway_token_invalid' using errcode = '22023';
  end if;
  if v_account.status = 'closed' then
    raise exception 'gateway_account_closed' using errcode = '55000';
  end if;
  if v_account.api_key_vault_name !~ '^eva_gateway/' then
    raise exception 'gateway_secret_name_reserved' using errcode = '42501';
  end if;
  -- Gate por tenant: a flag também precisa estar ligada na empresa dona da conta.
  if not coalesce(private.eva_patient_plan_flag(v_account.empresa_id, 'eva.gateway_por_empresa'), false) then
    raise exception 'gateway_por_empresa_disabled' using errcode = '55000';
  end if;

  -- O segredo é sempre o do NOME atual da conta (é por ele que o runtime lê); nunca o de outra conta.
  select vs.id into v_secret_id from vault.secrets vs where vs.name = v_account.api_key_vault_name;
  if v_secret_id is not null and exists (
    select 1 from private.eva_billing_account_secrets o
     where o.vault_secret_id = v_secret_id and o.billing_account_id <> v_account.id
  ) then
    raise exception 'gateway_secret_shared' using errcode = '23505';
  end if;
  if v_secret_id is null then
    v_secret_id := vault.create_secret(v_token, v_account.api_key_vault_name,
      'Eva: token do gateway ' || v_account.gateway || ' (' || v_account.environment || ')');
  else
    perform vault.update_secret(v_secret_id, v_token);
  end if;

  -- Stark e C6: nunca um pedaço do segredo, só o final da impressão digital dele.
  v_last4 := case when v_multi
    then right(encode(pg_catalog.sha256(pg_catalog.convert_to(v_token, 'UTF8')), 'hex'), 4)
    else right(v_token, 4) end;
  insert into private.eva_billing_account_secrets(billing_account_id, vault_secret_id, last4, set_by, set_at)
  values (v_account.id, v_secret_id, v_last4, v_user, now())
  on conflict (billing_account_id) do update
    set vault_secret_id = excluded.vault_secret_id, last4 = excluded.last4,
        set_by = excluded.set_by, set_at = excluded.set_at
  returning * into v_row;

  perform private.eva_billing_account_audit(v_account.id, 'billing_account.secret_set', v_reason, null,
    jsonb_build_object('last4', v_row.last4, 'gateway', v_account.gateway,
                       'environment', v_account.environment));
  return jsonb_build_object('billingAccountId', v_account.id, 'last4', v_row.last4,
                            'setAt', v_row.set_at, 'setBy', v_user);
end;
$$;
revoke all on function public.eva_gateway_token_save(uuid, uuid, text, text) from public, anon;
grant execute on function public.eva_gateway_token_save(uuid, uuid, text, text) to authenticated;

-- ── 6. Conta do evento ──────────────────────────────────────────────────────────────────────
-- Mesmo corpo de 20261107130200, mais account_ref e ambiente da conta que recebeu o evento.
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
           'origin', case when c.event_type = 'gateway.charge.synced' then 'sync' else 'webhook' end,
           'accountRef', a.account_ref,
           'environment', a.environment)), '[]'::jsonb)
    into v_events
    from claimed c
    join private.eva_gateway_event_envelopes e on e.event_id = c.id
    join private.eva_billing_accounts a on a.id = e.billing_account_id;
  return jsonb_build_object('events', v_events, 'externalEffects', false);
end;
$$;
revoke all on function public.eva_gateway_event_claim(text, integer) from public, anon, authenticated;
grant execute on function public.eva_gateway_event_claim(text, integer) to service_role;

-- ── 7. Baixa só de cobrança da conta ────────────────────────────────────────────────────────
-- Mesmo corpo de 20261107130200, mais a conferência em eva_gateway_charges antes da baixa.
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
    elsif not exists (select 1 from private.eva_gateway_charges c
                       where c.billing_account_id = v_envelope.billing_account_id
                         and c.provider_key = v_envelope.provider_key
                         and c.external_charge_id = v_charge) then
      -- Cobrança que esta conta não emitiu: nada dá baixa. Pode só não ter sido gravada ainda.
      v_status := 'WAITING';
      v_reason := 'gateway_charge_unknown';
    elsif not exists (select 1 from private.eva_gateway_charges c
                       where c.billing_account_id = v_envelope.billing_account_id
                         and c.provider_key = v_envelope.provider_key
                         and c.external_charge_id = v_charge
                         and c.amount_cents = v_amount) then
      v_status := 'WAITING';
      v_reason := 'gateway_charge_amount_mismatch';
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

commit;
