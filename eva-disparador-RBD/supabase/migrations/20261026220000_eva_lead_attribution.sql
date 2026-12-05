-- Dono, canal, repasse, comissão e centro de custo de cada lead/cliente (frente Painéis).
--
-- Lead e cliente são a mesma linha (client_id = crm_leads.id). Nada novo é digitado:
-- public.eva_lead_attribution é derivada, por gatilho, do que já existe:
-- * canal/UTM/campanha: o primeiro public.crm_lead_origins do lead (attribution.channel,
--   attribution.utm_*, attribution.cost_center; sem channel, deduzido de source/UTM),
--   private.eva_clinic_lsx_import_patients (IMPORTACAO_LSX) ou a conversa (WHATSAPP);
-- * dono: private.eva_lead_commercial_assignments ativa (revenda = franchise_external,
--   franquia = demais unidades não corporativas, senão vendedor), depois
--   crm_leads.assigned_seller_id (vendedor), senão EVA_INTERNO;
-- * comissão: EVA_INTERNO nunca paga; vendedor pelo plano do vendedor; revenda pela regra
--   existente (30% de recebido - imposto - custo LSX, eva_franchise_accrue_share_for_payment);
--   franquia pelo repasse da unidade. Só informa: nenhum valor é lançado aqui;
-- * centro de custo: attribution.cost_center ou <CANAL>[/<utm_campaign>]; o id é o de
--   private.eva_finance_centers (kind cost) com o mesmo código, quando existir.
-- Toda troca de dono grava public.eva_lead_owner_transfers (quem, quando, motivo) e o
-- evento lead.owner_changed em eva_event_ledger (aggregate_type client). A troca de dono pela
-- Diretoria é public.eva_lead_owner_transfer (C-Level ou admin da empresa, motivo obrigatório),
-- que mantém crm_leads.assigned_seller_id coerente com o dono.
--
-- Leitura: RLS herda a de crm_leads (a revenda só vê os próprios leads). Escrita: só os
-- gatilhos (DEFINER, search_path vazio) e service_role. Sem efeito externo.

-- lead_id sem FK de propósito: o arquivamento (eva_crm_mobimedical_lead_archive_for_actor) e a
-- limpeza de teste (eva_cleanup_test_data_20261019) recusam lead com FK desconhecida. As linhas
-- derivadas somem com o lead pelo gatilho eva_lead_attribution_cleanup.
create table public.eva_lead_attribution (
  lead_id uuid primary key,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  channel text not null default 'NAO_INFORMADO' check (channel in (
    'ANUNCIO_META','ANUNCIO_GOOGLE','SITE','LANDING','REDES','WHATSAPP','INDICACAO',
    'IMPORTACAO_LSX','VENDEDOR','REVENDA','FRANQUIA','NAO_INFORMADO')),
  utm_source text,
  utm_medium text,
  utm_campaign text,
  utm_content text,
  utm_term text,
  campaign_id uuid,
  owner_kind text not null default 'EVA_INTERNO'
    check (owner_kind in ('EVA_INTERNO','VENDEDOR','REVENDA','FRANQUIA')),
  owner_id uuid,
  owner text not null default 'EVA_INTERNO',
  owner_label text,
  generates_commission boolean not null default false,
  commission_beneficiary text,
  commission_rule text not null default 'SEM_COMISSAO'
    check (commission_rule in ('SEM_COMISSAO','VENDEDOR_PLANO','REVENDA_30_LIQUIDO','FRANQUIA_REPASSE')),
  cost_center_code text not null default 'NAO_INFORMADO',
  cost_center_id uuid,
  cost_center_name text,
  updated_at timestamptz not null default now(),
  check ((owner_kind = 'EVA_INTERNO') = (owner_id is null)),
  check (owner = case when owner_kind = 'EVA_INTERNO' then 'EVA_INTERNO' else owner_kind || ':' || owner_id::text end),
  check (generates_commission = (owner_kind <> 'EVA_INTERNO')),
  check ((commission_beneficiary is null) = (not generates_commission))
);
create index eva_lead_attribution_empresa_channel_idx on public.eva_lead_attribution(empresa_id, channel);
create index eva_lead_attribution_empresa_owner_idx on public.eva_lead_attribution(empresa_id, owner_kind, owner_id);
create index eva_lead_attribution_empresa_cost_center_idx on public.eva_lead_attribution(empresa_id, cost_center_code);

create table public.eva_lead_owner_transfers (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null,
  from_owner text not null,
  to_owner text not null,
  reason text,
  transferred_by uuid references auth.users(id) on delete set null,
  transferred_at timestamptz not null default now(),
  check (from_owner <> to_owner)
);
create index eva_lead_owner_transfers_lead_idx on public.eva_lead_owner_transfers(lead_id, transferred_at desc);
create index eva_lead_owner_transfers_empresa_idx on public.eva_lead_owner_transfers(empresa_id, transferred_at desc);

alter table public.eva_lead_attribution enable row level security;
alter table public.eva_lead_owner_transfers enable row level security;
-- Visível só para quem já enxerga o lead: a policy consulta crm_leads com a RLS de quem lê.
create policy eva_lead_attribution_lead_visible on public.eva_lead_attribution
  for select to authenticated using (exists (select 1 from public.crm_leads l where l.id = lead_id));
create policy eva_lead_owner_transfers_lead_visible on public.eva_lead_owner_transfers
  for select to authenticated using (exists (select 1 from public.crm_leads l where l.id = lead_id));
create policy eva_patient_auth_lock on public.eva_lead_attribution
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_lead_owner_transfers
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_lead_attribution, public.eva_lead_owner_transfers from public, anon, authenticated;
grant select on public.eva_lead_attribution, public.eva_lead_owner_transfers to authenticated;
grant all on public.eva_lead_attribution, public.eva_lead_owner_transfers to service_role;

-- Canal a partir do texto livre de origem/UTM (o mais específico primeiro).
create function private.eva_lead_channel_from_source(p_source text, p_utm_source text, p_utm_medium text)
returns text language sql immutable set search_path = '' as $$
  select case
    when s ~ '(meta|facebook|fb_ads|instagram_ads|ig_ads)' then 'ANUNCIO_META'
    when s ~ '(google|gads|adwords)' then 'ANUNCIO_GOOGLE'
    when u ~ '^(facebook|fb|instagram|ig|meta)$' and m ~ '(cpc|paid|ads|cpm)' then 'ANUNCIO_META'
    when u ~ '^google' and m ~ '(cpc|paid|ads|cpm)' then 'ANUNCIO_GOOGLE'
    when s ~ 'landing' then 'LANDING'
    when s ~ '(^|_)site' then 'SITE'
    when s ~ '(instagram|redes|social|tiktok|linkedin|youtube)' or u ~ '^(facebook|fb|instagram|ig|tiktok|linkedin)$' then 'REDES'
    when s ~ 'whats' then 'WHATSAPP'
    when s ~ '(indica|referr)' then 'INDICACAO'
    when s ~ 'lsx' then 'IMPORTACAO_LSX'
    when s ~ 'revenda' then 'REVENDA'
    when s ~ 'franquia' then 'FRANQUIA'
    when s ~ '(vendedor|seller|manual)' then 'VENDEDOR'
  end
  from (select lower(coalesce(p_source, '')) s, lower(coalesce(p_utm_source, '')) u, lower(coalesce(p_utm_medium, '')) m) x
$$;
revoke all on function private.eva_lead_channel_from_source(text, text, text) from public, anon, authenticated, service_role;

create function private.eva_lead_attribution_refresh(p_lead_id uuid, p_actor uuid default null, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  l public.crm_leads;
  o public.crm_lead_origins;
  a private.eva_lead_commercial_assignments;
  u private.eva_business_units;
  prev public.eva_lead_attribution;
  v_channel text;
  v_utm jsonb := '{}'::jsonb;
  v_kind text := 'EVA_INTERNO';
  v_owner_id uuid;
  v_owner text;
  v_label text;
  v_rule text := 'SEM_COMISSAO';
  v_cc_code text;
  v_cc_id uuid;
  v_cc_name text;
begin
  select * into l from public.crm_leads where id = p_lead_id;
  if not found then return; end if;

  select * into o from public.crm_lead_origins
    where lead_id = p_lead_id order by first_seen_at, created_at, id limit 1;
  if o.id is not null then v_utm := o.attribution; end if;

  select * into a from private.eva_lead_commercial_assignments where lead_id = p_lead_id and active;
  if a.id is not null and a.franchise_business_unit_id is not null then
    select * into u from private.eva_business_units where id = a.franchise_business_unit_id;
  end if;
  if u.id is not null and u.unit_type = 'franchise_external' then
    v_kind := 'REVENDA'; v_owner_id := u.id; v_label := u.name; v_rule := 'REVENDA_30_LIQUIDO';
  elsif u.id is not null and u.unit_type <> 'corporate_owned' then
    v_kind := 'FRANQUIA'; v_owner_id := u.id; v_label := u.name; v_rule := 'FRANQUIA_REPASSE';
  elsif a.id is not null then
    v_kind := 'VENDEDOR'; v_owner_id := a.seller_user_id; v_rule := 'VENDEDOR_PLANO';
  elsif l.assigned_seller_id is not null then
    v_kind := 'VENDEDOR'; v_owner_id := l.assigned_seller_id; v_rule := 'VENDEDOR_PLANO';
  end if;
  if v_kind = 'VENDEDOR' then
    select nullif(btrim(p.name), '') into v_label from public.profiles p where p.id = v_owner_id;
  end if;
  v_owner := case when v_kind = 'EVA_INTERNO' then 'EVA_INTERNO' else v_kind || ':' || v_owner_id::text end;

  v_channel := upper(nullif(btrim(v_utm->>'channel'), ''));
  if v_channel is null or v_channel not in ('ANUNCIO_META','ANUNCIO_GOOGLE','SITE','LANDING','REDES','WHATSAPP',
      'INDICACAO','IMPORTACAO_LSX','VENDEDOR','REVENDA','FRANQUIA') then
    v_channel := private.eva_lead_channel_from_source(o.source, v_utm->>'utm_source', v_utm->>'utm_medium');
  end if;
  if v_channel is null and exists (select 1 from private.eva_clinic_lsx_import_patients p where p.client_id = p_lead_id) then
    v_channel := 'IMPORTACAO_LSX';
  end if;
  v_channel := coalesce(v_channel, case
    when v_kind in ('REVENDA','FRANQUIA','VENDEDOR') and o.id is null then v_kind
    when l.conversation_id is not null then 'WHATSAPP'
    else 'NAO_INFORMADO' end);

  v_cc_code := left(coalesce(nullif(btrim(v_utm->>'cost_center'), ''),
    v_channel || coalesce('/' || nullif(btrim(v_utm->>'utm_campaign'), ''), '')), 120);
  select c.id, c.name into v_cc_id, v_cc_name from private.eva_finance_centers c
    where c.empresa_id = l.empresa_id and c.center_kind = 'cost' and c.active and c.code = v_cc_code;

  select * into prev from public.eva_lead_attribution where lead_id = p_lead_id for update;

  insert into public.eva_lead_attribution as t (lead_id, empresa_id, channel, utm_source, utm_medium, utm_campaign,
    utm_content, utm_term, campaign_id, owner_kind, owner_id, owner, owner_label, generates_commission,
    commission_beneficiary, commission_rule, cost_center_code, cost_center_id, cost_center_name, updated_at)
  values (p_lead_id, l.empresa_id, v_channel,
    left(nullif(btrim(v_utm->>'utm_source'), ''), 200), left(nullif(btrim(v_utm->>'utm_medium'), ''), 200),
    left(nullif(btrim(v_utm->>'utm_campaign'), ''), 200), left(nullif(btrim(v_utm->>'utm_content'), ''), 200),
    left(nullif(btrim(v_utm->>'utm_term'), ''), 200), o.campaign_id,
    v_kind, v_owner_id, v_owner, v_label, v_kind <> 'EVA_INTERNO',
    case when v_kind <> 'EVA_INTERNO' then v_owner end, v_rule, v_cc_code, v_cc_id, v_cc_name, now())
  on conflict (lead_id) do update set empresa_id = excluded.empresa_id, channel = excluded.channel,
    utm_source = excluded.utm_source, utm_medium = excluded.utm_medium, utm_campaign = excluded.utm_campaign,
    utm_content = excluded.utm_content, utm_term = excluded.utm_term, campaign_id = excluded.campaign_id,
    owner_kind = excluded.owner_kind, owner_id = excluded.owner_id, owner = excluded.owner,
    owner_label = excluded.owner_label, generates_commission = excluded.generates_commission,
    commission_beneficiary = excluded.commission_beneficiary, commission_rule = excluded.commission_rule,
    cost_center_code = excluded.cost_center_code, cost_center_id = excluded.cost_center_id,
    cost_center_name = excluded.cost_center_name, updated_at = now();

  if prev.lead_id is not null and prev.owner is distinct from v_owner then
    insert into public.eva_lead_owner_transfers (empresa_id, lead_id, from_owner, to_owner, reason, transferred_by)
    values (l.empresa_id, p_lead_id, prev.owner, v_owner, left(nullif(btrim(p_reason), ''), 500),
      coalesce(p_actor, auth.uid()));
    insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
    values (l.empresa_id, 'client', p_lead_id, 'lead.owner_changed',
      jsonb_build_object('empresa_id', l.empresa_id, 'lead_id', p_lead_id, 'from_owner', prev.owner,
        'to_owner', v_owner, 'actor', coalesce(p_actor, auth.uid()), 'source', 'eva_lead_attribution',
        'external_effects', false),
      coalesce(p_actor, auth.uid()));
  end if;
end;
$$;
revoke all on function private.eva_lead_attribution_refresh(uuid, uuid, text) from public, anon, authenticated, service_role;

create function private.eva_lead_attribution_from_lead() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if current_setting('eva.lead_owner_transfer', true) = 'on' then return null; end if;
  perform private.eva_lead_attribution_refresh(new.id, auth.uid(),
    case when tg_op = 'UPDATE' then 'vendedor_do_lead_alterado' end);
  return null;
end;
$$;
create function private.eva_lead_attribution_from_origin() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if current_setting('eva.lead_owner_transfer', true) = 'on' then return null; end if;
  perform private.eva_lead_attribution_refresh(new.lead_id);
  return null;
end;
$$;
create function private.eva_lead_attribution_from_assignment() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if current_setting('eva.lead_owner_transfer', true) = 'on' then return null; end if;
  if tg_op = 'DELETE' then
    perform private.eva_lead_attribution_refresh(old.lead_id, auth.uid(), 'atribuicao_removida');
  else
    perform private.eva_lead_attribution_refresh(new.lead_id, coalesce(auth.uid(), new.assigned_by), new.reason);
  end if;
  return null;
end;
$$;
create function private.eva_lead_attribution_from_lsx_import() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if current_setting('eva.lead_owner_transfer', true) = 'on' then return null; end if;
  if new.client_id is not null then perform private.eva_lead_attribution_refresh(new.client_id); end if;
  return null;
end;
$$;
create function private.eva_lead_attribution_from_center() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.eva_lead_attribution t set cost_center_id = c.id, cost_center_name = c.name, updated_at = now()
    from (select new.id, new.name where new.center_kind = 'cost' and new.active) c
    where t.empresa_id = new.empresa_id and t.cost_center_code = new.code;
  update public.eva_lead_attribution t set cost_center_id = null, cost_center_name = null, updated_at = now()
    where t.cost_center_id = new.id and (new.center_kind <> 'cost' or not new.active or t.cost_center_code <> new.code);
  return null;
end;
$$;
revoke all on function private.eva_lead_attribution_from_lead() from public, anon, authenticated, service_role;
revoke all on function private.eva_lead_attribution_from_origin() from public, anon, authenticated, service_role;
revoke all on function private.eva_lead_attribution_from_assignment() from public, anon, authenticated, service_role;
revoke all on function private.eva_lead_attribution_from_lsx_import() from public, anon, authenticated, service_role;
revoke all on function private.eva_lead_attribution_from_center() from public, anon, authenticated, service_role;
create function private.eva_lead_attribution_cleanup() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.eva_lead_attribution where lead_id = old.id;
  delete from public.eva_lead_owner_transfers where lead_id = old.id;
  return null;
end;
$$;
revoke all on function private.eva_lead_attribution_cleanup() from public, anon, authenticated, service_role;

create trigger eva_lead_attribution_sync after insert or update of assigned_seller_id, conversation_id, empresa_id
  on public.crm_leads for each row execute function private.eva_lead_attribution_from_lead();
create trigger eva_lead_attribution_cleanup after delete
  on public.crm_leads for each row execute function private.eva_lead_attribution_cleanup();
create trigger eva_lead_attribution_sync after insert or update of source, campaign_id, attribution, lead_id
  on public.crm_lead_origins for each row execute function private.eva_lead_attribution_from_origin();
create trigger eva_lead_attribution_sync after insert or update or delete
  on private.eva_lead_commercial_assignments for each row execute function private.eva_lead_attribution_from_assignment();
create trigger eva_lead_attribution_sync after insert or update of client_id
  on private.eva_clinic_lsx_import_patients for each row execute function private.eva_lead_attribution_from_lsx_import();
create trigger eva_lead_attribution_sync after insert or update of code, name, center_kind, active
  on private.eva_finance_centers for each row execute function private.eva_lead_attribution_from_center();

-- Troca de dono pela Diretoria (repasse para Eva, vendedor, revenda ou franquia). DEFINER porque
-- grava em private.eva_lead_commercial_assignments; só o C-Level dono ou um admin ativo da empresa
-- do lead; motivo obrigatório. Mantém crm_leads.assigned_seller_id coerente com o dono
-- (VENDEDOR:<id> = esse vendedor, que precisa estar no pipeline do lead; revenda/franquia = o
-- responsável da unidade quando ele está no pipeline, senão nenhum; Eva = nenhum).
-- Os gatilhos ficam suspensos durante a troca e o refresh roda uma vez: um repasse = um registro.
create function public.eva_lead_owner_transfer(p_lead_id uuid, p_to_owner text, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  l public.crm_leads;
  u private.eva_business_units;
  v_kind text := split_part(coalesce(p_to_owner, ''), ':', 1);
  v_target uuid;
  v_seller uuid;
  v_from text;
  v_to text;
begin
  if v_actor is null then raise exception 'lead_owner_transfer_forbidden' using errcode = '42501'; end if;
  select * into l from public.crm_leads where id = p_lead_id;
  if not found then raise exception 'lead_not_found' using errcode = 'P0002'; end if;
  if not (private.eva_profile_is_active(v_actor) and (private.eva_is_c_level_owner(v_actor) or exists (
      select 1 from public.crm_empresa_members m where m.empresa_id = l.empresa_id and m.user_id = v_actor
        and m.active and m.role = 'admin'))) then
    raise exception 'lead_owner_transfer_forbidden' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'lead_owner_transfer_reason_required' using errcode = '22023';
  end if;
  if not (p_to_owner = 'EVA_INTERNO' or p_to_owner ~
      '^(VENDEDOR|REVENDA|FRANQUIA):[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
    raise exception 'lead_owner_invalid' using errcode = '22023';
  end if;
  if v_kind <> 'EVA_INTERNO' then v_target := split_part(p_to_owner, ':', 2)::uuid; end if;

  if v_kind = 'VENDEDOR' then
    if not exists (select 1 from public.crm_empresa_members m where m.empresa_id = l.empresa_id
        and m.user_id = v_target and m.active) then
      raise exception 'lead_owner_seller_not_member' using errcode = '22023';
    end if;
    if l.pipeline_id is not null and not exists (select 1 from public.pipeline_sellers ps
        where ps.pipeline_id = l.pipeline_id and ps.seller_id = v_target) then
      raise exception 'lead_owner_seller_not_in_pipeline' using errcode = '22023';
    end if;
    v_seller := v_target;
  elsif v_kind in ('REVENDA','FRANQUIA') then
    select * into u from private.eva_business_units where id = v_target and empresa_id = l.empresa_id and active;
    if u.id is null or u.unit_type = 'corporate_owned' or (v_kind = 'REVENDA') <> (u.unit_type = 'franchise_external') then
      raise exception 'lead_owner_unit_invalid' using errcode = '22023';
    end if;
    v_seller := coalesce(u.franchise_owner_user_id, u.supervisor_user_id);
    if v_seller is null then raise exception 'lead_owner_unit_without_manager' using errcode = '22023'; end if;
  end if;

  select owner into v_from from public.eva_lead_attribution where lead_id = p_lead_id;
  perform set_config('eva.lead_owner_transfer', 'on', true);
  if v_kind in ('REVENDA','FRANQUIA') then
    insert into private.eva_lead_commercial_assignments
      (empresa_id, lead_id, seller_user_id, franchise_business_unit_id, rule_snapshot, assigned_by, reason, active)
    values (l.empresa_id, p_lead_id, coalesce(u.franchise_owner_user_id, u.supervisor_user_id), u.id, jsonb_build_object('source', 'eva_lead_owner_transfer'),
      v_actor, btrim(p_reason), true)
    on conflict (lead_id) do update set empresa_id = excluded.empresa_id, seller_user_id = excluded.seller_user_id,
      franchise_business_unit_id = excluded.franchise_business_unit_id, rule_snapshot = excluded.rule_snapshot,
      assigned_by = excluded.assigned_by, reason = excluded.reason, active = true, updated_at = now();
  else
    update private.eva_lead_commercial_assignments set active = false, updated_at = now()
      where lead_id = p_lead_id and active;
  end if;
  -- crm_leads_assigned_pipeline_seller_fkey: só quem está no pipeline do lead pode ser o vendedor dele.
  if v_kind in ('REVENDA','FRANQUIA') and l.pipeline_id is not null and not exists (select 1
      from public.pipeline_sellers ps where ps.pipeline_id = l.pipeline_id and ps.seller_id = v_seller) then
    v_seller := null;
  end if;
  update public.crm_leads set assigned_seller_id = v_seller, updated_at = now()
    where id = p_lead_id and assigned_seller_id is distinct from v_seller;
  perform set_config('eva.lead_owner_transfer', 'off', true);
  perform private.eva_lead_attribution_refresh(p_lead_id, v_actor, btrim(p_reason));
  select owner into v_to from public.eva_lead_attribution where lead_id = p_lead_id;
  return jsonb_build_object('leadId', p_lead_id, 'fromOwner', v_from, 'toOwner', v_to,
    'changed', v_from is distinct from v_to, 'externalEffects', false);
end;
$$;
revoke all on function public.eva_lead_owner_transfer(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_lead_owner_transfer(uuid, text, text) to authenticated;

-- Backfill (produção 26/10: 53 leads). Primeira gravação não é repasse.
select private.eva_lead_attribution_refresh(l.id) from public.crm_leads l;
