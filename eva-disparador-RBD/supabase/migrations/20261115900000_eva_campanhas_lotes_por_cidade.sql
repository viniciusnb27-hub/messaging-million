-- Campanhas por estado/cidade/segmento com lotes de até 5.000 contatos (pedido do dono, 09/11/2026).
-- Cada lote é uma campanha em rascunho chamada "UF · Cidade · Segmento · Lote NN" (criada só com
-- dados por outra sessão). Esta migration só é aditiva e não envia nada:
--   1. blast_campaigns.lote_uf/lote_cidade/lote_segmento/lote_numero (opcionais; se vazias, a
--      leitura usa o nome da campanha no formato acima);
--   2. blast_lote_series: uma linha por empresa + UF + cidade + segmento, com play/pausa do dono;
--      B2B nasce bloqueado ("não disparar ainda") até o dono liberar;
--   3. eva_campanhas_lotes_overview (tela), eva_campanhas_lotes_control (play, pausa, liberar B2B);
--   4. eva_campanhas_lotes_advance: quando o lote em andamento termina, o próximo da mesma cidade e
--      segmento começa sozinho. Só mexe em série que o dono pôs em andamento, só com a flag ligada,
--      e usa as mesmas travas do disparo (chips, janela, opt-out) e a fila global;
--   5. "ofertado" (90 dias): com a flag ligada, marca no envio em vez de marcar na importação;
--   6. regras do dono (09/11): lotes seguintes são GERADOS ao fim do anterior (só o lote 01 existe antes);
--      Restaurante 60% e MEI 40% da capacidade diária (B2B fora; sobra vai para o outro); lote só envia por
--      chip do mesmo DDD da cidade; janela por segmento com vários intervalos (restaurante 08-11 e 14-18,
--      MEI 08-19, seg-sex, America/Sao_Paulo).
-- dono: coordenação / Diretoria liga e desliga eva.campanhas_lotes_sequencia (nasce OFF).
-- SECURITY DEFINER (justificativa): as funções abaixo leem e gravam blast_campaigns, blast_contacts,
-- blast_lote_series e private.eva_campaign_launches, que o chamador não escreve. Cada porta pública
-- confere quem chama (leitor com integrations.read, dono C-Level para play/pausa, service_role para a
-- sequência) e tem GRANT restrito; as privadas só são chamadas por elas.
begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.campanhas_lotes_sequencia',
  false,
  jsonb_build_object(
    'description', 'Lote seguinte da cidade/segmento começa sozinho; ofertado marcado no envio.',
    'release', 'eva_trem_campanhas_lotes_20261109'
  )
)
on conflict (flag_key) do nothing;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('CAMPAIGN_LOTE_CONTROL', 'INTEGRATIONS', 'Play, pausa e início de lote de campanha por cidade, pelo dono', 'HIGH')
on conflict (code) do nothing;

-- 1. Colunas do lote --------------------------------------------------------------------------
alter table public.blast_campaigns add column if not exists lote_uf text;
alter table public.blast_campaigns add column if not exists lote_cidade text;
alter table public.blast_campaigns add column if not exists lote_segmento text;
alter table public.blast_campaigns add column if not exists lote_numero integer;
alter table public.blast_campaigns drop constraint if exists blast_campaigns_lote_check;
alter table public.blast_campaigns add constraint blast_campaigns_lote_check check (
  (lote_segmento is null or lote_segmento in ('mei', 'b2b', 'restaurante'))
  and (lote_numero is null or lote_numero >= 1)
  and (lote_uf is null or lote_uf ~ '^[A-Z]{2}$')) not valid;
alter table public.blast_campaigns validate constraint blast_campaigns_lote_check;

alter table public.blast_contacts add column if not exists offered_marked_at timestamptz;

-- Lê UF, cidade, segmento e número do lote: colunas primeiro, senão o nome "UF · Cidade · Segmento · Lote NN".
create or replace function private.eva_lote_key(
  p_name text, p_uf text, p_cidade text, p_segmento text, p_numero integer
) returns table (uf text, cidade text, segmento text, numero integer)
language plpgsql immutable set search_path = pg_catalog as $$
declare
  m text[] := pg_catalog.regexp_match(coalesce(p_name, ''),
    '^\s*([A-Za-z]{2})\s*·\s*(.+?)\s*·\s*(MEI|Restaurante|B2B)\s*·\s*Lote\s+(\d+)\s*$', 'i');
begin
  uf := coalesce(p_uf, pg_catalog.upper(m[1]));
  cidade := coalesce(nullif(pg_catalog.btrim(p_cidade), ''), m[2]);
  segmento := coalesce(p_segmento, pg_catalog.lower(m[3]));
  numero := coalesce(p_numero, m[4]::integer);
  if uf is null or cidade is null or segmento is null or numero is null then
    return;
  end if;
  return next;
end $$;
revoke all on function private.eva_lote_key(text, text, text, text, integer) from public, anon, authenticated;

create or replace view private.eva_campanha_lotes as
  select c.id as campaign_id, c.empresa_id, c.name, c.status::text as status, c.pause_code,
         k.uf, k.cidade, k.segmento, k.numero
    from public.blast_campaigns c
   cross join lateral private.eva_lote_key(c.name, c.lote_uf, c.lote_cidade, c.lote_segmento, c.lote_numero) k
   where c.archived_at is null and coalesce(c.is_test, false) = false;
revoke all on private.eva_campanha_lotes from public, anon, authenticated;

-- 2. Série (cidade + segmento) -----------------------------------------------------------------
create table if not exists public.blast_lote_series (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  uf text not null check (uf ~ '^[A-Z]{2}$'),
  cidade text not null check (char_length(btrim(cidade)) > 0),
  segmento text not null check (segmento in ('mei', 'b2b', 'restaurante')),
  status text not null default 'idle' check (status in ('idle', 'running', 'paused', 'completed')),
  blocked boolean not null default false,
  unblocked_at timestamptz,
  unblocked_by uuid,
  started_at timestamptz,
  paused_at timestamptz,
  last_advance_at timestamptz,
  last_block text,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, uf, cidade, segmento)
);
alter table public.blast_lote_series enable row level security;
drop policy if exists blast_lote_series_tenant_select on public.blast_lote_series;
create policy blast_lote_series_tenant_select on public.blast_lote_series
  for select to authenticated
  using (empresa_id = any ((select private.crm_accessible_empresa_ids())::uuid[]));
revoke all on table public.blast_lote_series from public, anon, authenticated;
grant select on table public.blast_lote_series to authenticated;
grant all on table public.blast_lote_series to service_role;

-- Garante a linha da série; B2B nasce bloqueado.
create or replace function private.eva_lote_series_ensure(
  p_empresa_id uuid, p_uf text, p_cidade text, p_segmento text
) returns void language sql set search_path = pg_catalog, public as $$
  insert into public.blast_lote_series (empresa_id, uf, cidade, segmento, blocked)
  values (p_empresa_id, p_uf, p_cidade, p_segmento, p_segmento = 'b2b')
  on conflict do nothing;
$$;
revoke all on function private.eva_lote_series_ensure(uuid, text, text, text) from public, anon, authenticated;

-- Trava do portal do paciente, como em toda tabela pública com RLS.
drop policy if exists eva_patient_auth_lock on public.blast_lote_series;
create policy eva_patient_auth_lock on public.blast_lote_series
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

-- Códigos de pausa do sistema para lote (janela, proporção, chip do DDD).
alter table public.blast_campaigns drop constraint if exists blast_campaigns_pause_code_check;
alter table public.blast_campaigns add constraint blast_campaigns_pause_code_check
  check (pause_code is null or pause_code in ('no_healthy_device', 'delivery_unknown', 'authorization',
    'membership_revoked', 'manual', 'optout_spike', 'lote_janela', 'lote_proporcao', 'lote_ddd'));

-- 2b. Regras por segmento e DDD por cidade (dono, 09/11/2026) ------------------------------------
-- Restaurante 60% e MEI 40% da capacidade diária; B2B fora. Janelas com mais de um intervalo por dia.
create table if not exists public.blast_lote_segment_rules (
  segmento text primary key check (segmento in ('mei', 'restaurante')),
  weight integer not null check (weight between 1 and 100),
  windows jsonb not null check (jsonb_typeof(windows) = 'array' and jsonb_array_length(windows) >= 1),
  weekdays integer[] not null default '{1,2,3,4,5}',
  timezone text not null default 'America/Sao_Paulo'
);
insert into public.blast_lote_segment_rules (segmento, weight, windows) values
  ('restaurante', 60, '[{"start":"08:00","end":"11:00"},{"start":"14:00","end":"18:00"}]'::jsonb),
  ('mei', 40, '[{"start":"08:00","end":"19:00"}]'::jsonb)
on conflict (segmento) do nothing;

-- DDD local: o lote só envia por chip do mesmo DDD da cidade. Cidade sem linha aqui não envia.
create table if not exists public.blast_lote_cidade_ddd (
  uf text not null check (uf ~ '^[A-Z]{2}$'),
  cidade text not null,
  ddd text not null check (ddd ~ '^[0-9]{2}$'),
  primary key (uf, cidade)
);
-- As 40 cidades dos lotes (decisão do dono): as 35 do PR com 41, Joinville e Itapoá 47, Florianópolis 48,
-- Porto Alegre 51 e Rio Grande 53.
insert into public.blast_lote_cidade_ddd (uf, cidade, ddd) values
  ('PR', 'Adrianópolis', '41'),
  ('PR', 'Agudos do Sul', '41'),
  ('PR', 'Almirante Tamandaré', '41'),
  ('PR', 'Antonina', '41'),
  ('PR', 'Araucária', '41'),
  ('PR', 'Balsa Nova', '41'),
  ('PR', 'Bocaiúva do Sul', '41'),
  ('PR', 'Campina Grande do Sul', '41'),
  ('PR', 'Campo do Tenente', '41'),
  ('PR', 'Campo Largo', '41'),
  ('PR', 'Campo Magro', '41'),
  ('PR', 'Cerro Azul', '41'),
  ('PR', 'Colombo', '41'),
  ('PR', 'Contenda', '41'),
  ('PR', 'Curitiba', '41'),
  ('PR', 'Doutor Ulysses', '41'),
  ('PR', 'Fazenda Rio Grande', '41'),
  ('PR', 'Guaraqueçaba', '41'),
  ('PR', 'Guaratuba', '41'),
  ('PR', 'Itaperuçu', '41'),
  ('PR', 'Lapa', '41'),
  ('PR', 'Mandirituba', '41'),
  ('PR', 'Matinhos', '41'),
  ('PR', 'Morretes', '41'),
  ('PR', 'Paranaguá', '41'),
  ('PR', 'Piên', '41'),
  ('PR', 'Pinhais', '41'),
  ('PR', 'Piraquara', '41'),
  ('PR', 'Pontal do Paraná', '41'),
  ('PR', 'Quatro Barras', '41'),
  ('PR', 'Quitandinha', '41'),
  ('PR', 'Rio Branco do Sul', '41'),
  ('PR', 'São José dos Pinhais', '41'),
  ('PR', 'Tijucas do Sul', '41'),
  ('PR', 'Tunas do Paraná', '41'),
  ('SC', 'Joinville', '47'), ('SC', 'Itapoá', '47'), ('SC', 'Florianópolis', '48'),
  ('RS', 'Porto Alegre', '51'), ('RS', 'Rio Grande', '53')
on conflict (uf, cidade) do nothing;

-- Lote marcado pelo dono como "não disparar" (source_query.filters.meta.nao_disparar = true): nunca inicia
-- e a série não é liberada enquanto a marca existir. O dono tira a marca antes de liberar o segmento.
create or replace function private.eva_lote_nao_disparar(p_campaign_id uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public as $$
  select coalesce((select c.source_query -> 'filters' -> 'meta' ->> 'nao_disparar' = 'true'
                     from public.blast_campaigns c where c.id = p_campaign_id), false);
$$;
revoke all on function private.eva_lote_nao_disparar(uuid) from public, anon, authenticated;

alter table public.blast_lote_segment_rules enable row level security;
alter table public.blast_lote_cidade_ddd enable row level security;
drop policy if exists blast_lote_segment_rules_read on public.blast_lote_segment_rules;
create policy blast_lote_segment_rules_read on public.blast_lote_segment_rules
  for select to authenticated using (true);
drop policy if exists blast_lote_cidade_ddd_read on public.blast_lote_cidade_ddd;
create policy blast_lote_cidade_ddd_read on public.blast_lote_cidade_ddd
  for select to authenticated using (true);
drop policy if exists eva_patient_auth_lock on public.blast_lote_segment_rules;
create policy eva_patient_auth_lock on public.blast_lote_segment_rules
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
drop policy if exists eva_patient_auth_lock on public.blast_lote_cidade_ddd;
create policy eva_patient_auth_lock on public.blast_lote_cidade_ddd
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on table public.blast_lote_segment_rules, public.blast_lote_cidade_ddd
  from public, anon, authenticated;
grant select on table public.blast_lote_segment_rules, public.blast_lote_cidade_ddd to authenticated;
grant all on table public.blast_lote_segment_rules, public.blast_lote_cidade_ddd to service_role;

create or replace function private.eva_lote_cidade_ddd(p_uf text, p_cidade text)
returns text language sql stable set search_path = pg_catalog, public as $$
  select d.ddd from public.blast_lote_cidade_ddd d
   where d.uf = upper(p_uf) and lower(btrim(d.cidade)) = lower(btrim(p_cidade));
$$;
revoke all on function private.eva_lote_cidade_ddd(text, text) from public, anon, authenticated;

-- DDD do número do chip (com ou sem o 55 do país).
create or replace function private.eva_device_ddd(p_phone text)
returns text language sql immutable set search_path = pg_catalog as $$
  select case when x.d ~ '^55[0-9]{10,11}$' then substr(x.d, 3, 2)
              when x.d ~ '^[0-9]{10,11}$' then substr(x.d, 1, 2) end
    from (select regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g') as d) x;
$$;
revoke all on function private.eva_device_ddd(text) from public, anon, authenticated;

-- Dentro da janela do segmento? Aceita vários intervalos por dia; fecha p_margin_seconds antes do fim,
-- para o lote em andamento não passar do horário (o processador envia em lotes de até 20 s).
create or replace function private.eva_lote_window_open(
  p_segmento text, p_at timestamptz default now(), p_margin_seconds integer default 60
) returns boolean language plpgsql stable set search_path = pg_catalog, public as $$
declare
  r public.blast_lote_segment_rules;
  v_local timestamp;
  w jsonb;
begin
  select * into r from public.blast_lote_segment_rules where segmento = p_segmento;
  if not found then return false; end if;
  v_local := p_at at time zone r.timezone;
  if not (extract(isodow from v_local)::integer = any (r.weekdays)) then return false; end if;
  for w in select value from jsonb_array_elements(r.windows) loop
    if v_local::time >= (w ->> 'start')::time
       and v_local::time < (w ->> 'end')::time - make_interval(secs => p_margin_seconds) then
      return true;
    end if;
  end loop;
  return false;
end $$;
revoke all on function private.eva_lote_window_open(text, timestamptz, integer)
  from public, anon, authenticated;

-- Há chip conectado, da empresa e ligado ao agente da campanha, com este DDD?
create or replace function private.eva_lote_has_ddd_chip(p_campaign_id uuid, p_ddd text)
returns boolean language sql stable security definer set search_path = pg_catalog, public, private as $$
  select exists (
    select 1 from public.blast_campaigns c
      join public.agent_devices b on b.agent_id = c.agent_id and b.lifecycle = 'active'
      join public.devices d on d.id = b.device_id
     where c.id = p_campaign_id and d.status::text = 'connected'
       and (d.circuit_open_until is null or d.circuit_open_until <= now())
       and private.eva_device_ddd(d.phone_number) = p_ddd
       and exists (select 1 from public.device_empresa_assignments x
                    where x.device_id = d.id and x.empresa_id = c.empresa_id and x.released_at is null));
$$;
revoke all on function private.eva_lote_has_ddd_chip(uuid, text) from public, anon, authenticated;

-- Fatia do dia: o segmento já passou da sua parte (60/40) do que foi enviado hoje? Só conta segmento
-- ativo (série em andamento com contato pendente): sem contato num deles, a sobra vai para o outro.
-- Amostra mínima de 5 envios; segura só quando está ACIMA da fatia (> e não >=).
create or replace function private.eva_lote_share_blocked(p_empresa_id uuid, p_segmento text)
returns boolean language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  v_w integer;
  v_sum integer;
  v_mine integer;
  v_total integer;
  v_day_start timestamptz := (date_trunc('day', now() at time zone 'America/Sao_Paulo'))
    at time zone 'America/Sao_Paulo';
begin
  select coalesce(sum(r.weight), 0), max(case when a.segmento = p_segmento then r.weight end)
    into v_sum, v_w
    from (select distinct l.segmento from private.eva_campanha_lotes l
            join public.blast_lote_series s on s.empresa_id = l.empresa_id and s.uf = l.uf
             and s.cidade = l.cidade and s.segmento = l.segmento and s.status = 'running' and not s.blocked
           where l.empresa_id = p_empresa_id and l.segmento in ('mei', 'restaurante')
             and (l.status = 'running' or (l.status = 'paused'
                  and l.pause_code in ('lote_janela', 'lote_proporcao', 'lote_ddd')))
             and exists (select 1 from public.blast_contacts c
                          where c.campaign_id = l.campaign_id and c.status::text = 'pending')) a
    join public.blast_lote_segment_rules r on r.segmento = a.segmento;
  if v_w is null or v_sum = v_w then return false; end if;
  select (count(*) filter (where l.segmento = p_segmento))::integer, count(*)::integer
    into v_mine, v_total
    from public.blast_contacts c
    join private.eva_campanha_lotes l on l.campaign_id = c.campaign_id
   where l.empresa_id = p_empresa_id and l.segmento in ('mei', 'restaurante')
     and c.status::text in ('sent', 'replied') and c.sent_at >= v_day_start;
  return v_total >= 5 and v_mine::numeric / v_total > v_w::numeric / v_sum;
end $$;
revoke all on function private.eva_lote_share_blocked(uuid, text) from public, anon, authenticated;

-- Motivo que segura o lote agora (ou null): cidade sem DDD, falta chip do DDD, fora da janela, fatia.
create or replace function private.eva_lote_gate_reason(
  p_campaign_id uuid, p_empresa_id uuid, p_uf text, p_cidade text, p_segmento text
) returns text language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_ddd text := private.eva_lote_cidade_ddd(p_uf, p_cidade);
begin
  if v_ddd is null then return 'falta_ddd_cidade'; end if;
  if not private.eva_lote_has_ddd_chip(p_campaign_id, v_ddd) then return 'falta_chip_ddd_' || v_ddd; end if;
  if not private.eva_lote_window_open(p_segmento) then return 'fora_da_janela'; end if;
  if private.eva_lote_share_blocked(p_empresa_id, p_segmento) then return 'proporcao'; end if;
  return null;
end $$;
revoke all on function private.eva_lote_gate_reason(uuid, uuid, text, text, text)
  from public, anon, authenticated;

-- Chip de número com outro DDD não envia lote com regra de DDD (usada na reserva do chip).
create or replace function private.eva_lote_device_blocked(p_campaign_id uuid, p_device_id uuid)
returns boolean language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  k record;
  v_ddd text;
  v_phone text;
begin
  select l.empresa_id, l.uf, l.cidade, l.segmento into k
    from private.eva_campanha_lotes l where l.campaign_id = p_campaign_id;
  if k.empresa_id is null or not private.eva_chips_flag(k.empresa_id, 'eva.campanhas_lotes_sequencia') then
    return false;
  end if;
  v_ddd := private.eva_lote_cidade_ddd(k.uf, k.cidade);
  if v_ddd is null then return true; end if;
  select d.phone_number into v_phone from public.devices d where d.id = p_device_id;
  return private.eva_device_ddd(v_phone) is distinct from v_ddd;
end $$;
revoke all on function private.eva_lote_device_blocked(uuid, uuid) from public, anon, authenticated;

-- Reserva do chip (usada pela Edge e pelo worker): chip de outro DDD é negado como "não despachável"
-- e o processador sorteia o próximo chip.
do $patch$
declare
  v_def text := pg_get_functiondef(
    'public.eva_reserve_authorized_whatsapp_device_dispatch(uuid,uuid,uuid,uuid,text,uuid,uuid)'::regprocedure);
  v_new text;
begin
  v_new := replace(v_def,
    '    v := public.eva_reserve_authorized_whatsapp_dispatch(',
    E'    if private.eva_lote_device_blocked(c.id, p_device_id) then\n'
    || E'      return jsonb_build_object(''allowed'', false, ''reason'', ''device_not_dispatchable'');\n'
    || E'    end if;\n'
    || '    v := public.eva_reserve_authorized_whatsapp_dispatch(');
  if v_new = v_def then
    raise exception 'eva_campanhas_lotes: ponto de inserção da reserva do chip não encontrado';
  end if;
  execute v_new;
end $patch$;

-- 3. Início de um lote (mesmas travas do disparo) -------------------------------------------------
-- Devolve 'started', 'nothing_pending', 'status_<x>' ou 'blocked:<códigos>'. Não confere quem chama:
-- só as funções abaixo a usam, depois de checar o dono (play) ou a série em andamento (sequência).
create or replace function private.eva_lote_start(p_campaign_id uuid, p_actor uuid, p_reason text)
returns text language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_campaign public.blast_campaigns;
  v_state jsonb;
  v_blocking text[];
  v_pending integer;
  v_pace integer;
  v_limit integer;
  k record;
  v_reason text;
begin
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id for update;
  if v_campaign.id is null then return 'status_missing'; end if;
  if v_campaign.status::text not in ('pending', 'paused') then
    return 'status_' || v_campaign.status::text;
  end if;
  select count(*)::integer into v_pending from public.blast_contacts
   where campaign_id = p_campaign_id and status::text = 'pending';
  if v_pending = 0 then return 'nothing_pending'; end if;

  -- Regras do dono (flag): série liberada, DDD local, janela do segmento e fatia 60/40 valem também no
  -- início; o planejador não enfileira fora da janela. O B2B bloqueado nunca inicia.
  select l.uf, l.cidade, l.segmento into k from private.eva_campanha_lotes l where l.campaign_id = p_campaign_id;
  if k.uf is not null then
    if private.eva_lote_nao_disparar(p_campaign_id) then
      return 'blocked:nao_disparar';
    end if;
    if not private.eva_chips_flag(v_campaign.empresa_id, 'eva.campanhas_lotes_sequencia') then
      return 'blocked:flag_desligada';
    end if;
    if coalesce((select ls.blocked from public.blast_lote_series ls
        where ls.empresa_id = v_campaign.empresa_id and ls.uf = k.uf and ls.cidade = k.cidade
          and ls.segmento = k.segmento), false) then
      return 'blocked:segmento_bloqueado';
    end if;
    if k.segmento in ('mei', 'restaurante') then
      v_reason := private.eva_lote_gate_reason(p_campaign_id, v_campaign.empresa_id, k.uf, k.cidade, k.segmento);
      if v_reason is not null then return 'blocked:' || v_reason; end if;
    end if;
  end if;
  -- Só o início por série pode pôr lote em execução (ver blast_campaigns_lote_guard).
  perform set_config('eva.lote_series_start', 'on', true);

  v_state := private.eva_campaign_launch_state(p_campaign_id);
  select coalesce(array_agg(distinct c ->> 'code' order by c ->> 'code'), '{}') into v_blocking
    from jsonb_array_elements(v_state -> 'checks') c
   where c ->> 'level' = 'block'
     and not (c ->> 'code' = 'campaign_status_invalid' and v_campaign.status::text = 'paused');
  if cardinality(v_blocking) > 0 then
    return 'blocked:' || array_to_string(v_blocking, ',');
  end if;
  v_pace := (v_state ->> 'paceSeconds')::integer;
  v_limit := (v_state -> 'optOut' ->> 'limit')::integer;

  update public.blast_campaign_segments set status = 'running',
         started_at = coalesce(started_at, now()), paused_at = null, updated_by = p_actor
   where campaign_id = p_campaign_id and status in ('idle', 'paused');

  with ordered_contacts as (
    select contact.id, row_number() over (order by contact.next_attempt_at nulls first, contact.id) - 1 as position
      from public.blast_contacts contact
     where contact.campaign_id = p_campaign_id and contact.status::text = 'pending'
  ) update public.blast_contacts contact
       set next_attempt_at = greatest(now(), coalesce(v_campaign.scheduled_at, now()))
             + make_interval(secs => ordered_contacts.position::integer * v_pace),
           claimed_at = null, claim_token = null, error_message = null
      from ordered_contacts where contact.id = ordered_contacts.id;

  insert into private.eva_campaign_launches(campaign_id, empresa_id, actor_user_id, reason,
    pending_contacts, sending_chips, pace_seconds, optout_baseline, optout_limit, chips, checks)
  values (p_campaign_id, v_campaign.empresa_id, p_actor, left(btrim(p_reason), 240),
    v_pending, (v_state ->> 'sendingChips')::integer, v_pace,
    private.eva_campaign_optouts_since(p_campaign_id, null), v_limit,
    coalesce((select jsonb_agg(jsonb_build_object('deviceId', c -> 'deviceId', 'name', c -> 'name',
        'replyScope', c -> 'replyScope'))
      from jsonb_array_elements(v_state -> 'chips') c where (c ->> 'sends')::boolean), '[]'::jsonb),
    v_state -> 'checks');

  update public.blast_campaigns
     set status = 'running', started_at = coalesce(started_at, now()), completed_at = null,
         error_message = null, pause_code = null,
         estimated_duration_seconds = greatest(v_pending - 1, 0) * v_pace
   where id = p_campaign_id;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (v_campaign.empresa_id, 'blast_campaign', p_campaign_id, 'CAMPAIGN_LOTE_STARTED',
    'CAMPAIGN_LOTE_CONTROL', jsonb_build_object('pendingContacts', v_pending, 'paceSeconds', v_pace,
      'reason', left(btrim(p_reason), 240), 'providerNetworkAttempted', false), p_actor);
  return 'started';
end $$;
revoke all on function private.eva_lote_start(uuid, uuid, text) from public, anon, authenticated, service_role;

-- 4. Leitura da tela ---------------------------------------------------------------------------
-- cidades: DDD da cidade e se há chip conectado com esse DDD (a tela avisa "falta chip DDD XX").
-- fillPending: lote gerado que ainda espera os contatos do Cofre.
create or replace function public.eva_campanhas_lotes_overview(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  v_user uuid := auth.uid();
  v_can boolean;
begin
  if v_user is null or p_empresa_id is null
     or not coalesce(private.eva_has_capability(p_empresa_id, 'integrations.read', v_user), false) then
    raise exception 'campanhas_lotes_access_denied' using errcode = '42501';
  end if;
  v_can := coalesce(private.eva_profile_is_active(v_user), false)
    and coalesce(private.eva_is_c_level_owner(v_user), false)
    and coalesce('*' = any(private.eva_effective_capabilities(p_empresa_id, v_user)), false);
  return jsonb_build_object(
    'sequenceEnabled', private.eva_chips_flag(p_empresa_id, 'eva.campanhas_lotes_sequencia'),
    'canControl', v_can,
    'series', coalesce((select jsonb_agg(jsonb_build_object('uf', s.uf, 'cidade', s.cidade,
        'segmento', s.segmento, 'status', s.status, 'blocked', s.blocked, 'lastBlock', s.last_block)
        order by s.uf, s.cidade, s.segmento)
      from public.blast_lote_series s where s.empresa_id = p_empresa_id), '[]'::jsonb),
    'cidades', coalesce((select jsonb_agg(jsonb_build_object('uf', c.uf, 'cidade', c.cidade,
        'ddd', c.ddd, 'chipOk', c.ddd is not null and exists (
          select 1 from private.eva_campanha_lotes l
           where l.empresa_id = p_empresa_id and l.uf = c.uf and l.cidade = c.cidade
             and private.eva_lote_has_ddd_chip(l.campaign_id, c.ddd)))
        order by c.uf, c.cidade)
      from (select distinct l.uf, l.cidade, private.eva_lote_cidade_ddd(l.uf, l.cidade) as ddd
              from private.eva_campanha_lotes l where l.empresa_id = p_empresa_id) c), '[]'::jsonb),
    'lotes', coalesce((select jsonb_agg(jsonb_build_object('id', l.campaign_id, 'uf', l.uf,
        'cidade', l.cidade, 'segmento', l.segmento, 'numero', l.numero, 'name', l.name,
        'status', l.status, 'total', n.total, 'pending', n.pending, 'sent', n.sent,
        'replied', n.replied, 'failed', n.failed,
        'fillPending', l.status = 'pending' and n.total = 0 and l.numero > 1,
        'unmarked', n.unmarked,
        'optouts', case when l.status = 'pending' then 0
                        else private.eva_campaign_optouts_since(l.campaign_id, null) end)
        order by l.uf, l.cidade, l.segmento, l.numero)
      from private.eva_campanha_lotes l
      cross join lateral (
        select count(*)::integer as total,
               (count(*) filter (where c.status::text in ('pending', 'processing')))::integer as pending,
               (count(*) filter (where c.status::text in ('sent', 'replied')))::integer as sent,
               (count(*) filter (where c.status::text = 'replied'))::integer as replied,
               (count(*) filter (where c.status::text = 'error'))::integer as failed,
               (count(*) filter (where c.status::text in ('sent', 'replied')
                                   and c.offered_marked_at is null))::integer as unmarked
          from public.blast_contacts c where c.campaign_id = l.campaign_id) n
     where l.empresa_id = p_empresa_id), '[]'::jsonb));
end $$;
revoke all on function public.eva_campanhas_lotes_overview(uuid) from public, anon;
grant execute on function public.eva_campanhas_lotes_overview(uuid) to authenticated;

-- 5. Play, pausa e liberar B2B (só dono C-Level) ---------------------------------------------
create or replace function public.eva_campanhas_lotes_control(
  p_empresa_id uuid, p_uf text, p_cidade text, p_segmento text, p_action text
) returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_actor uuid;
  v_series public.blast_lote_series;
  v_lote record;
  v_result text;
  v_paused integer := 0;
  v_deferred boolean := false;
begin
  if p_segmento is null or p_segmento not in ('mei', 'b2b', 'restaurante')
     or p_action is null or p_action not in ('start', 'pause', 'unblock')
     or p_uf is null or p_uf !~ '^[A-Z]{2}$' or nullif(btrim(coalesce(p_cidade, '')), '') is null then
    raise exception 'campanhas_lotes_invalid_request' using errcode = '22023';
  end if;
  v_actor := private.eva_whatsapp_scope_admin_actor(p_empresa_id);
  perform private.eva_lote_series_ensure(p_empresa_id, p_uf, p_cidade, p_segmento);
  select * into v_series from public.blast_lote_series
   where empresa_id = p_empresa_id and uf = p_uf and cidade = p_cidade and segmento = p_segmento for update;

  if p_action = 'unblock' then
    if exists (select 1 from private.eva_campanha_lotes l
                where l.empresa_id = p_empresa_id and l.uf = p_uf and l.cidade = p_cidade
                  and l.segmento = p_segmento and private.eva_lote_nao_disparar(l.campaign_id)) then
      raise exception 'campanhas_lotes_nao_disparar' using errcode = '55000';
    end if;
    update public.blast_lote_series set blocked = false, unblocked_at = now(), unblocked_by = v_actor,
           updated_at = now(), updated_by = v_actor
     where empresa_id = p_empresa_id and uf = p_uf and cidade = p_cidade and segmento = p_segmento;
  elsif p_action = 'start' then
    if not private.eva_chips_flag(p_empresa_id, 'eva.campanhas_lotes_sequencia') then
      raise exception 'campanhas_lotes_flag_desligada' using errcode = '55000';
    end if;
    if v_series.blocked then
      raise exception 'campanhas_lotes_segmento_bloqueado' using errcode = '55000';
    end if;
    if v_series.status = 'running' and exists (
         select 1 from private.eva_campanha_lotes l
          where l.empresa_id = p_empresa_id and l.uf = p_uf and l.cidade = p_cidade
            and l.segmento = p_segmento and l.status = 'running') then
      return jsonb_build_object('status', 'running', 'replayed', true);
    end if;
    -- Lote atual: o pausado (retomar) ou o menor número ainda em rascunho.
    select l.campaign_id, l.status into v_lote
      from private.eva_campanha_lotes l
     where l.empresa_id = p_empresa_id and l.uf = p_uf and l.cidade = p_cidade
       and l.segmento = p_segmento and l.status in ('paused', 'pending')
     order by (l.status = 'paused') desc, l.numero limit 1;
    if v_lote.campaign_id is null then
      raise exception 'campanhas_lotes_sem_lote' using errcode = 'P0002';
    end if;
    v_result := private.eva_lote_start(v_lote.campaign_id, v_actor,
      'Play da série ' || p_uf || ' ' || p_cidade || ' ' || p_segmento);
    -- Fora da janela do segmento ou acima da fatia do dia: o play fica registrado e o lote em
    -- rascunho começa sozinho quando a regra liberar (a sequência confere de novo antes de iniciar).
    if v_result in ('blocked:fora_da_janela', 'blocked:proporcao') and v_lote.status = 'pending' then
      v_deferred := true;
    elsif v_result <> 'started' then
      raise exception 'campaign_launch_blocked:%', v_result using errcode = '55000';
    end if;
    update public.blast_lote_series set status = 'running', started_at = coalesce(started_at, now()),
           paused_at = null, last_block = case when v_deferred then substr(v_result, 9) end,
           updated_at = now(), updated_by = v_actor
     where empresa_id = p_empresa_id and uf = p_uf and cidade = p_cidade and segmento = p_segmento;
  else
    -- Pausa a série e o lote em andamento: o próximo lote não começa.
    update public.blast_lote_series set status = 'paused', paused_at = now(),
           updated_at = now(), updated_by = v_actor
     where empresa_id = p_empresa_id and uf = p_uf and cidade = p_cidade and segmento = p_segmento
       and status in ('running', 'idle');
    update public.blast_campaigns set status = 'paused', pause_code = 'manual'
     where id in (select l.campaign_id from private.eva_campanha_lotes l
                   where l.empresa_id = p_empresa_id and l.uf = p_uf and l.cidade = p_cidade
                     and l.segmento = p_segmento and l.status = 'running');
    get diagnostics v_paused = row_count;
    update public.blast_campaign_segments set status = 'paused', paused_at = now(), updated_by = v_actor
     where status = 'running' and campaign_id in (
       select l.campaign_id from private.eva_campanha_lotes l
        where l.empresa_id = p_empresa_id and l.uf = p_uf and l.cidade = p_cidade
          and l.segmento = p_segmento);
  end if;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'blast_lote_series', p_empresa_id, 'CAMPAIGN_LOTE_' || upper(p_action),
    'CAMPAIGN_LOTE_CONTROL', jsonb_build_object('uf', p_uf, 'cidade', p_cidade, 'segmento', p_segmento,
      'pausedLotes', v_paused, 'deferred', v_deferred, 'providerNetworkAttempted', false), v_actor);
  return jsonb_build_object('status', (select s.status from public.blast_lote_series s
    where s.empresa_id = p_empresa_id and s.uf = p_uf and s.cidade = p_cidade and s.segmento = p_segmento),
    'replayed', false, 'deferred', v_deferred);
end $$;
revoke all on function public.eva_campanhas_lotes_control(uuid, text, text, text, text) from public, anon;
grant execute on function public.eva_campanhas_lotes_control(uuid, text, text, text, text) to authenticated;

-- 6. Sequência: o lote seguinte é GERADO quando o atual termina ----------------------------------
-- Só toca série que o dono pôs em "running" (play) e que não está bloqueada, só com a flag ligada
-- para a empresa. Dois passos por ciclo:
--   a) regras do dono: lote em andamento pausa (código lote_*) fora da janela do segmento, sem chip do
--      DDD da cidade ou acima da fatia 60/40 do dia, e volta sozinho quando a regra libera;
--   b) sequência: com todos os lotes concluídos, cria o lote N+1 (vazio, copiando o anterior) e o inicia
--      quando houver contatos. Os contatos são buscados no Cofre pela tela (melhores ainda não
--      ofertados); lote vazio espera ("aguardando_contatos"). Lote pausado ou com erro segura a série.
-- Não ignora nenhuma trava do disparo: se o início for barrado, registra o motivo em last_block.

-- A sequência age em nome de quem deu o play: ele precisa continuar sendo o dono C-Level ativo.
create or replace function private.eva_lote_actor_valid(p_empresa_id uuid, p_user_id uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public, private as $$
  select p_user_id is not null
    and coalesce(private.eva_profile_is_active(p_user_id), false)
    and coalesce(private.eva_is_c_level_owner(p_user_id), false)
    and coalesce('*' = any(private.eva_effective_capabilities(p_empresa_id, p_user_id)), false);
$$;
revoke all on function private.eva_lote_actor_valid(uuid, uuid) from public, anon, authenticated;

-- Dono inválido: pausa a série e o lote em andamento (pausa de autorização, não retoma sozinha).
create or replace function private.eva_lote_pause_invalid(s public.blast_lote_series)
returns void language plpgsql security definer set search_path = pg_catalog, public, private as $$
begin
  update public.blast_lote_series set status = 'paused', paused_at = now(), last_block = 'dono_invalido',
         updated_at = now()
   where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento;
  update public.blast_campaigns set status = 'paused', pause_code = 'authorization'
   where status::text = 'running' and id in (
     select l.campaign_id from private.eva_campanha_lotes l
      where l.empresa_id = s.empresa_id and l.uf = s.uf and l.cidade = s.cidade and l.segmento = s.segmento);
end $$;
revoke all on function private.eva_lote_pause_invalid(public.blast_lote_series) from public, anon, authenticated;

-- Retoma lote pausado pelo sistema. p_restagger refaz a agenda (janela, chip); proporção só liga.
create or replace function private.eva_lote_resume(p_campaign_id uuid, p_restagger boolean)
returns void language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_pace integer;
begin
  perform set_config('eva.lote_series_start', 'on', true);
  if p_restagger then
    v_pace := greatest(coalesce((private.eva_campaign_launch_state(p_campaign_id) ->> 'paceSeconds')::integer, 90), 5);
    with ordered_contacts as (
      select contact.id, row_number() over (order by contact.next_attempt_at nulls first, contact.id) - 1 as position
        from public.blast_contacts contact
       where contact.campaign_id = p_campaign_id and contact.status::text = 'pending'
    ) update public.blast_contacts contact
         set next_attempt_at = now() + make_interval(secs => ordered_contacts.position::integer * v_pace),
             claimed_at = null, claim_token = null
        from ordered_contacts where contact.id = ordered_contacts.id;
  end if;
  update public.blast_campaigns set status = 'running', pause_code = null, error_message = null
   where id = p_campaign_id and status::text = 'paused'
     and pause_code in ('lote_janela', 'lote_proporcao', 'lote_ddd')
     and not private.eva_lote_nao_disparar(id);
end $$;
revoke all on function private.eva_lote_resume(uuid, boolean) from public, anon, authenticated, service_role;

create or replace function private.eva_campanhas_lotes_advance(p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  s public.blast_lote_series;
  v_lot record;
  v_tpl uuid;
  v_next uuid;
  v_reason text;
  v_code text;
  v_result text;
  v_started integer := 0;
  v_blocked integer := 0;
  v_done integer := 0;
  v_paused integer := 0;
  v_resumed integer := 0;
  v_generated integer := 0;
  v_invalid integer := 0;
begin
  -- a) Regras do dono sobre o lote em andamento.
  for s in
    select * from public.blast_lote_series
     where status = 'running' and not blocked and segmento in ('mei', 'restaurante')
     order by updated_at limit greatest(1, least(coalesce(p_limit, 50), 200)) for update skip locked
  loop
    continue when not private.eva_chips_flag(s.empresa_id, 'eva.campanhas_lotes_sequencia');
    if not private.eva_lote_actor_valid(s.empresa_id, s.updated_by) then
      perform private.eva_lote_pause_invalid(s);
      v_invalid := v_invalid + 1;
      continue;
    end if;
    select l.campaign_id, l.status, l.pause_code into v_lot
      from private.eva_campanha_lotes l
     where l.empresa_id = s.empresa_id and l.uf = s.uf and l.cidade = s.cidade and l.segmento = s.segmento
       and (l.status = 'running' or (l.status = 'paused'
            and l.pause_code in ('lote_janela', 'lote_proporcao', 'lote_ddd')))
     order by l.numero limit 1;
    continue when v_lot.campaign_id is null;
    v_reason := private.eva_lote_gate_reason(v_lot.campaign_id, s.empresa_id, s.uf, s.cidade, s.segmento);
    if v_reason is not null then
      if v_lot.status = 'running' then
        v_code := case when v_reason = 'fora_da_janela' then 'lote_janela'
                       when v_reason = 'proporcao' then 'lote_proporcao' else 'lote_ddd' end;
        update public.blast_campaigns set status = 'paused', pause_code = v_code
         where id = v_lot.campaign_id and status::text = 'running';
        v_paused := v_paused + 1;
      end if;
      update public.blast_lote_series set last_block = v_reason, updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento
         and last_block is distinct from v_reason;
    else
      if v_lot.status = 'paused' then
        perform private.eva_lote_resume(v_lot.campaign_id, v_lot.pause_code <> 'lote_proporcao');
        v_resumed := v_resumed + 1;
      end if;
      update public.blast_lote_series set last_block = null, updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento
         and last_block is not null and last_block <> 'aguardando_contatos';
    end if;
  end loop;

  -- b) Sequência de lotes.
  for s in
    select * from public.blast_lote_series
     where status = 'running' and not blocked
     order by updated_at limit greatest(1, least(coalesce(p_limit, 50), 200)) for update skip locked
  loop
    continue when not private.eva_chips_flag(s.empresa_id, 'eva.campanhas_lotes_sequencia');
    if not private.eva_lote_actor_valid(s.empresa_id, s.updated_by) then
      perform private.eva_lote_pause_invalid(s);
      v_invalid := v_invalid + 1;
      continue;
    end if;
    -- Lote ainda em andamento, pausado ou com erro: não avança.
    continue when exists (
      select 1 from private.eva_campanha_lotes l
       where l.empresa_id = s.empresa_id and l.uf = s.uf and l.cidade = s.cidade
         and l.segmento = s.segmento and l.status not in ('pending', 'completed'));
    select l.campaign_id into v_next from private.eva_campanha_lotes l
     where l.empresa_id = s.empresa_id and l.uf = s.uf and l.cidade = s.cidade
       and l.segmento = s.segmento and l.status = 'pending'
     order by l.numero limit 1;
    if v_next is null then
      -- Todos concluídos: gera o lote N+1 a partir do último (mesmo agente, chips e travas).
      select l.campaign_id into v_tpl from private.eva_campanha_lotes l
       where l.empresa_id = s.empresa_id and l.uf = s.uf and l.cidade = s.cidade
         and l.segmento = s.segmento
       order by l.numero desc limit 1;
      continue when v_tpl is null;
      insert into public.blast_campaigns (user_id, empresa_id, agent_id, device_id, name, status, channel,
        interval_seconds, batch_size, approval_status, approved_at, approved_by, product_key,
        offered_product, send_window_start, send_window_end, send_weekdays, send_timezone,
        warmup_enabled, warmup_mode, warmup_maturation_hours, warmup_daily_cap,
        warmup_min_interval_seconds, warmup_max_interval_seconds, dispatch_lane, queue_kernel_enabled,
        lgpd_legal_basis, lgpd_contact_origin_note, lgpd_declared_at, lgpd_declared_by,
        lote_uf, lote_cidade, lote_segmento, lote_numero)
      select t.user_id, t.empresa_id, t.agent_id, t.device_id,
             s.uf || ' · ' || s.cidade || ' · ' || case s.segmento when 'mei' then 'MEI'
               when 'b2b' then 'B2B' else 'Restaurante' end || ' · Lote '
               || lpad((k.numero + 1)::text, 2, '0'),
             'pending', t.channel, t.interval_seconds, t.batch_size, t.approval_status, t.approved_at,
             t.approved_by, t.product_key, t.offered_product, t.send_window_start, t.send_window_end,
             t.send_weekdays, t.send_timezone, t.warmup_enabled, t.warmup_mode,
             t.warmup_maturation_hours, t.warmup_daily_cap, t.warmup_min_interval_seconds,
             t.warmup_max_interval_seconds, t.dispatch_lane, t.queue_kernel_enabled,
             t.lgpd_legal_basis, t.lgpd_contact_origin_note, t.lgpd_declared_at, t.lgpd_declared_by,
             s.uf, s.cidade, s.segmento, k.numero + 1
        from public.blast_campaigns t
        join private.eva_campanha_lotes k on k.campaign_id = t.id
       where t.id = v_tpl
      returning id into v_next;
      v_generated := v_generated + 1;
    end if;
    v_result := private.eva_lote_start(v_next, s.updated_by,
      'Sequência: próximo lote de ' || s.uf || ' ' || s.cidade || ' ' || s.segmento);
    if v_result = 'started' then
      update public.blast_lote_series set last_advance_at = now(), last_block = null, updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento;
      v_started := v_started + 1;
    elsif v_result = 'nothing_pending' then
      -- Lote gerado e ainda sem contatos: espera a busca no Cofre (tela da Diretoria aberta).
      update public.blast_lote_series set last_block = 'aguardando_contatos', updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento
         and last_block is distinct from 'aguardando_contatos';
    else
      update public.blast_lote_series set last_block = left(regexp_replace(v_result, '^blocked:', ''), 120), updated_at = now()
       where empresa_id = s.empresa_id and uf = s.uf and cidade = s.cidade and segmento = s.segmento;
      v_blocked := v_blocked + 1;
    end if;
  end loop;
  return jsonb_build_object('started', v_started, 'blocked', v_blocked, 'completedSeries', v_done,
    'paused', v_paused, 'resumed', v_resumed, 'generated', v_generated, 'invalidOwner', v_invalid);
end $$;
revoke all on function private.eva_campanhas_lotes_advance(integer) from public, anon, authenticated, service_role;

-- Busca no Cofre terminou para um lote gerado: sem nenhum contato, o lote é arquivado e a série
-- conclui (acabaram os contatos ainda não ofertados da cidade e segmento). Só o dono C-Level.
create or replace function public.eva_campanhas_lotes_fill_done(p_campaign_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_empresa uuid;
  v_actor uuid;
  v_total integer;
  k record;
begin
  select c.empresa_id into v_empresa from public.blast_campaigns c where c.id = p_campaign_id;
  if v_empresa is null then
    raise exception 'campanhas_lotes_not_found' using errcode = 'P0002';
  end if;
  v_actor := private.eva_whatsapp_scope_admin_actor(v_empresa);
  select l.uf, l.cidade, l.segmento into k from private.eva_campanha_lotes l where l.campaign_id = p_campaign_id;
  select count(*)::integer into v_total from public.blast_contacts where campaign_id = p_campaign_id;
  if v_total = 0 and k.uf is not null then
    perform set_config('eva.campaign_archive', 'on', true);
    update public.blast_campaigns set archived_at = now(), archived_by = v_actor,
           archive_reason = 'lote sem contatos novos'
     where id = p_campaign_id and status::text = 'pending' and archived_at is null;
    update public.blast_lote_series set status = 'completed', last_block = null,
           updated_at = now(), updated_by = v_actor
     where empresa_id = v_empresa and uf = k.uf and cidade = k.cidade and segmento = k.segmento;
  end if;
  return jsonb_build_object('contacts', v_total, 'archived', v_total = 0);
end $$;
revoke all on function public.eva_campanhas_lotes_fill_done(uuid) from public, anon;
grant execute on function public.eva_campanhas_lotes_fill_done(uuid) to authenticated;

-- Porta do planejador (service_role). Sem a flag ligada em nenhuma empresa, não faz nada.
create or replace function public.eva_campanhas_lotes_advance(p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'supabase_admin') then
    raise exception 'campanhas_lotes_service_role_required' using errcode = '42501';
  end if;
  return private.eva_campanhas_lotes_advance(p_limit);
end $$;
revoke all on function public.eva_campanhas_lotes_advance(integer) from public, anon, authenticated;
grant execute on function public.eva_campanhas_lotes_advance(integer) to service_role;

-- 7. "Ofertado" (90 dias) marcado no envio, não na importação ------------------------------------
create or replace function public.eva_campaign_offered_state(p_campaign_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_empresa uuid;
begin
  v_empresa := private.eva_campaign_launch_reader(p_campaign_id);
  -- Só campanha de lote marca no envio; as demais seguem marcando na importação.
  return jsonb_build_object('markOnSend',
    private.eva_chips_flag(v_empresa, 'eva.campanhas_lotes_sequencia')
    and exists (select 1 from private.eva_campanha_lotes l where l.campaign_id = p_campaign_id));
end $$;
revoke all on function public.eva_campaign_offered_state(uuid) from public, anon;
grant execute on function public.eva_campaign_offered_state(uuid) to authenticated;

-- Empresa e telefones já enviados e ainda não marcados no Cofre (vazio com a flag desligada).
-- Telefone só para o dono C-Level da empresa ou o service_role (não basta integrations.read).
create or replace function public.eva_campaign_offered_take(p_campaign_id uuid, p_limit integer default 200)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_empresa uuid;
begin
  select c.empresa_id into v_empresa from public.blast_campaigns c where c.id = p_campaign_id;
  if v_empresa is null then
    raise exception 'campanhas_lotes_not_found' using errcode = 'P0002';
  end if;
  if coalesce(auth.role(), '') <> 'service_role' then
    perform private.eva_whatsapp_scope_admin_actor(v_empresa);
  end if;
  if not private.eva_chips_flag(v_empresa, 'eva.campanhas_lotes_sequencia')
     or not exists (select 1 from private.eva_campanha_lotes l where l.campaign_id = p_campaign_id) then
    return jsonb_build_object('empresaId', v_empresa, 'phones', '[]'::jsonb);
  end if;
  return jsonb_build_object('empresaId', v_empresa, 'phones', coalesce((
    select jsonb_agg(x.phone) from (
      select c.phone from public.blast_contacts c
       where c.campaign_id = p_campaign_id and c.status::text in ('sent', 'replied')
         and c.offered_marked_at is null and c.phone is not null
       order by c.phone limit greatest(1, least(coalesce(p_limit, 200), 500))) x), '[]'::jsonb));
end $$;
revoke all on function public.eva_campaign_offered_take(uuid, integer) from public, anon;
grant execute on function public.eva_campaign_offered_take(uuid, integer) to authenticated;

create or replace function public.eva_campaign_offered_ack(p_campaign_id uuid, p_phones text[])
returns integer language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_n integer;
  v_empresa uuid;
begin
  select c.empresa_id into v_empresa from public.blast_campaigns c where c.id = p_campaign_id;
  if v_empresa is null then
    raise exception 'campanhas_lotes_not_found' using errcode = 'P0002';
  end if;
  if coalesce(auth.role(), '') <> 'service_role' then
    perform private.eva_whatsapp_scope_admin_actor(v_empresa);
  end if;
  update public.blast_contacts set offered_marked_at = now()
   where campaign_id = p_campaign_id and phone = any (coalesce(p_phones, '{}'))
     and offered_marked_at is null;
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function public.eva_campaign_offered_ack(uuid, text[]) from public, anon;
grant execute on function public.eva_campaign_offered_ack(uuid, text[]) to authenticated;

-- 8. O lançamento normal recusa campanha de lote --------------------------------------------------
-- Lote só inicia pela série liberada e em andamento (play do dono ou sequência). Qualquer outro caminho
-- de usuário que ponha o lote em "running" (eva_campaign_launch, eva_campaign_segment_control,
-- start_blast_campaign, UPDATE direto) é recusado. O service_role (Edge, worker) e o banco seguem como antes.
-- SECURITY DEFINER (justificativa): a view private.eva_campanha_lotes não é legível pelo chamador; a função
-- só lê e recusa, sem gravar.
create or replace function private.eva_blast_campaigns_lote_guard()
returns trigger language plpgsql security definer set search_path = pg_catalog, public, private as $$
begin
  if new.status::text = 'running' and old.status::text is distinct from 'running'
     and coalesce(auth.role(), '') in ('authenticated', 'anon')
     and coalesce(current_setting('eva.lote_series_start', true), '') <> 'on'
     and exists (select 1 from private.eva_campanha_lotes l where l.campaign_id = new.id) then
    raise exception 'campaign_lote_series_only' using errcode = '55000';
  end if;
  return new;
end $$;
revoke all on function private.eva_blast_campaigns_lote_guard() from public, anon, authenticated;
drop trigger if exists blast_campaigns_lote_guard on public.blast_campaigns;
create trigger blast_campaigns_lote_guard
  before update of status on public.blast_campaigns
  for each row execute function private.eva_blast_campaigns_lote_guard();

commit;
