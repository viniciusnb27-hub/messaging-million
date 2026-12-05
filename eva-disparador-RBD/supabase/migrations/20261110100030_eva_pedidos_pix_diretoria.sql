-- MobiPedidos, Pix do consumidor (4/4): a Diretoria escolhe o gateway de cada loja.
--
-- RPCs da tela da loja em Gestão MobiPedidos. Só o dono único ativo (mesma regra das contas de
-- cobrança). A chave e o token vão direto para o Vault com nome reservado por conta, como em
-- 20261023144200_gestor_payment_gateway_settings.sql; a leitura devolve só data e 4 últimos
-- caracteres. Do token do webhook fica também o sha256, que é o que o webhook confere.
--
-- SECURITY DEFINER (justificativa): tabelas em pedidos_private e Vault; cada RPC confere o dono
-- antes de ler ou gravar; search_path vazio. Nada é criado aqui: sem a tela, tudo nasce vazio.
-- Rollback: forward-fix (flag desligada, ou conta suspensa).
-- padrao-eva: nome-livre schema pedidos segue o nome mobipedidos_* do porte e do contrato das frentes
-- Não aplicar em produção sem o dono.
begin;

create or replace function pedidos_private.mobipedidos_payment_audit(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_actor uuid,
  p_action text,
  p_entity_id uuid,
  p_after jsonb,
  p_reason text
) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    p_tenant_id, p_restaurant_id, p_actor, p_action, 'store_payment', p_entity_id,
    p_after || jsonb_build_object('reason', p_reason)
  );
end;
$$;
revoke all on function pedidos_private.mobipedidos_payment_audit(uuid, uuid, uuid, text, uuid, jsonb, text) from public, anon, authenticated, service_role;

create or replace function pedidos_private.mobipedidos_payment_reason(p_reason text)
returns text
language plpgsql immutable set search_path = ''
as $$
declare
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if char_length(v_reason) not between 5 and 300 then
    raise exception 'mp_payment_reason_required' using errcode = '22023';
  end if;
  return v_reason;
end;
$$;
revoke all on function pedidos_private.mobipedidos_payment_reason(text) from public, anon, authenticated, service_role;

create or replace function public.eva_mobipedidos_payment_config(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_user uuid := private.eva_billing_account_assert_owner();
  v_settings pedidos_private.store_payment_settings%rowtype;
begin
  if not exists (select 1 from pedidos.restaurants r where r.id = p_restaurant_id) then
    raise exception 'mp_payment_store_not_found' using errcode = 'P0002';
  end if;
  select s.* into v_settings
  from pedidos_private.store_payment_settings s where s.restaurant_id = p_restaurant_id;
  return jsonb_build_object(
    'flagEnabled', coalesce(private.eva_patient_plan_flag(null::uuid, 'eva.mobipedidos_consumer_pix'), false),
    'ready', pedidos_private.mobipedidos_online_pix_ready(p_restaurant_id),
    'settings', jsonb_build_object(
      'gateway', v_settings.gateway,
      'environment', coalesce(v_settings.environment, 'sandbox'),
      'pixEnabled', coalesce(v_settings.pix_enabled, false),
      'pixTtlMinutes', coalesce(v_settings.pix_ttl_minutes, 15),
      'updatedAt', v_settings.updated_at
    ),
    'providers', coalesce((
      select jsonb_agg(jsonb_build_object('code', p.code, 'name', p.name, 'enabled', p.enabled) order by p.code)
      from private.eva_billing_providers p where p.code in ('asaas', 'paglog')
    ), '[]'::jsonb),
    'accounts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id,
        'gateway', a.gateway,
        'environment', a.environment,
        'status', a.status,
        'accountRef', a.account_ref,
        'legalDocument', a.legal_document,
        'legalName', a.legal_name,
        'apiKeyLast4', a.api_key_last4,
        'apiKeySetAt', a.api_key_set_at,
        'webhookTokenSetAt', a.webhook_token_set_at,
        'webhookPath', '/functions/v1/pedidos-payments/webhook?conta=' || a.id
      ) order by a.environment, a.gateway)
      from pedidos_private.store_payment_accounts a
      where a.restaurant_id = p_restaurant_id
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.eva_mobipedidos_payment_config_save(
  p_restaurant_id uuid,
  p_payload jsonb,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := private.eva_billing_account_assert_owner();
  v_reason text := pedidos_private.mobipedidos_payment_reason(p_reason);
  v_restaurant pedidos.restaurants%rowtype;
  v_gateway text := nullif(p_payload ->> 'gateway', '');
  v_environment text := coalesce(nullif(p_payload ->> 'environment', ''), 'sandbox');
  v_pix boolean;
  v_ttl integer;
begin
  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  if not found then
    raise exception 'mp_payment_store_not_found' using errcode = 'P0002';
  end if;
  if jsonb_typeof(p_payload) is distinct from 'object'
    or (v_gateway is not null and v_gateway not in ('asaas', 'paglog'))
    or v_environment not in ('sandbox', 'production')
    or jsonb_typeof(p_payload -> 'pixEnabled') is distinct from 'boolean'
    or coalesce(p_payload ->> 'pixTtlMinutes', '15') !~ '^[0-9]{1,2}$' then
    raise exception 'mp_payment_invalid_payload' using errcode = '22023';
  end if;
  v_pix := (p_payload ->> 'pixEnabled')::boolean;
  v_ttl := coalesce(p_payload ->> 'pixTtlMinutes', '15')::integer;
  if v_ttl not between 5 and 60 or (v_pix and v_gateway is null) then
    raise exception 'mp_payment_invalid_payload' using errcode = '22023';
  end if;

  insert into pedidos_private.store_payment_settings as s (
    restaurant_id, tenant_id, gateway, environment, pix_enabled, pix_ttl_minutes, updated_by
  ) values (
    v_restaurant.id, v_restaurant.tenant_id, v_gateway, v_environment, v_pix, v_ttl, v_user
  )
  on conflict (restaurant_id) do update
    set gateway = excluded.gateway, environment = excluded.environment,
        pix_enabled = excluded.pix_enabled, pix_ttl_minutes = excluded.pix_ttl_minutes,
        updated_by = excluded.updated_by, updated_at = now(), version = s.version + 1;

  perform pedidos_private.mobipedidos_payment_audit(
    v_restaurant.tenant_id, v_restaurant.id, v_user, 'store_payment.settings_saved', v_restaurant.id,
    jsonb_build_object('gateway', v_gateway, 'environment', v_environment, 'pixEnabled', v_pix, 'pixTtlMinutes', v_ttl),
    v_reason
  );
  return public.eva_mobipedidos_payment_config(p_restaurant_id);
end;
$$;

create or replace function public.eva_mobipedidos_payment_account_save(
  p_restaurant_id uuid,
  p_account_id uuid,
  p_payload jsonb,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := private.eva_billing_account_assert_owner();
  v_reason text := pedidos_private.mobipedidos_payment_reason(p_reason);
  v_restaurant pedidos.restaurants%rowtype;
  v_id uuid := coalesce(p_account_id, gen_random_uuid());
  v_document text := regexp_replace(coalesce(p_payload ->> 'legalDocument', ''), '\D', '', 'g');
begin
  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  if not found then
    raise exception 'mp_payment_store_not_found' using errcode = 'P0002';
  end if;
  if jsonb_typeof(p_payload) is distinct from 'object' then
    raise exception 'mp_payment_invalid_payload' using errcode = '22023';
  end if;
  -- Chave e token em claro nunca passam por aqui: têm comando próprio, que grava no Vault.
  if p_payload ? 'apiKey' or p_payload ? 'webhookToken' then
    raise exception 'mp_payment_secret_forbidden' using errcode = '22023';
  end if;

  if p_account_id is null then
    insert into pedidos_private.store_payment_accounts (
      id, tenant_id, restaurant_id, gateway, environment, account_ref, legal_document, legal_name,
      api_key_vault_name, webhook_token_vault_name, created_by
    ) values (
      v_id, v_restaurant.tenant_id, v_restaurant.id, p_payload ->> 'gateway', p_payload ->> 'environment',
      p_payload ->> 'accountRef', v_document, p_payload ->> 'legalName',
      'mobipedidos_gateway_api_key:' || v_id, 'mobipedidos_gateway_webhook_token:' || v_id, v_user
    );
  else
    update pedidos_private.store_payment_accounts a
    set account_ref = coalesce(nullif(p_payload ->> 'accountRef', ''), a.account_ref),
        legal_document = coalesce(nullif(v_document, ''), a.legal_document),
        legal_name = coalesce(nullif(p_payload ->> 'legalName', ''), a.legal_name),
        version = a.version + 1,
        updated_at = now()
    where a.id = p_account_id and a.restaurant_id = p_restaurant_id and a.status = 'draft';
    if not found then
      raise exception 'mp_payment_account_not_editable' using errcode = '55000';
    end if;
  end if;

  perform pedidos_private.mobipedidos_payment_audit(
    v_restaurant.tenant_id, v_restaurant.id, v_user, 'store_payment.account_saved', v_id,
    jsonb_build_object('gateway', p_payload ->> 'gateway', 'environment', p_payload ->> 'environment'),
    v_reason
  );
  return public.eva_mobipedidos_payment_config(p_restaurant_id);
end;
$$;

-- Grava (ou troca) a chave ou o token no Vault. Devolve só data e 4 últimos da chave.
create or replace function public.eva_mobipedidos_payment_secret_save(
  p_restaurant_id uuid,
  p_account_id uuid,
  p_kind text,
  p_secret text,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := private.eva_billing_account_assert_owner();
  v_reason text := pedidos_private.mobipedidos_payment_reason(p_reason);
  v_secret text := btrim(coalesce(p_secret, ''));
  v_account pedidos_private.store_payment_accounts%rowtype;
  v_name text;
  v_vault_id uuid;
begin
  if p_kind not in ('api_key', 'webhook_token') then
    raise exception 'mp_payment_invalid_payload' using errcode = '22023';
  end if;
  if char_length(v_secret) not between 16 and 4096 or v_secret ~ '[[:cntrl:][:space:]]' then
    raise exception 'mp_payment_secret_invalid' using errcode = '22023';
  end if;
  select a.* into v_account
  from pedidos_private.store_payment_accounts a
  where a.id = p_account_id and a.restaurant_id = p_restaurant_id
  for update;
  if not found then
    raise exception 'mp_payment_account_not_found' using errcode = 'P0002';
  end if;
  if v_account.status = 'closed' then
    raise exception 'mp_payment_account_closed' using errcode = '55000';
  end if;

  v_name := case p_kind when 'api_key' then v_account.api_key_vault_name else v_account.webhook_token_vault_name end;
  select vs.id into v_vault_id from vault.secrets vs where vs.name = v_name;
  if v_vault_id is null then
    perform vault.create_secret(v_secret, v_name, 'MobiPedidos: ' || p_kind || ' do gateway ' || v_account.gateway);
  else
    perform vault.update_secret(v_vault_id, v_secret);
  end if;

  if p_kind = 'api_key' then
    update pedidos_private.store_payment_accounts
    set api_key_last4 = right(v_secret, 4), api_key_set_at = now(), secret_set_by = v_user, updated_at = now()
    where id = v_account.id;
  else
    update pedidos_private.store_payment_accounts
    set webhook_token_sha256 = pedidos_private.mobipedidos_sha256(v_secret),
        webhook_token_set_at = now(), secret_set_by = v_user, updated_at = now()
    where id = v_account.id;
  end if;

  perform pedidos_private.mobipedidos_payment_audit(
    v_account.tenant_id, v_account.restaurant_id, v_user, 'store_payment.secret_set', v_account.id,
    jsonb_build_object('kind', p_kind), v_reason
  );
  return jsonb_build_object(
    'accountId', v_account.id,
    'kind', p_kind,
    'last4', case when p_kind = 'api_key' then right(v_secret, 4) end,
    'setAt', now()
  );
end;
$$;

create or replace function public.eva_mobipedidos_payment_account_status(
  p_restaurant_id uuid,
  p_account_id uuid,
  p_status text,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := private.eva_billing_account_assert_owner();
  v_reason text := pedidos_private.mobipedidos_payment_reason(p_reason);
  v_account pedidos_private.store_payment_accounts%rowtype;
begin
  if p_status not in ('active', 'suspended', 'closed') then
    raise exception 'mp_payment_invalid_payload' using errcode = '22023';
  end if;
  select a.* into v_account
  from pedidos_private.store_payment_accounts a
  where a.id = p_account_id and a.restaurant_id = p_restaurant_id
  for update;
  if not found then
    raise exception 'mp_payment_account_not_found' using errcode = 'P0002';
  end if;
  if v_account.status = 'closed' then
    raise exception 'mp_payment_account_closed' using errcode = '55000';
  end if;
  if p_status = 'active' and (v_account.api_key_set_at is null or v_account.webhook_token_sha256 is null) then
    raise exception 'mp_payment_account_incomplete' using errcode = '55000';
  end if;
  update pedidos_private.store_payment_accounts
  set status = p_status, version = version + 1, updated_at = now()
  where id = v_account.id;
  perform pedidos_private.mobipedidos_payment_audit(
    v_account.tenant_id, v_account.restaurant_id, v_user, 'store_payment.account_status', v_account.id,
    jsonb_build_object('from', v_account.status, 'to', p_status), v_reason
  );
  return public.eva_mobipedidos_payment_config(p_restaurant_id);
end;
$$;

revoke all on function public.eva_mobipedidos_payment_config(uuid) from public, anon, service_role;
revoke all on function public.eva_mobipedidos_payment_config_save(uuid, jsonb, text) from public, anon, service_role;
revoke all on function public.eva_mobipedidos_payment_account_save(uuid, uuid, jsonb, text) from public, anon, service_role;
revoke all on function public.eva_mobipedidos_payment_secret_save(uuid, uuid, text, text, text) from public, anon, service_role;
revoke all on function public.eva_mobipedidos_payment_account_status(uuid, uuid, text, text) from public, anon, service_role;
grant execute on function public.eva_mobipedidos_payment_config(uuid) to authenticated;
grant execute on function public.eva_mobipedidos_payment_config_save(uuid, jsonb, text) to authenticated;
grant execute on function public.eva_mobipedidos_payment_account_save(uuid, uuid, jsonb, text) to authenticated;
grant execute on function public.eva_mobipedidos_payment_secret_save(uuid, uuid, text, text, text) to authenticated;
grant execute on function public.eva_mobipedidos_payment_account_status(uuid, uuid, text, text) to authenticated;

commit;
