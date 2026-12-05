-- Integrações → Anúncios (/integracoes/anuncios): uma tela para a Diretoria cuidar no dia a dia
-- do Meta Ads, do Google Ads, das Conversões (CAPI Meta e Google) e do WhatsApp oficial.
--
-- O que esta migration cria:
-- 1. private.eva_ads_integration_credentials: qual credencial de anúncio cada empresa colou na
--    tela. O valor fica só no Supabase Vault (vault.secrets, cifrado); aqui ficam o id do
--    segredo, a data e os 4 últimos caracteres. Nada volta para o navegador.
-- 2. private.eva_ads_integration_checks: o resultado do último "Testar conexão" por canal.
-- 3. RPCs da tela: status (gestor da empresa), salvar e remover credencial e ligar/desligar a
--    chave do canal (só Diretoria, com motivo, no eva_feature_flag_audit e no eva_event_ledger).
-- 4. RPCs da Edge (service_role): ler as credenciais salvas (as Edges caem para as env vars
--    atuais quando não há valor salvo) e gravar o resultado do teste.
--
-- Ligar a chave aqui preserva o config da flag (customer_id do Google, days_back...). A RPC
-- genérica eva_admin_set_feature_flag regrava o config só com as listas de permissão, o que
-- apagaria o customer_id do Google Ads; por isso o canal usa a sua própria, com a mesma
-- regra de acesso ('*' do dono) e o mesmo registro de auditoria.
--
-- Nenhuma flag nova, nenhuma flag ligada, nenhum provedor chamado.
-- dono: Diretoria (Ederson) liga e desliga as chaves dos canais pela tela, com motivo.
--
-- SECURITY DEFINER (justificativa): as tabelas novas e o Vault ficam fora do alcance do
-- navegador; as RPCs da tela conferem por dentro gestor da empresa (status) ou Diretoria
-- (dono C-Level ativo com '*' na empresa, a mesma regra do Meta Ads) e nunca devolvem o
-- valor do segredo. As RPCs da Edge exigem service_role. GRANT restrito em cada função.
begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('ADS_INTEGRATION_CONTROL', 'INTEGRATIONS',
        'Anúncios: credencial, chave do canal e teste de conexão pela Diretoria', 'HIGH')
on conflict (code) do nothing;

-- ── 1. Tabelas (private, sem grant) ─────────────────────────────────────────────────────────
create table private.eva_ads_integration_credentials (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  secret_name text not null check (secret_name ~ '^[A-Z][A-Z0-9_]{2,60}$'),
  channel text not null check (channel in ('meta_ads', 'google_ads', 'conversions', 'whatsapp_cloud')),
  vault_secret_id uuid not null,
  last4 text not null check (char_length(last4) between 1 and 4),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, secret_name)
);
alter table private.eva_ads_integration_credentials enable row level security;
revoke all on table private.eva_ads_integration_credentials from public, anon, authenticated;

create table private.eva_ads_integration_checks (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  channel text not null check (channel in ('meta_ads', 'google_ads', 'conversions', 'whatsapp_cloud')),
  ok boolean not null,
  state text not null check (state in ('verified', 'error', 'not_configured')),
  reason text not null check (reason ~ '^[a-z0-9_]{1,80}$'),
  sources jsonb not null default '{}'::jsonb check (jsonb_typeof(sources) = 'object'),
  checked_by uuid references auth.users(id) on delete set null,
  checked_at timestamptz not null default now(),
  primary key (empresa_id, channel)
);
alter table private.eva_ads_integration_checks enable row level security;
revoke all on table private.eva_ads_integration_checks from public, anon, authenticated;

-- ── 2. Catálogo (um lugar por regra) ────────────────────────────────────────────────────────
-- O que cada adaptador lê (providers/meta-ads.ts, google-ads.ts, ads-conversions.ts,
-- whatsappProvider.ts e o webhook). kind 'id' = identificador (validado por formato).
create function private.eva_ads_credential_catalog()
returns table (channel text, secret_name text, required boolean, kind text, sort_order integer)
language sql immutable set search_path = '' as $$
  values
    ('meta_ads', 'META_ADS_ACCESS_TOKEN', true, 'secret', 1),
    ('meta_ads', 'META_ADS_AD_ACCOUNT_ID', false, 'id', 2),
    ('meta_ads', 'META_ADS_APP_SECRET', false, 'secret', 3),
    ('google_ads', 'GOOGLE_ADS_DEVELOPER_TOKEN', true, 'secret', 1),
    ('google_ads', 'GOOGLE_ADS_CUSTOMER_ID', true, 'id', 2),
    ('google_ads', 'GOOGLE_ADS_CLIENT_ID', true, 'secret', 3),
    ('google_ads', 'GOOGLE_ADS_CLIENT_SECRET', true, 'secret', 4),
    ('google_ads', 'GOOGLE_ADS_REFRESH_TOKEN', true, 'secret', 5),
    ('google_ads', 'GOOGLE_ADS_LOGIN_CUSTOMER_ID', false, 'id', 6),
    ('conversions', 'META_CAPI_PIXEL_ID', true, 'id', 1),
    ('conversions', 'META_CAPI_ACCESS_TOKEN', true, 'secret', 2),
    ('conversions', 'META_CAPI_TEST_EVENT_CODE', false, 'secret', 3),
    ('conversions', 'GOOGLE_ADS_CONVERSION_ACTION_LEAD', false, 'id', 4),
    ('conversions', 'GOOGLE_ADS_CONVERSION_ACTION_REGISTRATION', false, 'id', 5),
    ('conversions', 'GOOGLE_ADS_CONVERSION_ACTION_TRIAL', false, 'id', 6),
    ('conversions', 'GOOGLE_ADS_CONVERSION_ACTION_PURCHASE', false, 'id', 7),
    ('whatsapp_cloud', 'WHATSAPP_CLOUD_ACCESS_TOKEN', true, 'secret', 1),
    ('whatsapp_cloud', 'WHATSAPP_CLOUD_APP_SECRET', true, 'secret', 2),
    ('whatsapp_cloud', 'WHATSAPP_CLOUD_VERIFY_TOKEN', true, 'secret', 3)
$$;
revoke all on function private.eva_ads_credential_catalog() from public, anon, authenticated, service_role;

-- Chaves que a tela liga e desliga ('spend' = importação de gasto do ROI, Meta e Google).
create function private.eva_ads_integration_flag_catalog()
returns table (channel text, flag_key text, sort_order integer)
language sql immutable set search_path = '' as $$
  values
    ('meta_ads', 'eva.meta_ads', 1),
    ('google_ads', 'eva.google_ads_sync', 1),
    ('google_ads', 'eva.google_ads_controls', 2),
    ('conversions', 'eva.ads_conversions', 1),
    ('whatsapp_cloud', 'eva.whatsapp_cloud', 1),
    ('spend', 'eva.ads_spend_import', 1)
$$;
revoke all on function private.eva_ads_integration_flag_catalog() from public, anon, authenticated, service_role;

create function private.eva_ads_integration_event(
  p_empresa_id uuid, p_event text, p_payload jsonb, p_actor uuid
) returns void language sql security definer set search_path = '' as $$
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
                                      reason_code, payload, actor_user_id)
  values (p_empresa_id, 'ads.integration', p_empresa_id, p_event, 'ADS_INTEGRATION_CONTROL',
          p_payload || jsonb_build_object('source', 'EVA_ADS_INTEGRATIONS'), p_actor);
$$;
revoke all on function private.eva_ads_integration_event(uuid, text, jsonb, uuid)
  from public, anon, authenticated, service_role;

create function private.eva_ads_integration_require_diretoria(p_empresa_id uuid)
returns uuid language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare v_user uuid := auth.uid();
begin
  if p_empresa_id is null or v_user is null
     or not coalesce(private.crm_can_manage_empresa(p_empresa_id), false)
     or not coalesce(private.eva_meta_ads_is_diretoria(p_empresa_id, v_user), false) then
    raise exception 'ads_integrations_diretoria_required' using errcode = '42501';
  end if;
  return v_user;
end $$;
revoke all on function private.eva_ads_integration_require_diretoria(uuid)
  from public, anon, authenticated, service_role;

create function private.eva_ads_integration_reason(p_reason text)
returns text language plpgsql immutable set search_path = '' as $$
declare v text := btrim(coalesce(p_reason, ''));
begin
  if char_length(v) < 5 or char_length(v) > 300 then
    raise exception 'ads_integrations_reason_required' using errcode = '22023';
  end if;
  return v;
end $$;
revoke all on function private.eva_ads_integration_reason(text) from public, anon, authenticated, service_role;

-- ── 3. Para a tela (authenticated) ──────────────────────────────────────────────────────────
-- Estado por canal: chaves, credenciais (sem valor), última sincronização, último erro e o
-- último teste. Gestor da empresa lê; os 4 últimos caracteres só aparecem para a Diretoria.
create function public.eva_ads_integrations_status(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare
  v_diretoria boolean;
  v_channels jsonb := '[]'::jsonb;
  v_channel text;
  v_sync timestamptz;
  v_error jsonb;
  v_check jsonb;
begin
  if p_empresa_id is null or not coalesce(private.crm_can_manage_empresa(p_empresa_id), false) then
    raise exception 'ads_integrations_forbidden' using errcode = '42501';
  end if;
  v_diretoria := coalesce(private.eva_meta_ads_is_diretoria(p_empresa_id, auth.uid()), false);

  foreach v_channel in array array['meta_ads', 'google_ads', 'conversions', 'whatsapp_cloud'] loop
    v_sync := case v_channel
      when 'meta_ads' then (select s.last_sync_at from public.eva_meta_ads_settings s
                             where s.empresa_id = p_empresa_id)
      when 'google_ads' then (select max(g.synced_at) from public.eva_google_ads_campaign_daily g
                               where g.empresa_id = p_empresa_id)
      when 'conversions' then (select max(j.finished_at) from private.eva_ads_conversion_jobs j
                                where j.empresa_id = p_empresa_id and j.status = 'SUCCEEDED')
      else (select max(t.synced_at) from private.eva_whatsapp_official_templates t
             where t.empresa_id = p_empresa_id)
    end;

    select to_jsonb(c) - 'empresa_id' - 'channel' - 'checked_by' into v_check
      from private.eva_ads_integration_checks c
     where c.empresa_id = p_empresa_id and c.channel = v_channel;

    -- Último erro: o mais recente entre o do canal e o do último teste.
    select jsonb_build_object('code', e.code, 'at', e.at) into v_error
      from (
        select a.error_code as code, coalesce(a.finished_at, a.requested_at) as at
          from public.eva_meta_ads_actions a
         where v_channel = 'meta_ads' and a.empresa_id = p_empresa_id
           and a.status = 'failed' and a.error_code is not null
        union all
        select r.error_code, coalesce(r.applied_at, r.decided_at, r.requested_at)
          from public.eva_google_ads_change_requests r
         where v_channel = 'google_ads' and r.empresa_id = p_empresa_id
           and r.status = 'failed' and r.error_code is not null
        union all
        select j.last_code, j.updated_at
          from private.eva_ads_conversion_jobs j
         where v_channel = 'conversions' and j.empresa_id = p_empresa_id
           and j.status in ('FAILED', 'PENDING') and j.attempts > 0 and j.last_code is not null
        union all
        select c.reason, c.checked_at
          from private.eva_ads_integration_checks c
         where c.empresa_id = p_empresa_id and c.channel = v_channel and not c.ok
      ) e
     order by e.at desc nulls last
     limit 1;

    v_channels := v_channels || jsonb_build_array(jsonb_build_object(
      'channel', v_channel,
      'flags', coalesce((
        select jsonb_agg(jsonb_build_object(
                 'key', f.flag_key,
                 'enabled', coalesce(o.enabled, d.enabled, false),
                 'updatedAt', o.updated_at) order by f.sort_order)
          from private.eva_ads_integration_flag_catalog() f
          left join private.eva_feature_flag_defaults d on d.flag_key = f.flag_key
          left join private.eva_feature_flag_overrides o
            on o.flag_key = f.flag_key and o.empresa_id = p_empresa_id
         where f.channel = v_channel), '[]'::jsonb),
      'credentials', coalesce((
        select jsonb_agg(jsonb_build_object(
                 'secretName', k.secret_name,
                 'required', k.required,
                 'kind', k.kind,
                 'configured', s.secret_name is not null,
                 'configuredAt', s.updated_at,
                 'last4', case when v_diretoria then s.last4 end) order by k.sort_order)
          from private.eva_ads_credential_catalog() k
          left join private.eva_ads_integration_credentials s
            on s.empresa_id = p_empresa_id and s.secret_name = k.secret_name
         where k.channel = v_channel), '[]'::jsonb),
      'lastSyncAt', v_sync,
      'lastError', v_error,
      'lastCheck', v_check));
    v_error := null;
    v_check := null;
  end loop;

  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'diretoria', v_diretoria,
    'generatedAt', now(),
    'channels', v_channels,
    'spendFlag', (
      select jsonb_build_object('key', d.flag_key, 'enabled', coalesce(o.enabled, d.enabled, false),
                                'updatedAt', o.updated_at)
        from private.eva_feature_flag_defaults d
        left join private.eva_feature_flag_overrides o
          on o.flag_key = d.flag_key and o.empresa_id = p_empresa_id
       where d.flag_key = 'eva.ads_spend_import'));
end $$;
revoke all on function public.eva_ads_integrations_status(uuid) from public, anon;
grant execute on function public.eva_ads_integrations_status(uuid) to authenticated;

-- Salva (ou troca) uma credencial no Vault. Devolve só a data e os 4 últimos caracteres.
create function public.eva_ads_credential_save(
  p_empresa_id uuid, p_secret_name text, p_value text, p_reason text
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare
  v_user uuid := private.eva_ads_integration_require_diretoria(p_empresa_id);
  v_reason text := private.eva_ads_integration_reason(p_reason);
  v_item record;
  v_value text := btrim(coalesce(p_value, ''));
  v_vault_name text;
  v_secret_id uuid;
  v_digits text;
  v_row private.eva_ads_integration_credentials;
begin
  select * into v_item from private.eva_ads_credential_catalog() k where k.secret_name = p_secret_name;
  if v_item.secret_name is null then
    raise exception 'ads_integrations_unknown_credential' using errcode = '22023';
  end if;
  if char_length(v_value) < 1 or char_length(v_value) > 4096 or v_value ~ '[[:cntrl:][:space:]]' then
    raise exception 'ads_integrations_credential_invalid' using errcode = '22023';
  end if;
  -- Identificadores: só dígitos (aceita "act_" no Meta e "123-456-7890" no Google).
  if v_item.kind = 'id' then
    v_digits := regexp_replace(regexp_replace(v_value, '^act_', ''), '-', '', 'g');
    if v_digits !~ '^[0-9]{1,30}$'
       or (p_secret_name in ('GOOGLE_ADS_CUSTOMER_ID', 'GOOGLE_ADS_LOGIN_CUSTOMER_ID')
           and v_digits !~ '^[0-9]{10}$') then
      raise exception 'ads_integrations_credential_invalid' using errcode = '22023';
    end if;
    v_value := v_digits;
  elsif char_length(v_value) < 8 and p_secret_name <> 'META_CAPI_TEST_EVENT_CODE' then
    raise exception 'ads_integrations_credential_invalid' using errcode = '22023';
  end if;

  v_vault_name := 'eva_ads/' || p_empresa_id::text || '/' || p_secret_name;
  select s.vault_secret_id into v_secret_id
    from private.eva_ads_integration_credentials s
   where s.empresa_id = p_empresa_id and s.secret_name = p_secret_name;
  if v_secret_id is null then
    select vs.id into v_secret_id from vault.secrets vs where vs.name = v_vault_name;
  end if;
  if v_secret_id is null then
    v_secret_id := vault.create_secret(v_value, v_vault_name, 'Eva: credencial de anúncios (' || p_secret_name || ')');
  else
    perform vault.update_secret(v_secret_id, v_value);
  end if;

  insert into private.eva_ads_integration_credentials(empresa_id, secret_name, channel,
         vault_secret_id, last4, updated_by, updated_at)
  values (p_empresa_id, p_secret_name, v_item.channel, v_secret_id, right(v_value, 4), v_user, now())
  on conflict (empresa_id, secret_name) do update
    set vault_secret_id = excluded.vault_secret_id, last4 = excluded.last4,
        updated_by = excluded.updated_by, updated_at = excluded.updated_at
  returning * into v_row;

  -- Os identificadores que a sincronização já lê de outro lugar seguem o mesmo valor.
  if p_secret_name = 'META_ADS_AD_ACCOUNT_ID' then
    insert into public.eva_meta_ads_settings(empresa_id, ad_account_ids, updated_by, updated_at)
    values (p_empresa_id, array['act_' || v_value], v_user, now())
    on conflict (empresa_id) do update
      set ad_account_ids = excluded.ad_account_ids, updated_by = v_user, updated_at = now();
  elsif p_secret_name in ('GOOGLE_ADS_CUSTOMER_ID', 'GOOGLE_ADS_LOGIN_CUSTOMER_ID') then
    insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config, updated_by, updated_at)
    select p_empresa_id, d.flag_key, d.enabled,
           jsonb_build_object(case p_secret_name when 'GOOGLE_ADS_CUSTOMER_ID' then 'customer_id'
                                                 else 'login_customer_id' end, v_value),
           v_user, now()
      from private.eva_feature_flag_defaults d where d.flag_key = 'eva.google_ads_sync'
    on conflict (empresa_id, flag_key) do update
      set config = coalesce(eva_feature_flag_overrides.config, '{}'::jsonb) || excluded.config,
          updated_by = v_user, updated_at = now();
  end if;

  perform private.eva_ads_integration_event(p_empresa_id, 'ads.integration.credential.saved',
    jsonb_build_object('channel', v_item.channel, 'secretName', p_secret_name, 'reason', v_reason), v_user);
  return jsonb_build_object('secretName', p_secret_name, 'configuredAt', v_row.updated_at, 'last4', v_row.last4);
end $$;
revoke all on function public.eva_ads_credential_save(uuid, text, text, text) from public, anon;
grant execute on function public.eva_ads_credential_save(uuid, text, text, text) to authenticated;

-- Apaga a credencial salva (o adaptador volta a usar a env var, se houver).
create function public.eva_ads_credential_remove(p_empresa_id uuid, p_secret_name text, p_reason text)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare
  v_user uuid := private.eva_ads_integration_require_diretoria(p_empresa_id);
  v_reason text := private.eva_ads_integration_reason(p_reason);
  v_row private.eva_ads_integration_credentials;
begin
  delete from private.eva_ads_integration_credentials s
   where s.empresa_id = p_empresa_id and s.secret_name = p_secret_name
  returning * into v_row;
  if v_row.secret_name is null then
    return jsonb_build_object('secretName', p_secret_name, 'removed', false);
  end if;
  delete from vault.secrets vs where vs.id = v_row.vault_secret_id;
  perform private.eva_ads_integration_event(p_empresa_id, 'ads.integration.credential.removed',
    jsonb_build_object('channel', v_row.channel, 'secretName', p_secret_name, 'reason', v_reason), v_user);
  return jsonb_build_object('secretName', p_secret_name, 'removed', true);
end $$;
revoke all on function public.eva_ads_credential_remove(uuid, text, text) from public, anon;
grant execute on function public.eva_ads_credential_remove(uuid, text, text) to authenticated;

-- Liga ou desliga a chave do canal. Mesma regra e mesma auditoria de eva_admin_set_feature_flag,
-- mas o config da flag (customer_id, days_back, limites) fica como estava.
create function public.eva_ads_integration_set_flag(
  p_empresa_id uuid, p_flag_key text, p_enabled boolean, p_reason text
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare
  v_user uuid := private.eva_ads_integration_require_diretoria(p_empresa_id);
  v_reason text := private.eva_ads_integration_reason(p_reason);
  v_channel text;
  v_previous jsonb;
  v_row private.eva_feature_flag_overrides;
begin
  select f.channel into v_channel from private.eva_ads_integration_flag_catalog() f
   where f.flag_key = p_flag_key;
  if v_channel is null or p_enabled is null
     or not exists (select 1 from private.eva_feature_flag_defaults d where d.flag_key = p_flag_key) then
    raise exception 'ads_integrations_unknown_flag' using errcode = '22023';
  end if;
  select to_jsonb(o) into v_previous from private.eva_feature_flag_overrides o
   where o.empresa_id = p_empresa_id and o.flag_key = p_flag_key;
  insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config, updated_by, updated_at)
  values (p_empresa_id, p_flag_key, p_enabled, '{}'::jsonb, v_user, now())
  on conflict (empresa_id, flag_key) do update
    set enabled = excluded.enabled, updated_by = excluded.updated_by, updated_at = now()
  returning * into v_row;
  insert into private.eva_feature_flag_audit(empresa_id, flag_key, previous_value, new_value,
                                             reason, actor_user_id, actor_role)
  values (p_empresa_id, p_flag_key, v_previous,
          jsonb_build_object('enabled', v_row.enabled, 'config', v_row.config),
          v_reason, v_user, coalesce(auth.role(), ''));
  perform private.eva_ads_integration_event(p_empresa_id, 'ads.integration.flag.changed',
    jsonb_build_object('channel', v_channel, 'flagKey', p_flag_key, 'enabled', p_enabled,
                       'previousEnabled', (v_previous->>'enabled')::boolean, 'reason', v_reason), v_user);
  return jsonb_build_object('key', p_flag_key, 'enabled', v_row.enabled, 'updatedAt', v_row.updated_at);
end $$;
revoke all on function public.eva_ads_integration_set_flag(uuid, text, boolean, text) from public, anon;
grant execute on function public.eva_ads_integration_set_flag(uuid, text, boolean, text) to authenticated;

-- ── 4. Para as Edges (service_role) ─────────────────────────────────────────────────────────
-- Valores salvos para os nomes pedidos. Com empresa: os dessa empresa. Sem empresa (webhook,
-- worker que atende todas): só o nome que uma única empresa salvou; ambíguo não volta.
create function public.eva_ads_credentials_runtime(p_empresa_id uuid, p_names text[])
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare v jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_names is null or cardinality(p_names) = 0 or cardinality(p_names) > 40 then
    return '{}'::jsonb;
  end if;
  select coalesce(jsonb_object_agg(x.secret_name, x.value), '{}'::jsonb) into v
    from (
      select s.secret_name, min(ds.decrypted_secret) as value
        from private.eva_ads_integration_credentials s
        join vault.decrypted_secrets ds on ds.id = s.vault_secret_id
       where s.secret_name = any(p_names)
         and (p_empresa_id is null or s.empresa_id = p_empresa_id)
       group by s.secret_name
      having p_empresa_id is not null or count(distinct s.empresa_id) = 1
    ) x
   where x.value is not null and x.value <> '';
  return v;
end $$;
revoke all on function public.eva_ads_credentials_runtime(uuid, text[]) from public, anon, authenticated;
grant execute on function public.eva_ads_credentials_runtime(uuid, text[]) to service_role;

-- Resultado do "Testar conexão" (códigos e origem de cada credencial, nunca o valor).
create function public.eva_ads_integration_check_record(
  p_empresa_id uuid, p_channel text, p_state text, p_reason text, p_sources jsonb, p_user_id uuid
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare
  v_sources jsonb;
  v_row private.eva_ads_integration_checks;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb) into v_sources
    from jsonb_each(coalesce(p_sources, '{}'::jsonb)) e
    join private.eva_ads_credential_catalog() k on k.secret_name = e.key and k.channel = p_channel
   where e.value in ('"vault"'::jsonb, '"env"'::jsonb, '"missing"'::jsonb);
  insert into private.eva_ads_integration_checks(empresa_id, channel, ok, state, reason, sources,
                                                 checked_by, checked_at)
  values (p_empresa_id, p_channel, p_state = 'verified', p_state, p_reason, v_sources, p_user_id, now())
  on conflict (empresa_id, channel) do update
    set ok = excluded.ok, state = excluded.state, reason = excluded.reason, sources = excluded.sources,
        checked_by = excluded.checked_by, checked_at = excluded.checked_at
  returning * into v_row;
  perform private.eva_ads_integration_event(p_empresa_id, 'ads.integration.check.finished',
    jsonb_build_object('channel', p_channel, 'ok', v_row.ok, 'state', v_row.state, 'code', v_row.reason),
    p_user_id);
  return jsonb_build_object('ok', v_row.ok, 'state', v_row.state, 'reason', v_row.reason,
                            'checkedAt', v_row.checked_at);
end $$;
revoke all on function public.eva_ads_integration_check_record(uuid, text, text, text, jsonb, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_ads_integration_check_record(uuid, text, text, text, jsonb, uuid)
  to service_role;

commit;
