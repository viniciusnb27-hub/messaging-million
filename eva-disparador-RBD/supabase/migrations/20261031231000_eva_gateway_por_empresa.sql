-- Trem 47 (F2, B1/B2): gateway por empresa/CNPJ com token no cofre (Vault) e Paglog como
-- alternativa desligada.
--
-- Configuração do gateway por empresa = a conta de cobrança que já existe
-- (private.eva_billing_accounts, 20261023130600): provedor (gateway), ambiente, status e só o
-- NOME do segredo no Vault. Esta migration não cria outra tabela de configuração; ela:
-- 1. cria as flags DESLIGADAS eva.gateway_por_empresa (tela/RPCs), eva.paglog_gateway (webhook
--    da Paglog) e eva.empresa_cliente_usuarios (Usuários de outra empresa na tela do dono);
-- 2. registra a Paglog como provedor DESLIGADO (eva_billing_providers.enabled = false: o gatilho
--    eva_billing_accounts_guard já impede conta 'active' de provedor desligado) e no catálogo
--    eva_finance_gateway_provider_catalog com lifecycle 'disabled' e external_calls_enabled = false;
-- 3. private.eva_billing_account_secrets: quando, quem e os 4 últimos caracteres do token que a
--    Diretoria colou na tela (o valor fica só no Vault, nunca volta para o navegador);
-- 4. RPCs da tela (Integrações -> Gateways): eva_gateway_contas (leitura) e
--    eva_gateway_token_save (grava o token no Vault com o nome da conta);
-- 5. RPC do webhook eva-paglog-webhook (service_role): com a flag da empresa desligada responde
--    'disabled'; ligada só grava em eva_finance_gateway_webhook_events (nada é processado).
--
-- MobiMedical: nada muda. Contrato sem billing_account_id continua na conta legada da EVA
-- (eva_finance_asaas_runtime_secret, segredo eva_asaas_api_key), que esta migration não toca.
-- O token só é gravado em nomes do prefixo reservado eva_gateway/, então nenhum segredo
-- existente (inclusive eva_asaas_api_key) pode ser sobrescrito pela tela.
--
-- SECURITY DEFINER (justificativa): authenticated não tem USAGE em private nem acesso ao Vault.
-- As RPCs da tela exigem o dono C-Level único com '*' na empresa em que está (Diretoria) e a
-- flag eva.gateway_por_empresa ligada nessa empresa; a do webhook exige service_role.
-- search_path vazio e nomes qualificados. Nenhuma devolve o token. GRANT restrito.
--
-- Revisão Opus (29/10): conta de cliente só com segredo eva_gateway/ (upsert) e nunca
-- eva_asaas_api_key (gatilho); com token salvo o nome do segredo não muda; um segredo por conta;
-- o token é gravado no segredo do nome ATUAL da conta; flag conferida também na empresa da conta;
-- webhook ignora conta encerrada; CHECK do catálogo montado com os valores já existentes.
--
-- Nenhuma flag ligada, nenhum provedor chamado, nenhum dado existente alterado.
-- dono: Diretoria (Ederson) liga as flags por empresa quando quiser usar.
begin;

-- ── 1. Flags (desligadas) ───────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults(flag_key, enabled) values
  ('eva.gateway_por_empresa', false),   -- dono: tela Integrações -> Gateways e RPCs
  ('eva.paglog_gateway', false),        -- dono: webhook da Paglog grava eventos (sem processar)
  ('eva.empresa_cliente_usuarios', false) -- dono: escolher a empresa na tela de Usuários
on conflict (flag_key) do nothing;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('GATEWAY_POR_EMPRESA', 'FINANCE',
        'Gateway por empresa: token da conta de cobrança gravado no cofre pela Diretoria', 'HIGH')
on conflict (code) do nothing;

-- ── 2. Paglog desligada ─────────────────────────────────────────────────────────────────────
insert into private.eva_billing_providers(code, name, enabled)
values ('paglog', 'Paglog', false)
on conflict (code) do nothing;

-- Amplia o CHECK do provider_key do catálogo (compensatória: só aceita um valor a mais).
-- Prod e repo divergem: a lista nova é a padrão + paglog + todo provider_key que já exista na
-- tabela, para o ADD CONSTRAINT nunca falhar por uma linha que só existe em produção.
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
      select unnest(array['asaas', 'mercado_pago', 'c6', 'paglog']) as provider_key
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
values ('paglog', 'Paglog', 'disabled', false,
        'Alternativa ao Asaas, desligada. Chamadas reais bloqueadas até o sandbox oficial (Jean).')
on conflict (provider_key) do nothing;

-- ── 3. Metadados do token (sem valor) ───────────────────────────────────────────────────────
create table if not exists private.eva_billing_account_secrets (
  billing_account_id uuid primary key references private.eva_billing_accounts(id) on delete restrict,
  vault_secret_id uuid not null,
  last4 text not null check (char_length(last4) between 1 and 4),
  set_by uuid references auth.users(id) on delete set null,
  set_at timestamptz not null default now()
);
alter table private.eva_billing_account_secrets enable row level security;
alter table private.eva_billing_account_secrets force row level security;
revoke all on table private.eva_billing_account_secrets from public, anon, authenticated;
drop policy if exists eva_billing_account_secrets_deny_all on private.eva_billing_account_secrets;
create policy eva_billing_account_secrets_deny_all on private.eva_billing_account_secrets
  as restrictive for all to public using (false) with check (false);
comment on table private.eva_billing_account_secrets is
  'Quando, quem e os 4 últimos caracteres do token da conta de cobrança. O valor fica só no Vault.';
-- Um segredo do Vault pertence a uma conta só (carteiras nunca se misturam).
create unique index if not exists eva_billing_account_secrets_vault_secret_uidx
  on private.eva_billing_account_secrets(vault_secret_id);

-- Depois do token salvo, o nome do segredo da conta não muda (o runtime lê pelo nome:
-- eva_billing_account_runtime_secret). Conta de cliente só usa nomes do prefixo eva_gateway/
-- (nunca eva_asaas_api_key, a chave da EVA/MobiMedical).
create or replace function private.eva_billing_account_secret_name_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.owner_kind = 'customer' and new.api_key_vault_name = 'eva_asaas_api_key' then
    raise exception 'eva_billing_account_vault_name_invalid' using errcode = '23514';
  end if;
  if tg_op = 'UPDATE' and new.api_key_vault_name is distinct from old.api_key_vault_name
     and exists (select 1 from private.eva_billing_account_secrets s where s.billing_account_id = old.id) then
    raise exception 'eva_billing_account_secret_name_locked' using errcode = '55000';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_billing_account_secret_name_guard() from public, anon, authenticated, service_role;
drop trigger if exists eva_billing_account_secret_name_guard on private.eva_billing_accounts;
create trigger eva_billing_account_secret_name_guard
  before insert or update on private.eva_billing_accounts
  for each row execute function private.eva_billing_account_secret_name_guard();

-- eva_billing_account_upsert (20261023130600): mesmo corpo, mais uma regra no fim. Conta de
-- cliente cadastrada pela tela/RPC só aceita segredo no prefixo eva_gateway/, o único em que
-- eva_gateway_token_save grava; assim a conta nunca lê a chave de outra carteira.
create or replace function public.eva_billing_account_upsert(
  p_empresa_id uuid,
  p_account_id uuid,
  p_payload jsonb,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := private.eva_billing_account_assert_owner();
  v_before private.eva_billing_accounts;
  v_after private.eva_billing_accounts;
  v_token_hash text := nullif(p_payload->>'webhookTokenSha256', '');
begin
  if p_payload is null or jsonb_typeof(p_payload) <> 'object'
     or char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_billing_account_invalid_payload' using errcode = '22023';
  end if;
  if p_payload ? 'apiKey' or p_payload ? 'webhookToken' then
    -- A chave e o token em claro nunca passam por aqui; vão direto para o Vault/env.
    raise exception 'eva_billing_account_secret_forbidden' using errcode = '22023';
  end if;

  if p_account_id is null then
    insert into private.eva_billing_accounts(empresa_id, owner_kind, legal_document, legal_name, gateway,
      environment, account_ref, api_key_vault_name, webhook_token_sha256, created_by)
    values (p_empresa_id, p_payload->>'ownerKind', regexp_replace(coalesce(p_payload->>'legalDocument', ''), '\D', '', 'g'),
      p_payload->>'legalName', coalesce(nullif(p_payload->>'gateway', ''), 'asaas'),
      p_payload->>'environment', p_payload->>'accountRef',
      p_payload->>'apiKeyVaultName', v_token_hash, v_user)
    returning * into v_after;
    perform private.eva_billing_account_audit(v_after.id, 'billing_account.created', p_reason, null,
      private.eva_billing_account_json(v_after, true));
  else
    select * into v_before from private.eva_billing_accounts
    where id = p_account_id and empresa_id = p_empresa_id
    for update;
    if v_before.id is null then
      raise exception 'eva_billing_account_not_found' using errcode = 'P0002';
    end if;
    update private.eva_billing_accounts set
      legal_document = coalesce(regexp_replace(nullif(p_payload->>'legalDocument', ''), '\D', '', 'g'), legal_document),
      legal_name = coalesce(nullif(p_payload->>'legalName', ''), legal_name),
      account_ref = coalesce(nullif(p_payload->>'accountRef', ''), account_ref),
      api_key_vault_name = coalesce(nullif(p_payload->>'apiKeyVaultName', ''), api_key_vault_name),
      webhook_token_sha256 = coalesce(v_token_hash, webhook_token_sha256)
    where id = p_account_id
    returning * into v_after;
    perform private.eva_billing_account_audit(v_after.id, 'billing_account.updated', p_reason,
      private.eva_billing_account_json(v_before, true), private.eva_billing_account_json(v_after, true));
  end if;
  if v_after.owner_kind = 'customer' and v_after.api_key_vault_name !~ '^eva_gateway/' then
    raise exception 'eva_billing_account_vault_name_invalid' using errcode = '23514';
  end if;
  return private.eva_billing_account_json(v_after, true);
end;
$$;
revoke all on function public.eva_billing_account_upsert(uuid, uuid, jsonb, text) from public, anon;
grant execute on function public.eva_billing_account_upsert(uuid, uuid, jsonb, text) to authenticated;

-- ── 4. Regras da tela ───────────────────────────────────────────────────────────────────────
-- Diretoria = dono C-Level único, com '*' na empresa em que está, e a flag ligada nela.
create or replace function private.eva_gateway_assert_diretoria(p_empresa_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
begin
  if p_empresa_id is null or v_user is null
     or not coalesce(private.eva_is_active_single_owner(v_user), false)
     or not coalesce(private.eva_meta_ads_is_diretoria(p_empresa_id, v_user), false) then
    raise exception 'gateway_diretoria_required' using errcode = '42501';
  end if;
  if not coalesce(private.eva_patient_plan_flag(p_empresa_id, 'eva.gateway_por_empresa'), false) then
    raise exception 'gateway_por_empresa_disabled' using errcode = '55000';
  end if;
  return v_user;
end;
$$;
revoke all on function private.eva_gateway_assert_diretoria(uuid) from public, anon, authenticated, service_role;

-- Leitura da tela: provedores, empresas ativas e as contas de cobrança de cada uma, com o
-- estado do token (data, quem e 4 últimos caracteres). Nunca o valor.
create or replace function public.eva_gateway_contas(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.eva_gateway_assert_diretoria(p_empresa_id);
  return jsonb_build_object(
    'generatedAt', now(),
    'providers', coalesce((
      select jsonb_agg(jsonb_build_object('code', p.code, 'name', p.name, 'enabled', p.enabled)
                       order by p.code)
        from private.eva_billing_providers p), '[]'::jsonb),
    'empresas', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', e.id,
               'name', e.name,
               'slug', e.slug,
               'gatewayFlag', coalesce(private.eva_patient_plan_flag(e.id, 'eva.gateway_por_empresa'), false),
               'legalIdentity', (
                 select jsonb_build_object('cnpj', l.cnpj, 'legalName', l.legal_name)
                   from public.eva_finance_tenant_legal_identities l
                  where l.empresa_id = e.id),
               'accounts', coalesce((
                 select jsonb_agg(private.eva_billing_account_json(a, true) || jsonb_build_object(
                          'secret', case when s.billing_account_id is null then null else
                            jsonb_build_object('last4', s.last4, 'setAt', s.set_at,
                                               'setBy', coalesce(pr.name, pr.email))
                          end)
                          order by a.environment, a.created_at)
                   from private.eva_billing_accounts a
                   left join private.eva_billing_account_secrets s on s.billing_account_id = a.id
                   left join public.profiles pr on pr.id = s.set_by
                  where a.empresa_id = e.id), '[]'::jsonb))
             order by e.name)
        from public.crm_empresas e
       where e.active), '[]'::jsonb));
end;
$$;
revoke all on function public.eva_gateway_contas(uuid) from public, anon;
grant execute on function public.eva_gateway_contas(uuid) to authenticated;

-- Grava (ou troca) o token da conta direto no Vault, com o nome da conta. Só nomes do prefixo
-- reservado eva_gateway/ (a tela gera); devolve só data, quem e os 4 últimos caracteres.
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
begin
  if char_length(v_reason) < 5 or char_length(v_reason) > 300 then
    raise exception 'gateway_reason_required' using errcode = '22023';
  end if;
  if char_length(v_token) < 8 or char_length(v_token) > 4096 or v_token ~ '[[:cntrl:][:space:]]' then
    raise exception 'gateway_token_invalid' using errcode = '22023';
  end if;
  select * into v_account from private.eva_billing_accounts a where a.id = p_billing_account_id;
  if v_account.id is null then
    raise exception 'gateway_account_not_found' using errcode = 'P0002';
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

  insert into private.eva_billing_account_secrets(billing_account_id, vault_secret_id, last4, set_by, set_at)
  values (v_account.id, v_secret_id, right(v_token, 4), v_user, now())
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

-- ── 5. Webhook da Paglog (service_role) ─────────────────────────────────────────────────────
-- Conta pelo accountRef; flag eva.paglog_gateway da empresa da conta; token do webhook pelo
-- sha256 já guardado na conta. Ligada, só grava o evento (idempotente) como 'received'.
create or replace function public.eva_paglog_webhook_record(
  p_account_ref text,
  p_token_sha256 text,
  p_provider_event_id text,
  p_event_type text,
  p_payload_sha256 text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account private.eva_billing_accounts;
  v_config_id uuid;
  v_event_id uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_account from private.eva_billing_accounts a
   where a.gateway = 'paglog' and a.account_ref = p_account_ref;
  -- Conta desconhecida e flag desligada respondem igual (o chamador não descobre contas).
  -- Conta encerrada também responde como desligada.
  if v_account.id is null or v_account.status = 'closed'
     or not coalesce(private.eva_patient_plan_flag(v_account.empresa_id, 'eva.paglog_gateway'), false) then
    return jsonb_build_object('accepted', false, 'reason', 'disabled');
  end if;
  if v_account.webhook_token_sha256 is null or p_token_sha256 is null
     or p_token_sha256 is distinct from v_account.webhook_token_sha256 then
    return jsonb_build_object('accepted', false, 'reason', 'unauthorized');
  end if;
  if coalesce(p_provider_event_id, '') !~ '^[A-Za-z0-9._:-]{1,255}$'
     or coalesce(p_event_type, '') !~ '^[A-Za-z0-9._:-]{1,120}$'
     or coalesce(p_payload_sha256, '') !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('accepted', false, 'reason', 'invalid');
  end if;

  insert into public.eva_finance_gateway_configs(empresa_id, provider_key, lifecycle_state,
                                                 external_calls_enabled)
  values (v_account.empresa_id, 'paglog', 'disabled', false)
  on conflict (empresa_id, provider_key) do nothing;
  select c.id into v_config_id from public.eva_finance_gateway_configs c
   where c.empresa_id = v_account.empresa_id and c.provider_key = 'paglog';

  insert into public.eva_finance_gateway_webhook_events(empresa_id, gateway_config_id, provider_event_id,
                                                        event_type, payload_sha256, processing_state, metadata)
  values (v_account.empresa_id, v_config_id, p_provider_event_id, p_event_type, p_payload_sha256, 'received',
          jsonb_build_object('billingAccountId', v_account.id, 'source', 'eva-paglog-webhook'))
  on conflict (empresa_id, gateway_config_id, provider_event_id) do nothing
  returning id into v_event_id;

  return jsonb_build_object('accepted', true, 'duplicate', v_event_id is null);
end;
$$;
revoke all on function public.eva_paglog_webhook_record(text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.eva_paglog_webhook_record(text, text, text, text, text) to service_role;

commit;
