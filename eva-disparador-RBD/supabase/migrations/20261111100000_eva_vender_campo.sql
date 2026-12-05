-- Trem V1 Eva Vende, frente E2: banco do Campo (vendedor externo, porta a porta).
-- Só aditiva/compensatória: flags OFF, coluna work_mode, valor `external` em seller_groups.kind,
-- código curto do vendedor, cidade/UF/CEP no lead, missões/visitas/check-ins com RLS por
-- empresa, equipe e franquia, RPCs do Campo (INVOKER) e o claim do inbound com código [v:CODIGO].
-- Nenhuma regra de WhatsApp transacional, opt-out ou destino permitido é alterada.
-- SECURITY DEFINER (justificativa): os helpers `public.eva_field_*` (em public porque `authenticated` não tem USAGE no schema private) leem equipe, empresa e flag
-- em tabelas que a policy não pode consultar sem recursão; devolvem só boolean e conferem
-- auth.uid(). O claim do inbound (`private.eva_field_claim_lead`, chamado por gatilho em crm_leads)
-- grava lead/conversa e ninguém tem GRANT para chamá-lo direto. Sem Edge Function.

begin;

-- ── 1. Flag (OFF) ────────────────────────────────────────────────────────────────────────
-- dono: Ederson (liga o modo Campo por empresa quando houver vendedor externo e chip de QR)
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.vender_campo', false)
on conflict (flag_key) do nothing;

-- ── 2. Modalidade do vendedor e grupo externo ─────────────────────────────────────────────
alter table private.eva_sales_seller_profiles
  add column if not exists work_mode text not null default 'internal';
alter table private.eva_sales_seller_profiles
  drop constraint if exists eva_sales_seller_profiles_work_mode_check;
alter table private.eva_sales_seller_profiles
  add constraint eva_sales_seller_profiles_work_mode_check
  check (work_mode in ('internal', 'home_office', 'field'));

alter table public.seller_groups drop constraint if exists seller_groups_kind_check;
alter table public.seller_groups
  add constraint seller_groups_kind_check
  check (kind in ('clt', 'home_office', 'reseller', 'ai_reseller', 'external'));

-- ── 3. Cidade, UF e CEP no lead (aditivo, nulos) ──────────────────────────────────────────
alter table public.crm_leads
  add column if not exists city text,
  add column if not exists state text,
  add column if not exists postal_code text;

-- ── 4. Helpers de acesso (boolean, só auth.uid()) ─────────────────────────────────────────
create or replace function public.eva_field_flag_on(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.eva_chips_flag(p_empresa_id, 'eva.vender_campo');
$$;

-- Membro ativo da empresa (qualquer papel).
create or replace function public.eva_field_is_member(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.crm_empresa_members m
     where m.empresa_id = p_empresa_id and m.user_id = (select auth.uid()) and m.active);
$$;

-- Supervisor, gestor, franquia da equipe, admin/operador da empresa ou admin global.
create or replace function public.eva_field_can_manage(p_empresa_id uuid, p_team_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.eva_field_flag_on(p_empresa_id) and exists (
    select 1 from public.commercial_teams t
     where t.id = p_team_id and t.empresa_id = p_empresa_id
       and ((select auth.uid()) in (t.supervisor_user_id, t.manager_user_id, t.franchise_user_id)
         or exists (select 1 from public.crm_empresa_members m
                     where m.empresa_id = t.empresa_id and m.user_id = (select auth.uid())
                       and m.active and m.role in ('admin', 'operator'))
         or private.has_role((select auth.uid()), 'admin'::public.app_role)));
$$;

-- Vendedor ativo da equipe (commercial_team_members) da mesma empresa.
create or replace function public.eva_field_is_team_seller(p_empresa_id uuid, p_team_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.eva_field_flag_on(p_empresa_id) and exists (
    select 1 from public.commercial_team_members tm
      join public.commercial_teams t on t.id = tm.team_id
     where tm.team_id = p_team_id and t.empresa_id = p_empresa_id and t.active
       and tm.seller_user_id = (select auth.uid()) and tm.active);
$$;

revoke all on function public.eva_field_flag_on(uuid) from public, anon;
revoke all on function public.eva_field_is_member(uuid) from public, anon;
revoke all on function public.eva_field_can_manage(uuid, uuid) from public, anon;
revoke all on function public.eva_field_is_team_seller(uuid, uuid) from public, anon;
-- eva_field_mission_team é criada depois das tabelas (referencia eva_field_missions).

-- ── 5. Código curto do vendedor ───────────────────────────────────────────────────────────
create table if not exists public.eva_field_seller_codes (
  seller_user_id uuid primary key references auth.users(id) on delete cascade,
  field_code text not null unique check (field_code ~ '^[A-Z0-9]{6}$'),
  created_at timestamptz not null default now()
);
alter table public.eva_field_seller_codes enable row level security;
revoke all on table public.eva_field_seller_codes from public, anon;
grant select, insert on table public.eva_field_seller_codes to authenticated;
grant all on table public.eva_field_seller_codes to service_role;

drop policy if exists eva_field_seller_codes_own_select on public.eva_field_seller_codes;
create policy eva_field_seller_codes_own_select on public.eva_field_seller_codes
  for select to authenticated using (seller_user_id = (select auth.uid()));
drop policy if exists eva_field_seller_codes_own_insert on public.eva_field_seller_codes;
create policy eva_field_seller_codes_own_insert on public.eva_field_seller_codes
  for insert to authenticated with check (
    seller_user_id = (select auth.uid())
    and exists (select 1 from public.crm_empresa_members m
                 where m.user_id = (select auth.uid()) and m.active
                   and public.eva_field_flag_on(m.empresa_id)));

-- Devolve o código do próprio usuário; gera um na primeira vez (sem 0/O/1/I para ler no QR).
create or replace function public.eva_field_seller_code()
returns text language plpgsql security invoker set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
  v_code text;
  v_alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_try integer := 0;
begin
  if v_uid is null then
    raise exception 'field_code_auth_required' using errcode = '28000';
  end if;
  select c.field_code into v_code from public.eva_field_seller_codes c where c.seller_user_id = v_uid;
  if v_code is not null then return v_code; end if;
  loop
    v_try := v_try + 1;
    v_code := '';
    for i in 1..6 loop
      v_code := v_code || substr(v_alphabet, 1 + floor(random() * length(v_alphabet))::integer, 1);
    end loop;
    begin
      insert into public.eva_field_seller_codes (seller_user_id, field_code) values (v_uid, v_code);
      return v_code;
    exception when unique_violation then
      select c.field_code into v_code from public.eva_field_seller_codes c where c.seller_user_id = v_uid;
      if v_code is not null then return v_code; end if;
      if v_try >= 20 then
        raise exception 'field_code_generation_failed' using errcode = '55000';
      end if;
    end;
  end loop;
end $$;
revoke all on function public.eva_field_seller_code() from public, anon;
grant execute on function public.eva_field_seller_code() to authenticated;

-- ── 6. Missões, visitas e check-ins ───────────────────────────────────────────────────────
create table if not exists public.eva_field_missions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  business_unit_id uuid references private.eva_business_units(id) on delete set null,
  team_id uuid not null references public.commercial_teams(id) on delete cascade,
  city text not null check (char_length(btrim(city)) between 1 and 120),
  state text not null check (char_length(btrim(state)) between 2 and 40),
  region text,
  starts_on date not null,
  ends_on date not null,
  goal_sales integer not null default 0 check (goal_sales >= 0),
  goal_cents bigint not null default 0 check (goal_cents >= 0),
  product_codes text[] not null default '{}',
  status text not null default 'planned' check (status in ('planned', 'in_field', 'closed')),
  source text not null default 'manual' check (source in ('eva', 'manual')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ends_on >= starts_on)
);
create index if not exists eva_field_missions_team_idx on public.eva_field_missions (team_id, starts_on desc);
create index if not exists eva_field_missions_empresa_idx on public.eva_field_missions (empresa_id, status);

create table if not exists public.eva_field_visits (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  mission_id uuid not null references public.eva_field_missions(id) on delete cascade,
  seller_user_id uuid references auth.users(id) on delete set null,
  lead_id uuid references public.crm_leads(id) on delete set null,
  address text not null default '',
  postal_code text,
  window_start timestamptz,
  window_end timestamptz,
  status text not null default 'scheduled'
    check (status in ('scheduled', 'done', 'no_answer', 'sold', 'rescheduled')),
  checkin_at timestamptz,
  lat double precision check (lat is null or lat between -90 and 90),
  lng double precision check (lng is null or lng between -180 and 180),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists eva_field_visits_mission_idx on public.eva_field_visits (mission_id, window_start);
create index if not exists eva_field_visits_seller_idx on public.eva_field_visits (seller_user_id, window_start);

create table if not exists public.eva_field_checkins (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  mission_id uuid not null references public.eva_field_missions(id) on delete cascade,
  seller_user_id uuid not null references auth.users(id) on delete cascade,
  at timestamptz not null default now(),
  lat double precision check (lat is null or lat between -90 and 90),
  lng double precision check (lng is null or lng between -180 and 180)
);
create index if not exists eva_field_checkins_mission_idx on public.eva_field_checkins (mission_id, at desc);

create or replace function public.eva_field_mission_team(p_mission_id uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select x.team_id from public.eva_field_missions x where x.id = p_mission_id;
$$;
revoke all on function public.eva_field_mission_team(uuid) from public, anon;
grant execute on function public.eva_field_flag_on(uuid), public.eva_field_is_member(uuid),
  public.eva_field_can_manage(uuid, uuid), public.eva_field_is_team_seller(uuid, uuid),
  public.eva_field_mission_team(uuid) to authenticated, service_role;

alter table public.eva_field_missions enable row level security;
alter table public.eva_field_visits enable row level security;
alter table public.eva_field_checkins enable row level security;
revoke all on table public.eva_field_missions, public.eva_field_visits, public.eva_field_checkins
  from public, anon;
grant select, insert, update, delete on table public.eva_field_missions to authenticated;
grant select, insert, update, delete on table public.eva_field_visits to authenticated;
grant select, insert on table public.eva_field_checkins to authenticated;
grant all on table public.eva_field_missions, public.eva_field_visits, public.eva_field_checkins
  to service_role;

-- Travamento do portal do paciente (padrão de todas as tabelas públicas com RLS).
drop policy if exists eva_patient_auth_lock on public.eva_field_seller_codes;
drop policy if exists eva_patient_auth_lock on public.eva_field_missions;
drop policy if exists eva_patient_auth_lock on public.eva_field_visits;
drop policy if exists eva_patient_auth_lock on public.eva_field_checkins;
create policy eva_patient_auth_lock on public.eva_field_seller_codes
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_field_missions
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_field_visits
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_field_checkins
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

-- Admin (global ou da empresa): único que lê o histórico completo com coordenadas.
create or replace function public.eva_field_is_admin(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.has_role((select auth.uid()), 'admin'::public.app_role)
      or exists (select 1 from public.crm_empresa_members m
                  where m.empresa_id = p_empresa_id and m.user_id = (select auth.uid())
                    and m.active and m.role = 'admin');
$$;
revoke all on function public.eva_field_is_admin(uuid) from public, anon;
grant execute on function public.eva_field_is_admin(uuid) to authenticated, service_role;

-- Missões: vendedor lê as da própria equipe; supervisor/franquia/admin leem e gerem as da unidade.
drop policy if exists eva_field_missions_select on public.eva_field_missions;
create policy eva_field_missions_select on public.eva_field_missions for select to authenticated
  using (public.eva_field_can_manage(empresa_id, team_id)
      or public.eva_field_is_team_seller(empresa_id, team_id));
drop policy if exists eva_field_missions_manage on public.eva_field_missions;
create policy eva_field_missions_manage on public.eva_field_missions for all to authenticated
  using (public.eva_field_can_manage(empresa_id, team_id))
  with check (public.eva_field_can_manage(empresa_id, team_id));

-- Visitas: vendedor lê/atualiza só as próprias; gestão da equipe lê e gere todas da missão.
drop policy if exists eva_field_visits_select on public.eva_field_visits;
-- Retenção de 90 dias das coordenadas (LGPD): fora da janela só admin lê (sem pg_cron).
create policy eva_field_visits_select on public.eva_field_visits for select to authenticated
  using (public.eva_field_is_admin(empresa_id)
      or (coalesce(checkin_at, created_at) >= now() - interval '90 days'
          and (public.eva_field_can_manage(empresa_id, public.eva_field_mission_team(mission_id))
               or (seller_user_id = (select auth.uid())
                   and public.eva_field_is_team_seller(empresa_id, public.eva_field_mission_team(mission_id))))));
drop policy if exists eva_field_visits_update_own on public.eva_field_visits;
create policy eva_field_visits_update_own on public.eva_field_visits for update to authenticated
  using (seller_user_id = (select auth.uid())
         and public.eva_field_is_team_seller(empresa_id, public.eva_field_mission_team(mission_id)))
  with check (seller_user_id = (select auth.uid())
         and public.eva_field_is_team_seller(empresa_id, public.eva_field_mission_team(mission_id)));
drop policy if exists eva_field_visits_manage on public.eva_field_visits;
create policy eva_field_visits_manage on public.eva_field_visits for all to authenticated
  using (public.eva_field_can_manage(empresa_id, public.eva_field_mission_team(mission_id)))
  with check (public.eva_field_can_manage(empresa_id, public.eva_field_mission_team(mission_id)));

-- Check-ins: vendedor grava e lê os próprios; gestão lê os da equipe.
drop policy if exists eva_field_checkins_select on public.eva_field_checkins;
create policy eva_field_checkins_select on public.eva_field_checkins for select to authenticated
  using (public.eva_field_is_admin(empresa_id)
      or (public.eva_field_checkins.at >= now() - interval '90 days'
          and (public.eva_field_can_manage(empresa_id, public.eva_field_mission_team(mission_id))
               or (seller_user_id = (select auth.uid())
                   and public.eva_field_is_team_seller(empresa_id, public.eva_field_mission_team(mission_id))))));
drop policy if exists eva_field_checkins_insert_own on public.eva_field_checkins;
create policy eva_field_checkins_insert_own on public.eva_field_checkins for insert to authenticated
  with check (seller_user_id = (select auth.uid())
          and public.eva_field_is_team_seller(empresa_id, public.eva_field_mission_team(mission_id)));

-- ── 7. RPCs do Campo (INVOKER: a RLS acima decide o que cada um vê) ──────────────────────
-- Retorno = fieldMissionTodaySchema (src/lib/eva/vender/contract.ts).
create or replace function public.eva_field_mission_today(p_empresa_id uuid)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_m public.eva_field_missions;
  v_team text;
  v_sales integer;
  v_checked boolean;
  v_visits jsonb;
begin
  if v_uid is null then
    raise exception 'field_auth_required' using errcode = '28000';
  end if;
  if not public.eva_field_flag_on(p_empresa_id) or not public.eva_field_is_member(p_empresa_id) then
    return jsonb_build_object('enabled', false, 'mission', null, 'visits', '[]'::jsonb);
  end if;
  select x.* into v_m from public.eva_field_missions x
   where x.empresa_id = p_empresa_id and x.status in ('planned', 'in_field')
     and v_today between x.starts_on and x.ends_on
   order by (x.status = 'in_field') desc, x.starts_on desc limit 1;
  if v_m.id is null then
    return jsonb_build_object('enabled', true, 'mission', null, 'visits', '[]'::jsonb);
  end if;
  select t.name into v_team from public.commercial_teams t where t.id = v_m.team_id;
  select count(*)::integer into v_sales from public.crm_leads l
   where l.empresa_id = p_empresa_id and l.assigned_seller_id = v_uid
     and l.routing_source = 'field_sale'
     and (l.created_at at time zone 'America/Sao_Paulo')::date = v_today;
  select exists (select 1 from public.eva_field_checkins c
                  where c.mission_id = v_m.id and c.seller_user_id = v_uid
                    and (c.at at time zone 'America/Sao_Paulo')::date = v_today) into v_checked;
  select coalesce(jsonb_agg(jsonb_build_object(
      'visitId', v.id, 'leadId', v.lead_id,
      'contactName', coalesce(l.contact_name, ''), 'contactNumber', l.contact_number,
      'address', v.address, 'windowStart', v.window_start, 'windowEnd', v.window_end,
      'status', v.status) order by v.window_start nulls last, v.created_at), '[]'::jsonb)
    into v_visits
    from public.eva_field_visits v
    left join public.crm_leads l on l.id = v.lead_id
   where v.mission_id = v_m.id and v.empresa_id = p_empresa_id
     and (v.window_start is null or (v.window_start at time zone 'America/Sao_Paulo')::date = v_today);
  return jsonb_build_object('enabled', true,
    'mission', jsonb_build_object('missionId', v_m.id, 'city', v_m.city, 'state', v_m.state,
      'teamName', coalesce(v_team, ''), 'startsOn', v_m.starts_on, 'endsOn', v_m.ends_on,
      'goalSales', v_m.goal_sales, 'salesToday', v_sales, 'checkedIn', v_checked,
      'productCodes', to_jsonb(v_m.product_codes)),
    'visits', v_visits);
end $$;

-- Atualiza o status de uma visita própria. Devolve a visita no formato fieldVisitSchema.
create or replace function public.eva_field_visit_set_status(
  p_empresa_id uuid, p_visit_id uuid, p_status text
) returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
  v_row public.eva_field_visits;
  v_name text;
  v_number text;
begin
  if v_uid is null then
    raise exception 'field_auth_required' using errcode = '28000';
  end if;
  if p_status is null or p_status not in ('scheduled', 'done', 'no_answer', 'sold', 'rescheduled') then
    raise exception 'field_visit_status_invalid' using errcode = '22023';
  end if;
  if not public.eva_field_flag_on(p_empresa_id) then
    raise exception 'field_disabled' using errcode = '42501';
  end if;
  update public.eva_field_visits v set status = p_status, updated_at = now()
   where v.id = p_visit_id and v.empresa_id = p_empresa_id
  returning * into v_row;
  if v_row.id is null then
    raise exception 'field_visit_not_found' using errcode = 'P0002';
  end if;
  select l.contact_name, l.contact_number into v_name, v_number
    from public.crm_leads l where l.id = v_row.lead_id;
  return jsonb_build_object('visitId', v_row.id, 'leadId', v_row.lead_id,
    'contactName', coalesce(v_name, ''), 'contactNumber', v_number, 'address', v_row.address,
    'windowStart', v_row.window_start, 'windowEnd', v_row.window_end, 'status', v_row.status);
end $$;

-- Check-in "Estou em campo". Geolocalização opcional (LGPD: só durante a missão).
create or replace function public.eva_field_checkin(
  p_empresa_id uuid, p_mission_id uuid, p_lat double precision default null,
  p_lng double precision default null
) returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
  v_at timestamptz := now();
  v_status text;
begin
  if v_uid is null then
    raise exception 'field_auth_required' using errcode = '28000';
  end if;
  if not public.eva_field_flag_on(p_empresa_id) then
    raise exception 'field_disabled' using errcode = '42501';
  end if;
  if (p_lat is null) <> (p_lng is null) then
    raise exception 'field_checkin_geo_incomplete' using errcode = '22023';
  end if;
  select m.status into v_status from public.eva_field_missions m
   where m.id = p_mission_id and m.empresa_id = p_empresa_id;
  if v_status is null then
    raise exception 'field_mission_not_found' using errcode = 'P0002';
  end if;
  if v_status = 'closed' then
    raise exception 'field_mission_closed' using errcode = '55000';
  end if;
  insert into public.eva_field_checkins (empresa_id, mission_id, seller_user_id, at, lat, lng)
  values (p_empresa_id, p_mission_id, v_uid, v_at, p_lat, p_lng);
  return jsonb_build_object('missionId', p_mission_id, 'checkedIn', true, 'at', v_at);
end $$;

-- Retorno = fieldSalesTodaySchema. Vendas de rua do dia = leads field_sale do próprio vendedor.
create or replace function public.eva_field_sales_today(p_empresa_id uuid)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_items jsonb;
begin
  if v_uid is null then
    raise exception 'field_auth_required' using errcode = '28000';
  end if;
  if not public.eva_field_flag_on(p_empresa_id) or not public.eva_field_is_member(p_empresa_id) then
    return jsonb_build_object('enabled', false, 'items', '[]'::jsonb, 'commissionForecastCents', null);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'leadId', l.id, 'contactName', l.contact_name, 'productCode', null,
      'monthlyCents', greatest(round(coalesce(l.value, 0) * 100), 0)::bigint,
      'status', coalesce(s.name, '')) order by l.created_at desc), '[]'::jsonb)
    into v_items
    from public.crm_leads l
    left join public.pipeline_stages s on s.id = l.stage_id
   where l.empresa_id = p_empresa_id and l.assigned_seller_id = v_uid
     and l.routing_source = 'field_sale'
     and (l.created_at at time zone 'America/Sao_Paulo')::date = v_today;
  return jsonb_build_object('enabled', true, 'items', v_items, 'commissionForecastCents', null);
end $$;

revoke all on function public.eva_field_mission_today(uuid) from public, anon;
revoke all on function public.eva_field_visit_set_status(uuid, uuid, text) from public, anon;
revoke all on function public.eva_field_checkin(uuid, uuid, double precision, double precision) from public, anon;
revoke all on function public.eva_field_sales_today(uuid) from public, anon;
grant execute on function public.eva_field_mission_today(uuid) to authenticated;
grant execute on function public.eva_field_visit_set_status(uuid, uuid, text) to authenticated;
grant execute on function public.eva_field_checkin(uuid, uuid, double precision, double precision) to authenticated;
grant execute on function public.eva_field_sales_today(uuid) to authenticated;

-- ── 8. Inbound do cliente de rua (plano B, só no banco) ───────────────────────────────────
-- Decisão do dono (08/11): o vendedor cria a oportunidade (lead field_sale com o telefone do
-- cliente) e a Eva confirma a venda no WhatsApp. Quando o lead de uma conversa nasce:
--   1) casa o remetente pelo TELEFONE com um lead field_sale já criado pelo vendedor;
--   2) senão, usa o código `[v:CODIGO]` da PRIMEIRA mensagem do contato (mesmo padrão de
--      FIELD_SELLER_CODE_PATTERN em src/lib/eva/vender/contract.ts) e registra o evento
--      `campo.numero_diferente` para o vendedor;
--   3) sem telefone nem código válido, flag eva.vender_campo OFF ou vendedor de outra empresa:
--      não muda nada.
-- Casado, o lead vai para o vendedor (routing_source = field_sale) e a IA fica em silêncio. Não
-- envia mensagem, não toca na faixa transacional nem em destino permitido. Roda em gatilho depois
-- do insert do lead; qualquer erro é engolido para nunca derrubar a criação do lead.

-- Chave de telefone: DDD + últimos 8 dígitos (ignora 55 e o 9º dígito). Nula se curto demais.
create or replace function private.eva_field_phone_key(p_phone text)
returns text language sql immutable set search_path = '' as $$
  with d as (select regexp_replace(coalesce(p_phone, ''), '\D', '', 'g') as n),
  s as (select case when length(n) > 11 and left(n, 2) = '55' then substr(n, 3) else n end as n from d)
  select case when length(n) >= 10 then left(n, 2) || right(n, 8) end from s;
$$;
revoke all on function private.eva_field_phone_key(text) from public, anon;
grant execute on function private.eva_field_phone_key(text) to service_role;

create or replace function private.eva_field_claim_lead(p_lead_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_lead public.crm_leads;
  v_matched public.crm_leads;
  v_conv_number text;
  v_key text;
  v_ttl integer;
  v_text text;
  v_code text;
  v_seller uuid;
  v_by text;
begin
  select l.* into v_lead from public.crm_leads l where l.id = p_lead_id;
  if v_lead.id is null or v_lead.conversation_id is null then
    return jsonb_build_object('claimed', false, 'reason', 'no_conversation');
  end if;
  if not private.eva_chips_flag(v_lead.empresa_id, 'eva.vender_campo') then
    return jsonb_build_object('claimed', false, 'reason', 'flag_off');
  end if;
  if v_lead.routing_source = 'field_sale' then
    return jsonb_build_object('claimed', false, 'reason', 'already_field_sale');
  end if;

  select c.contact_number into v_conv_number from public.conversations c where c.id = v_lead.conversation_id;
  v_key := private.eva_field_phone_key(v_conv_number);
  -- Só casa por telefone com lead de campo recente (padrão 72 h; por empresa em
  -- config.phoneMatchTtlHours da flag eva.vender_campo). Evita capturar lead de campanha antigo
  -- por número pré-cadastrado. (A auditoria de venda da E3 não está nesta migration: vale o TTL.)
  select coalesce((select (o.config ->> 'phoneMatchTtlHours')::integer
                     from private.eva_feature_flag_overrides o
                    where o.empresa_id = v_lead.empresa_id and o.flag_key = 'eva.vender_campo'
                      and (o.config ->> 'phoneMatchTtlHours') ~ '^[0-9]{1,4}$'), 72) into v_ttl;
  v_ttl := greatest(1, least(v_ttl, 720));
  if v_key is not null then
    select l.* into v_matched from public.crm_leads l
     where l.empresa_id = v_lead.empresa_id and l.routing_source = 'field_sale'
       and l.assigned_seller_id is not null and l.id <> v_lead.id
       and l.created_at >= now() - make_interval(hours => v_ttl)
       and private.eva_field_phone_key(l.contact_number) = v_key
       and exists (select 1 from public.crm_empresa_members m
                    where m.empresa_id = l.empresa_id and m.user_id = l.assigned_seller_id and m.active)
     order by l.created_at desc limit 1;
    if v_matched.id is not null then
      v_seller := v_matched.assigned_seller_id;
      v_by := 'phone';
    end if;
  end if;

  if v_seller is null then
    select m.content into v_text from public.messages m
     where m.conversation_id = v_lead.conversation_id and m.role = 'user'::public.message_role
     order by m.created_at asc limit 1;
    v_code := substring(coalesce(v_text, '') from '\[v:([A-Z0-9]{6})\]');
    if v_code is null then
      return jsonb_build_object('claimed', false, 'reason', 'no_match');
    end if;
    select c.seller_user_id into v_seller from public.eva_field_seller_codes c where c.field_code = v_code;
    if v_seller is null then
      return jsonb_build_object('claimed', false, 'reason', 'unknown_code');
    end if;
    if not exists (select 1 from public.crm_empresa_members m
                    where m.empresa_id = v_lead.empresa_id and m.user_id = v_seller and m.active) then
      return jsonb_build_object('claimed', false, 'reason', 'seller_not_in_empresa');
    end if;
    -- O código só vale para vendedor de campo (work_mode = field) com missão ativa hoje.
    if not exists (select 1 from private.eva_sales_seller_profiles sp
                    where sp.empresa_id = v_lead.empresa_id and sp.seller_user_id = v_seller
                      and sp.active and sp.work_mode = 'field')
       or not exists (
         select 1 from public.eva_field_missions fm
           join public.commercial_team_members tm on tm.team_id = fm.team_id and tm.active
          where fm.empresa_id = v_lead.empresa_id and tm.seller_user_id = v_seller
            and fm.status in ('in_field', 'planned')
            and (now() at time zone 'America/Sao_Paulo')::date between fm.starts_on and fm.ends_on) then
      return jsonb_build_object('claimed', false, 'reason', 'seller_not_in_field');
    end if;
    v_by := 'code';
  end if;

  perform private.eva_revenda_ensure_pipeline_seller(v_lead.pipeline_id, v_seller);
  update public.crm_leads set assigned_seller_id = v_seller, routing_source = 'field_sale',
    routing_status = 'assigned', lead_queue_id = null, claimed_at = coalesce(claimed_at, now()),
    updated_at = now()
   where id = v_lead.id;
  update public.conversations set agent_paused = true, is_waiting_reply = false
   where id = v_lead.conversation_id;
  insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (v_lead.empresa_id, v_lead.id, null, 'eva_campo', 'field_sale_claimed',
    jsonb_build_object('sellerUserId', v_seller, 'matchedBy', v_by,
      'previousSellerId', v_lead.assigned_seller_id, 'matchedLeadId', v_matched.id));
  if v_by = 'code' then
    insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
    values (v_lead.empresa_id, 'crm.lead', v_lead.id, 'campo.numero_diferente',
      jsonb_build_object('sellerUserId', v_seller, 'externalEffects', false));
  end if;
  return jsonb_build_object('claimed', true, 'matchedBy', v_by, 'sellerId', v_seller);
end $$;
revoke all on function private.eva_field_claim_lead(uuid) from public, anon, authenticated, service_role;

create or replace function private.eva_field_claim_lead_trg()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if not private.eva_flag_enabled_anywhere('eva.vender_campo') then return null; end if;
  begin
    perform private.eva_field_claim_lead(new.id);
  exception when others then
    null; -- nunca derruba a criação do lead
  end;
  return null;
end $$;
revoke all on function private.eva_field_claim_lead_trg() from public, anon, authenticated, service_role;

drop trigger if exists eva_field_claim_lead on public.crm_leads;
create trigger eva_field_claim_lead
  after insert on public.crm_leads
  for each row when (new.conversation_id is not null)
  execute function private.eva_field_claim_lead_trg();

-- A criação do lead pela IA (create_crm_lead_for_transfer) distribui o vendedor logo DEPOIS do
-- insert e sobrescreveria a atribuição acima. Lead de campo já com dono humano não é reatribuído
-- por caminho automático (sem usuário logado: rodízio, fila, redistribuição); pessoa logada
-- (supervisor, franquia) continua podendo reatribuir. Só vale com a flag ligada.
create or replace function private.eva_field_keep_owner_trg()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if old.routing_source = 'field_sale' and old.assigned_seller_id is not null
     and new.assigned_seller_id is distinct from old.assigned_seller_id
     and (select auth.uid()) is null
     and private.eva_chips_flag(old.empresa_id, 'eva.vender_campo') then
    new.assigned_seller_id := old.assigned_seller_id;
    new.routing_source := old.routing_source;
  end if;
  return new;
end $$;
revoke all on function private.eva_field_keep_owner_trg() from public, anon, authenticated, service_role;

drop trigger if exists eva_field_keep_owner on public.crm_leads;
create trigger eva_field_keep_owner
  before update of assigned_seller_id on public.crm_leads
  for each row execute function private.eva_field_keep_owner_trg();

notify pgrst, 'reload schema';
commit;
