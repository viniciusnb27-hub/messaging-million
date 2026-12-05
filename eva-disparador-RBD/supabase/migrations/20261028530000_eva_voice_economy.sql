-- Voz econômica (28/10): resposta em áudio sem gastar à toa.
--   * biblioteca de respostas prontas (private.eva_product_voice_response_library) com contador de uso;
--   * tetos por empresa: áudios novos por dia, 1 áudio novo a cada N mensagens por conversa, segundos
--     máximos e caracteres por dia; ao bater o teto a Eva responde em texto;
--   * registro diário de caracteres e de uso biblioteca x gerado;
--   * respostas novas que se repetem em N conversas viram biblioteca sozinhas (candidatos);
--   * RPCs de leitura/ajuste para o cartão ElevenLabs em Integrações (só o C-Level dono).
-- Nenhuma chamada externa aqui; a voz continua ligada só pela flag eva.voice_reply.
-- SECURITY DEFINER (justificativa): as funções leem e gravam tabelas de private (sem acesso do navegador); as do serviço
-- só rodam para o service_role e as do painel recusam (42501) quem não é o C-Level dono; search_path fixo.
-- dono: C-Level (dono da Eva) liga e desliga a resposta em voz pelo cartão ElevenLabs em Integrações.
begin;

alter table private.eva_product_voice_response_library
  add column if not exists origin text not null default 'curated'
    check (origin in ('curated', 'auto')),
  add column if not exists use_count bigint not null default 0,
  add column if not exists last_used_at timestamptz;

create table if not exists private.eva_voice_economy_settings (
  empresa_id uuid primary key,
  max_new_audios_per_day integer not null default 50
    check (max_new_audios_per_day between 0 and 1000),
  new_audio_every_n_messages integer not null default 3
    check (new_audio_every_n_messages between 1 and 50),
  max_seconds integer not null default 30 check (max_seconds between 5 and 60),
  max_chars_per_day integer not null default 20000 check (max_chars_per_day between 0 and 500000),
  promote_after integer not null default 5 check (promote_after between 2 and 100),
  match_threshold numeric(3, 2) not null default 0.80 check (match_threshold between 0.50 and 1.00),
  disabled_product_ids uuid[] not null default '{}',
  voice_chosen_at timestamptz,
  updated_by uuid,
  updated_at timestamptz not null default now()
);

create table if not exists private.eva_voice_reply_usage_daily (
  empresa_id uuid not null,
  day date not null,
  library_count integer not null default 0,
  generated_count integer not null default 0,
  text_fallback_count integer not null default 0,
  generated_chars integer not null default 0,
  library_chars integer not null default 0,
  primary key (empresa_id, day)
);

create table if not exists private.eva_voice_reply_conversation_state (
  conversation_id uuid primary key references public.conversations(id) on delete cascade,
  empresa_id uuid not null,
  replies_since_new_audio integer not null default 0,
  last_new_audio_at timestamptz
);

create table if not exists private.eva_voice_reply_candidates (
  text_sha256 text primary key check (text_sha256 ~ '^[0-9a-f]{64}$'),
  sample_text text not null check (char_length(sample_text) between 3 and 240),
  occurrences integer not null default 1,
  last_conversation_id uuid references public.conversations(id) on delete set null,
  library_id uuid,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now()
);

alter table private.eva_voice_economy_settings enable row level security;
alter table private.eva_voice_reply_usage_daily enable row level security;
alter table private.eva_voice_reply_conversation_state enable row level security;
alter table private.eva_voice_reply_candidates enable row level security;
revoke all on private.eva_voice_economy_settings from public, anon, authenticated;
revoke all on private.eva_voice_reply_usage_daily from public, anon, authenticated;
revoke all on private.eva_voice_reply_conversation_state from public, anon, authenticated;
revoke all on private.eva_voice_reply_candidates from public, anon, authenticated;

-- Dia de cobrança em horário de São Paulo.
create or replace function private.eva_voice_today()
returns date
language sql
stable
set search_path = pg_catalog
as $$ select (pg_catalog.now() at time zone 'America/Sao_Paulo')::date $$;
revoke all on function private.eva_voice_today() from public, anon, authenticated;

-- Configuração efetiva (padrões quando a empresa ainda não gravou nada).
create or replace function private.eva_voice_economy_effective(p_empresa_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select jsonb_build_object(
    'maxNewAudiosPerDay', coalesce(s.max_new_audios_per_day, 50),
    'newAudioEveryNMessages', coalesce(s.new_audio_every_n_messages, 3),
    'maxSeconds', coalesce(s.max_seconds, 30),
    'maxCharsPerDay', coalesce(s.max_chars_per_day, 20000),
    'promoteAfter', coalesce(s.promote_after, 5),
    'matchThreshold', coalesce(s.match_threshold, 0.80),
    'disabledProductIds', to_jsonb(coalesce(s.disabled_product_ids, '{}'::uuid[])),
    'voiceChosen', s.voice_chosen_at is not null
  )
  from (select 1) one
  left join private.eva_voice_economy_settings s on s.empresa_id = p_empresa_id;
$$;
revoke all on function private.eva_voice_economy_effective(uuid) from public, anon, authenticated;

-- ── Serviço (Edge process-message e script de geração) ────────────────────────────────────────

create or replace function public.eva_voice_economy_settings_read(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_voice text;
  v_model text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  select nullif(btrim(coalesce(o.config->>'voice_id', '')), ''),
         nullif(btrim(coalesce(o.config->>'model_id', '')), '') into v_voice, v_model
  from private.eva_feature_flag_overrides o
  where o.empresa_id = p_empresa_id and o.flag_key = 'eva.voice_reply';
  return private.eva_voice_economy_effective(p_empresa_id)
    || jsonb_build_object('voiceId', v_voice, 'modelId', v_model);
end;
$$;

create or replace function public.eva_voice_library_ready_list(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_disabled uuid[] := coalesce(
    (select s.disabled_product_ids from private.eva_voice_economy_settings s
      where s.empresa_id = p_empresa_id),
    '{}'::uuid[]
  );
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', item.id,
      'text', item.approved_text,
      'path', item.audio_object_path,
      'bytes', item.audio_byte_length,
      'audioSha256', item.audio_sha256
    ) order by item.intent_code)
    from (
      select * from private.eva_product_voice_response_library l
      where l.approval_status = 'approved'
        and l.voice_status = 'ready'
        and not (l.product_id = any (v_disabled))
      order by l.intent_code
      limit 300
    ) item
  ), '[]'::jsonb);
end;
$$;

-- Fila de geração: itens aprovados sem áudio (pendentes ou que falharam).
create or replace function public.eva_voice_library_render_queue(p_limit integer default 60)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', q.id, 'intent_code', q.intent_code, 'approved_text', q.approved_text,
      'content_sha256', q.content_sha256, 'product_code', q.product_code
    ) order by q.intent_code)
    from (
      select l.id, l.intent_code, l.approved_text, l.content_sha256, p.code as product_code
      from private.eva_product_voice_response_library l
      join public.eva_products p on p.id = l.product_id
      where l.approval_status = 'approved' and l.voice_status in ('pending', 'failed')
      order by l.intent_code
      limit greatest(1, least(coalesce(p_limit, 60), 200))
    ) q
  ), '[]'::jsonb);
end;
$$;

create or replace function public.eva_voice_library_item_audio(p_item_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return (select l.audio_object_path from private.eva_product_voice_response_library l
           where l.id = p_item_id and l.approval_status = 'approved' and l.voice_status = 'ready');
end;
$$;

-- Porta de economia: decide se um áudio NOVO pode ser gerado e conta a repetição da resposta.
create or replace function public.eva_voice_economy_gate(
  p_empresa_id uuid,
  p_conversation_id uuid,
  p_chars integer,
  p_text_sha256 text default null,
  p_candidate_text text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_cfg jsonb := private.eva_voice_economy_effective(p_empresa_id);
  v_day date := private.eva_voice_today();
  v_usage private.eva_voice_reply_usage_daily%rowtype;
  v_since integer;
  v_every integer := (v_cfg->>'newAudioEveryNMessages')::integer;
  v_max_chars integer := (v_cfg->>'maxSeconds')::integer * 14;
  v_occurrences integer := 0;
  v_library uuid;
  v_reason text := null;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;

  -- Conta a repetição (só texto genérico: sem número, link ou e-mail) por conversa distinta.
  if p_text_sha256 ~ '^[0-9a-f]{64}$' and p_candidate_text is not null
     and char_length(p_candidate_text) between 3 and 240
     and p_candidate_text !~ '[0-9@]' and p_candidate_text !~* 'https?://|www\.' then
    insert into private.eva_voice_reply_candidates(text_sha256, sample_text, last_conversation_id)
    values (p_text_sha256, p_candidate_text, p_conversation_id)
    on conflict (text_sha256) do update set
      occurrences = private.eva_voice_reply_candidates.occurrences
        + case when private.eva_voice_reply_candidates.last_conversation_id
                    is distinct from excluded.last_conversation_id then 1 else 0 end,
      last_conversation_id = excluded.last_conversation_id,
      last_seen_at = pg_catalog.now()
    returning occurrences, library_id into v_occurrences, v_library;
  end if;

  if coalesce(p_chars, 0) <= 0 or p_chars > v_max_chars then
    v_reason := 'seconds_cap';
  else
    select * into v_usage from private.eva_voice_reply_usage_daily
     where empresa_id = p_empresa_id and day = v_day;
    if coalesce(v_usage.generated_count, 0) >= (v_cfg->>'maxNewAudiosPerDay')::integer then
      v_reason := 'daily_cap';
    elsif coalesce(v_usage.generated_chars, 0) + p_chars > (v_cfg->>'maxCharsPerDay')::integer then
      v_reason := 'daily_chars_cap';
    else
      select replies_since_new_audio into v_since
        from private.eva_voice_reply_conversation_state
       where conversation_id = p_conversation_id;
      if v_since is not null and v_since < v_every - 1 then
        v_reason := 'conversation_cap';
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'allowed', v_reason is null,
    'reason', v_reason,
    'maxChars', v_max_chars,
    'promote', v_reason is null and v_library is null
      and v_occurrences >= (v_cfg->>'promoteAfter')::integer
  );
end;
$$;

-- Registra o desfecho de uma resposta (biblioteca, gerado ou texto) para custo e teto.
create or replace function public.eva_voice_economy_record(
  p_empresa_id uuid,
  p_conversation_id uuid,
  p_kind text,
  p_chars integer default 0,
  p_library_id uuid default null
) returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_day date := private.eva_voice_today();
  v_chars integer := greatest(coalesce(p_chars, 0), 0);
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_kind not in ('library', 'generated', 'text') then
    raise exception 'voice_economy_kind_invalid' using errcode = '22023';
  end if;

  insert into private.eva_voice_reply_usage_daily as u(
    empresa_id, day, library_count, generated_count, text_fallback_count, generated_chars, library_chars
  ) values (
    p_empresa_id, v_day,
    case when p_kind = 'library' then 1 else 0 end,
    case when p_kind = 'generated' then 1 else 0 end,
    case when p_kind = 'text' then 1 else 0 end,
    case when p_kind = 'generated' then v_chars else 0 end,
    case when p_kind = 'library' then v_chars else 0 end
  )
  on conflict (empresa_id, day) do update set
    library_count = u.library_count + excluded.library_count,
    generated_count = u.generated_count + excluded.generated_count,
    text_fallback_count = u.text_fallback_count + excluded.text_fallback_count,
    generated_chars = u.generated_chars + excluded.generated_chars,
    library_chars = u.library_chars + excluded.library_chars;

  if p_conversation_id is not null then
    insert into private.eva_voice_reply_conversation_state as c(
      conversation_id, empresa_id, replies_since_new_audio, last_new_audio_at
    ) values (
      p_conversation_id, p_empresa_id,
      case when p_kind = 'generated' then 0 else 1 end,
      case when p_kind = 'generated' then pg_catalog.now() else null end
    )
    on conflict (conversation_id) do update set
      replies_since_new_audio = case when p_kind = 'generated' then 0
        else least(c.replies_since_new_audio + 1, 1000) end,
      last_new_audio_at = case when p_kind = 'generated' then pg_catalog.now()
        else c.last_new_audio_at end;
  end if;

  if p_kind = 'library' and p_library_id is not null then
    update private.eva_product_voice_response_library
       set use_count = use_count + 1, last_used_at = pg_catalog.now()
     where id = p_library_id;
  end if;
  return true;
end;
$$;

-- Promove uma resposta recorrente para a biblioteca (áudio já gerado e guardado).
create or replace function public.eva_voice_library_promote_generated(
  p_text_sha256 text,
  p_text text,
  p_audio_object_path text,
  p_audio_sha256 text,
  p_audio_byte_length integer,
  p_voice_id text,
  p_voice_model text
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_product uuid;
  v_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if not exists (select 1 from private.eva_voice_reply_candidates
                  where text_sha256 = p_text_sha256 and library_id is null)
     or p_text ~ '[0-9@]' or p_text ~* 'https?://|www\.' then
    return null;
  end if;
  select id into v_product from public.eva_products where code = 'MOBIMEDICAL';
  if v_product is null then
    return null;
  end if;
  insert into private.eva_product_voice_response_library(
    product_id, intent_code, category, question, approved_text, source_version, content_sha256,
    voice_status, voice_id, voice_model, audio_object_path, audio_sha256, audio_byte_length,
    generated_at, origin
  ) values (
    v_product, 'auto_' || left(p_text_sha256, 16), 'Automática', 'Resposta recorrente',
    btrim(p_text), 'auto-voz-economica', p_text_sha256,
    'ready', p_voice_id, p_voice_model, p_audio_object_path, p_audio_sha256, p_audio_byte_length,
    pg_catalog.now(), 'auto'
  )
  on conflict (product_id, intent_code, source_version) do nothing
  returning id into v_id;
  if v_id is not null then
    update private.eva_voice_reply_candidates set library_id = v_id where text_sha256 = p_text_sha256;
  end if;
  return v_id;
end;
$$;

-- ── Painel (C-Level dono) ─────────────────────────────────────────────────────────────────────

create or replace function private.eva_voice_assert_owner()
returns void
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if auth.uid() is null or not private.eva_is_c_level_owner(auth.uid()) then
    raise exception 'voice_economy_owner_required' using errcode = '42501';
  end if;
end;
$$;
revoke all on function private.eva_voice_assert_owner() from public, anon, authenticated;

create or replace function public.eva_voice_economy_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_flag record;
  v_cfg jsonb := private.eva_voice_economy_effective(p_empresa_id);
  v_disabled uuid[] := coalesce(
    (select s.disabled_product_ids from private.eva_voice_economy_settings s
      where s.empresa_id = p_empresa_id), '{}'::uuid[]);
begin
  perform private.eva_voice_assert_owner();
  select coalesce(o.enabled, d.enabled) as enabled, coalesce(o.config, d.config) as config
    into v_flag
  from private.eva_feature_flag_defaults d
  left join private.eva_feature_flag_overrides o
    on o.flag_key = d.flag_key and o.empresa_id = p_empresa_id
  where d.flag_key = 'eva.voice_reply';
  return jsonb_build_object(
    'enabled', coalesce(v_flag.enabled, false),
    'voiceId', nullif(btrim(coalesce(v_flag.config->>'voice_id', '')), ''),
    'deviceCount', jsonb_array_length(coalesce(v_flag.config->'device_ids', '[]'::jsonb)),
    'settings', v_cfg,
    'products', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id, 'code', p.code, 'name', p.name,
        'enabled', not (p.id = any (v_disabled)),
        'total', t.total, 'ready', t.ready
      ) order by p.code)
      from public.eva_products p
      join (
        select product_id, count(*)::integer as total,
               (count(*) filter (where voice_status = 'ready'))::integer as ready
        from private.eva_product_voice_response_library
        where approval_status = 'approved'
        group by product_id
      ) t on t.product_id = p.id
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.eva_voice_cost_report(p_empresa_id uuid, p_days integer default 7)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_today date := private.eva_voice_today();
  v_days integer := greatest(1, least(coalesce(p_days, 7), 90));
begin
  perform private.eva_voice_assert_owner();
  return jsonb_build_object(
    'today', coalesce((
      select jsonb_build_object(
        'day', u.day, 'library', u.library_count, 'generated', u.generated_count,
        'text', u.text_fallback_count, 'generatedChars', u.generated_chars,
        'libraryChars', u.library_chars)
      from private.eva_voice_reply_usage_daily u
      where u.empresa_id = p_empresa_id and u.day = v_today
    ), jsonb_build_object('day', v_today, 'library', 0, 'generated', 0, 'text', 0,
                          'generatedChars', 0, 'libraryChars', 0)),
    'days', coalesce((
      select jsonb_agg(jsonb_build_object(
        'day', u.day, 'library', u.library_count, 'generated', u.generated_count,
        'text', u.text_fallback_count, 'generatedChars', u.generated_chars,
        'libraryChars', u.library_chars) order by u.day desc)
      from private.eva_voice_reply_usage_daily u
      where u.empresa_id = p_empresa_id and u.day > v_today - v_days
    ), '[]'::jsonb),
    'library', jsonb_build_object(
      'total', (select count(*) from private.eva_product_voice_response_library
                 where approval_status = 'approved'),
      'ready', (select count(*) from private.eva_product_voice_response_library
                 where approval_status = 'approved' and voice_status = 'ready'),
      'auto', (select count(*) from private.eva_product_voice_response_library
                where approval_status = 'approved' and origin = 'auto')
    )
  );
end;
$$;

create or replace function public.eva_voice_library_admin_list(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
begin
  perform private.eva_voice_assert_owner();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', l.id, 'intentCode', l.intent_code, 'category', l.category, 'question', l.question,
      'text', l.approved_text, 'voiceStatus', l.voice_status, 'origin', l.origin,
      'useCount', l.use_count, 'lastUsedAt', l.last_used_at,
      'productCode', p.code, 'productId', l.product_id
    ) order by l.origin, l.category, l.intent_code)
    from private.eva_product_voice_response_library l
    join public.eva_products p on p.id = l.product_id
    where l.approval_status = 'approved'
  ), '[]'::jsonb);
end;
$$;

-- Ajusta tetos, produtos e a voz. A voz só conta como escolhida quando vem do botão "usar esta voz".
create or replace function public.eva_voice_economy_configure(
  p_empresa_id uuid,
  p_reason text,
  p_enabled boolean default null,
  p_voice_id text default null,
  p_max_new_audios_per_day integer default null,
  p_new_audio_every_n_messages integer default null,
  p_max_seconds integer default null,
  p_max_chars_per_day integer default null,
  p_promote_after integer default null,
  p_disabled_product_ids uuid[] default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_cfg jsonb;
  v_current record;
  v_devices uuid[];
  v_voice text;
begin
  perform private.eva_voice_assert_owner();
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'voice_economy_reason_required' using errcode = '22023';
  end if;
  if p_voice_id is not null and p_voice_id !~ '^[A-Za-z0-9_-]{8,80}$' then
    raise exception 'voice_economy_voice_invalid' using errcode = '22023';
  end if;

  insert into private.eva_voice_economy_settings(empresa_id) values (p_empresa_id)
  on conflict (empresa_id) do nothing;
  update private.eva_voice_economy_settings set
    max_new_audios_per_day = coalesce(p_max_new_audios_per_day, max_new_audios_per_day),
    new_audio_every_n_messages = coalesce(p_new_audio_every_n_messages, new_audio_every_n_messages),
    max_seconds = coalesce(p_max_seconds, max_seconds),
    max_chars_per_day = coalesce(p_max_chars_per_day, max_chars_per_day),
    promote_after = coalesce(p_promote_after, promote_after),
    disabled_product_ids = coalesce(p_disabled_product_ids, disabled_product_ids),
    voice_chosen_at = case when p_voice_id is not null then pg_catalog.now() else voice_chosen_at end,
    updated_by = auth.uid(),
    updated_at = pg_catalog.now()
  where empresa_id = p_empresa_id;

  if p_enabled is not null or p_voice_id is not null then
    select coalesce(o.enabled, d.enabled) as enabled, coalesce(o.config, d.config) as config
      into v_current
    from private.eva_feature_flag_defaults d
    left join private.eva_feature_flag_overrides o
      on o.flag_key = d.flag_key and o.empresa_id = p_empresa_id
    where d.flag_key = 'eva.voice_reply';
    v_devices := coalesce(
      (select array_agg(value::uuid)
         from jsonb_array_elements_text(coalesce(v_current.config->'device_ids', '[]'::jsonb))),
      '{}'::uuid[]);
    v_voice := coalesce(p_voice_id, nullif(btrim(coalesce(v_current.config->>'voice_id', '')), ''));
    perform public.eva_voice_reply_configure(
      p_empresa_id,
      coalesce(p_enabled, coalesce(v_current.enabled, false)),
      v_devices,
      v_voice,
      'mirror_inbound',
      coalesce(v_current.config->>'model_id', 'eleven_flash_v2_5'),
      coalesce(v_current.config->>'output_format', 'opus_48000_64'),
      coalesce((v_current.config->>'max_text_chars')::integer, 600),
      p_reason
    );
  end if;
  return public.eva_voice_economy_overview(p_empresa_id);
end;
$$;

-- Tirar da biblioteca (aposenta, nunca apaga) ou pedir novo áudio do mesmo texto.
create or replace function public.eva_voice_library_item_action(
  p_item_id uuid,
  p_action text
) returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  perform private.eva_voice_assert_owner();
  if p_action = 'remove' then
    update private.eva_product_voice_response_library
       set approval_status = 'retired', voice_status = 'retired', updated_at = pg_catalog.now()
     where id = p_item_id and approval_status = 'approved';
  elsif p_action = 'regenerate' then
    update private.eva_product_voice_response_library
       set voice_status = 'pending', failure_code = null, updated_at = pg_catalog.now()
     where id = p_item_id and approval_status = 'approved' and voice_status in ('ready', 'failed');
  else
    raise exception 'voice_library_action_invalid' using errcode = '22023';
  end if;
  return found;
end;
$$;

revoke all on function public.eva_voice_economy_settings_read(uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_library_ready_list(uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_library_render_queue(integer) from public, anon, authenticated;
revoke all on function public.eva_voice_library_item_audio(uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_economy_gate(uuid, uuid, integer, text, text) from public, anon, authenticated;
revoke all on function public.eva_voice_economy_record(uuid, uuid, text, integer, uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_library_promote_generated(text, text, text, text, integer, text, text) from public, anon, authenticated;
grant execute on function public.eva_voice_economy_settings_read(uuid) to service_role;
grant execute on function public.eva_voice_library_ready_list(uuid) to service_role;
grant execute on function public.eva_voice_library_render_queue(integer) to service_role;
grant execute on function public.eva_voice_library_item_audio(uuid) to service_role;
grant execute on function public.eva_voice_economy_gate(uuid, uuid, integer, text, text) to service_role;
grant execute on function public.eva_voice_economy_record(uuid, uuid, text, integer, uuid) to service_role;
grant execute on function public.eva_voice_library_promote_generated(text, text, text, text, integer, text, text) to service_role;

revoke all on function public.eva_voice_economy_overview(uuid) from public, anon;
revoke all on function public.eva_voice_cost_report(uuid, integer) from public, anon;
revoke all on function public.eva_voice_library_admin_list(uuid) from public, anon;
revoke all on function public.eva_voice_economy_configure(uuid, text, boolean, text, integer, integer, integer, integer, integer, uuid[]) from public, anon;
revoke all on function public.eva_voice_library_item_action(uuid, text) from public, anon;
grant execute on function public.eva_voice_economy_overview(uuid) to authenticated;
grant execute on function public.eva_voice_cost_report(uuid, integer) to authenticated;
grant execute on function public.eva_voice_library_admin_list(uuid) to authenticated;
grant execute on function public.eva_voice_economy_configure(uuid, text, boolean, text, integer, integer, integer, integer, integer, uuid[]) to authenticated;
grant execute on function public.eva_voice_library_item_action(uuid, text) to authenticated;

notify pgrst, 'reload schema';

commit;
