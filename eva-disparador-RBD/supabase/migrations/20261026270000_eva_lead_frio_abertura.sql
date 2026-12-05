-- eva_lead_frio_abertura_20261026: abordagem da Eva para o lead que chega de anúncio ou
-- landing page (frio, pediu a consulta grátis numa página). Tudo atrás da flag
-- eva.ad_lead_approach (OFF) e do liga/desliga por campanha (OFF por padrão).
--
-- 1. public.eva_ad_lead_campaigns: liga/desliga por campanha, com o nome que o cliente vê e a
--    oferta da página. Campanha desconhecida ou desligada não recebe abertura.
-- 2. public.eva_ad_lead_openings: uma linha por conversa de lead de anúncio, com a variação
--    sorteada (A/B/C) e o motivo de pulo. É o registro do teste A/B; o resultado vem de
--    public.conversation_outcomes (#767), medido em vendas.
-- 3. public.eva_ad_lead_opening_register (service_role): a captação chama depois de criar a
--    conversa. Idempotente por conversa. Pula quem já é cliente, CANCELADO e opt-out.
-- 4. Motor de follow-up (#769/#790) ganha três toques: ad_lead_opener (1ª mensagem por template,
--    sem LLM, uma variação por passo), ad_lead_no_reply (15 min, 2 h e 24 h) e
--    ad_lead_plan_offer (oferta do plano depois da primeira consulta). O lead_no_reply genérico
--    não toca essas conversas enquanto a flag está ligada.
-- 5. public.eva_ad_lead_context (service_role): process-message lê a campanha, a variação, o
--    status do cliente e se a consulta grátis já foi feita, para seguir o roteiro curto.
-- 6. public.eva_ad_lead_variant_results (SECURITY INVOKER, RLS): conversas, respostas e vendas
--    por variação e campanha.
--
-- Status do cliente: usa public.eva_client_status (contrato da coordenação, frente cortesia)
-- quando ele existir; até lá, os contratos financeiros pelo telefone. Não toca provedor, segredo
-- nem Edge Function; nenhum dado existente muda.

begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.ad_lead_approach',
  false,
  jsonb_build_object(
    'description', 'Abertura por template, roteiro curto e follow-up 15 min/2 h/24 h para lead de anúncio ou landing page.',
    'release', 'eva_lead_frio_abertura_20261026'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Campanhas (liga/desliga) ──────────────────────────────────────────────────────────
create table if not exists public.eva_ad_lead_campaigns (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  campaign_key text not null check (campaign_key ~ '^[a-z0-9][a-z0-9_.:-]{0,79}$'),
  enabled boolean not null default false,
  label text not null check (length(btrim(label)) between 2 and 80),
  offer text not null default 'sua consulta grátis' check (length(btrim(offer)) between 2 and 120),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  primary key (empresa_id, campaign_key)
);

-- ── 3. Aberturas (variação por conversa) ─────────────────────────────────────────────────
create table if not exists public.eva_ad_lead_openings (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  conversation_id uuid not null unique references public.conversations(id) on delete cascade,
  lead_id uuid references public.crm_leads(id) on delete set null,
  source text not null check (source in ('meta_ads','google_ads','landing_page','outro')),
  campaign_key text not null,
  variant integer check (variant between 1 and 5),
  status text not null check (status in
    ('PENDING','CAMPAIGN_OFF','SKIPPED_CLIENT','SKIPPED_CANCELLED','SKIPPED_OPTOUT','SKIPPED_NO_TEMPLATE')),
  client_status text,
  created_at timestamptz not null default now()
);
create index if not exists eva_ad_lead_openings_empresa_idx
  on public.eva_ad_lead_openings (empresa_id, created_at desc);
create index if not exists eva_ad_lead_openings_lead_idx
  on public.eva_ad_lead_openings (lead_id) where lead_id is not null;

alter table public.eva_ad_lead_campaigns enable row level security;
alter table public.eva_ad_lead_openings enable row level security;
revoke all on table public.eva_ad_lead_campaigns, public.eva_ad_lead_openings
  from public, anon, authenticated;
grant select, insert, update on table public.eva_ad_lead_campaigns to authenticated;
grant select on table public.eva_ad_lead_openings to authenticated;
grant select, insert, update on table public.eva_ad_lead_campaigns, public.eva_ad_lead_openings
  to service_role;

create policy eva_ad_lead_campaigns_member_select on public.eva_ad_lead_campaigns
  for select to authenticated
  using (exists (select 1 from public.crm_empresa_members m
                  where m.empresa_id = eva_ad_lead_campaigns.empresa_id
                    and m.user_id = (select auth.uid()) and m.active
                    and m.role in ('admin','operator')));
create policy eva_ad_lead_campaigns_admin_insert on public.eva_ad_lead_campaigns
  for insert to authenticated
  with check (exists (select 1 from public.crm_empresa_members m
                       where m.empresa_id = eva_ad_lead_campaigns.empresa_id
                         and m.user_id = (select auth.uid()) and m.active and m.role = 'admin'));
create policy eva_ad_lead_campaigns_admin_update on public.eva_ad_lead_campaigns
  for update to authenticated
  using (exists (select 1 from public.crm_empresa_members m
                  where m.empresa_id = eva_ad_lead_campaigns.empresa_id
                    and m.user_id = (select auth.uid()) and m.active and m.role = 'admin'))
  with check (exists (select 1 from public.crm_empresa_members m
                       where m.empresa_id = eva_ad_lead_campaigns.empresa_id
                         and m.user_id = (select auth.uid()) and m.active and m.role = 'admin'));
create policy eva_ad_lead_openings_member_select on public.eva_ad_lead_openings
  for select to authenticated
  using (exists (select 1 from public.crm_empresa_members m
                  where m.empresa_id = eva_ad_lead_openings.empresa_id
                    and m.user_id = (select auth.uid()) and m.active
                    and m.role in ('admin','operator')));
create policy eva_patient_auth_lock on public.eva_ad_lead_campaigns
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_ad_lead_openings
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_ad_lead_campaigns_service_all on public.eva_ad_lead_campaigns
  for all to service_role using (true) with check (true);
create policy eva_ad_lead_openings_service_all on public.eva_ad_lead_openings
  for all to service_role using (true) with check (true);

-- Liga/desliga a campanha (o admin da empresa; a RLS decide).
create or replace function public.eva_ad_lead_campaign_set(
  p_empresa uuid, p_campaign_key text, p_enabled boolean, p_label text, p_offer text default null
) returns void
language sql
security invoker
set search_path = pg_catalog, public
as $$
  insert into public.eva_ad_lead_campaigns as c
    (empresa_id, campaign_key, enabled, label, offer, updated_at, updated_by)
  values (p_empresa, lower(btrim(p_campaign_key)), coalesce(p_enabled, false), btrim(p_label),
          coalesce(nullif(btrim(p_offer), ''), 'sua consulta grátis'), now(), auth.uid())
  on conflict (empresa_id, campaign_key) do update
    set enabled = excluded.enabled, label = excluded.label, offer = excluded.offer,
        updated_at = now(), updated_by = excluded.updated_by;
$$;
revoke all on function public.eva_ad_lead_campaign_set(uuid, text, boolean, text, text) from public, anon;
grant execute on function public.eva_ad_lead_campaign_set(uuid, text, boolean, text, text)
  to authenticated, service_role;

-- ── 4. Status do cliente pelo telefone (adaptador) ───────────────────────────────────────
-- public.eva_client_status é a fonte única (contrato da coordenação); enquanto ela não está
-- no banco, os contratos financeiros respondem. Precedência do contrato:
-- CANCELADO > SUSPENSO > INADIMPLENTE > PAGANTE > DEPENDENTE > CORTESIA > DEGUSTACAO > OPORTUNIDADE.
-- OPORTUNIDADE (degustação ou cortesia que acabou sem pagamento) volta a ser abordável e recebe
-- a oferta do plano; CANCELADO é só quem tinha plano pago e cancelou.
create or replace function private.eva_ad_lead_client_status(p_empresa uuid, p_phone text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tail text := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 8);
  v_ids uuid[];
  v_status text;
begin
  if length(v_tail) < 8 then return null; end if;
  select array_agg(x.id) into v_ids from (
    select l.id from public.crm_leads l
     where l.empresa_id = p_empresa
       and right(regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g'), 8) = v_tail
    union
    select cu.id from public.eva_finance_customers cu
     where cu.empresa_id = p_empresa
       and right(regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g'), 8) = v_tail
  ) x;
  if v_ids is null then return null; end if;

  if to_regprocedure('public.eva_client_status(uuid,uuid[])') is not null then
    execute $q$
      select s.status from public.eva_client_status($1, $2) s
       order by array_position(array['CANCELADO','SUSPENSO','INADIMPLENTE','PAGANTE',
                                     'DEPENDENTE','CORTESIA','DEGUSTACAO','OPORTUNIDADE'], s.status) nulls last
       limit 1 $q$
      into v_status using p_empresa, v_ids;
    return v_status;
  end if;

  select case
           when bool_or(k.status = 'active') then 'PAGANTE'
           when bool_or(k.status = 'suspended') then 'SUSPENSO'
           when bool_or(k.status = 'cancelled') then 'CANCELADO'
         end
    into v_status
    from public.eva_finance_contracts k
   where k.empresa_id = p_empresa and k.customer_id = any (v_ids)
     and k.status in ('active','suspended','cancelled');
  return v_status;
end $$;
revoke all on function private.eva_ad_lead_client_status(uuid, text) from public, anon, authenticated;
grant execute on function private.eva_ad_lead_client_status(uuid, text) to service_role;

-- Primeira consulta feita depois da abertura: recibo FINISHED da clínica (pronto atendimento,
-- inclusive a degustação) ou agendamento concluído, pelo telefone (últimos 8 dígitos).
create or replace function private.eva_ad_lead_first_consultation_at(
  p_empresa uuid, p_phone text, p_since timestamptz
) returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  with tail as (select right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 8) as t)
  select least(
    (select min(r.ended_at) from private.eva_clinic_consultation_terminal_receipts r
       join public.crm_leads l on l.id = r.client_id
      where r.empresa_id = p_empresa and r.status = 'FINISHED' and r.ended_at >= p_since
        and length((select t from tail)) = 8
        and right(regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g'), 8) = (select t from tail)),
    (select min(a.start_time) from public.appointments a
      where a.status = 'completed' and a.start_time >= p_since
        and length((select t from tail)) = 8
        and right(regexp_replace(a.contact_number, '\D', '', 'g'), 8) = (select t from tail)));
$$;
revoke all on function private.eva_ad_lead_first_consultation_at(uuid, text, timestamptz)
  from public, anon, authenticated;
grant execute on function private.eva_ad_lead_first_consultation_at(uuid, text, timestamptz) to service_role;

-- ── 5. Registro da abertura (chamado pela captação) ──────────────────────────────────────
-- SECURITY DEFINER: lê flags e templates em private. Só service_role (corpo e GRANT).
create or replace function public.eva_ad_lead_opening_register(
  p_conversation uuid, p_source text, p_campaign_key text, p_lead uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv record;
  v_campaign public.eva_ad_lead_campaigns%rowtype;
  v_existing public.eva_ad_lead_openings%rowtype;
  v_status text := 'PENDING';
  v_client text;
  v_variants integer[];
  v_variant integer;
  v_key text := lower(btrim(coalesce(p_campaign_key, '')));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'ad_lead_opening_denied' using errcode = '42501';
  end if;
  select c.id, c.empresa_id, c.contact_number into v_conv
    from public.conversations c where c.id = p_conversation;
  if v_conv.id is null or v_conv.empresa_id is null then
    raise exception 'ad_lead_conversation_not_found' using errcode = 'P0002';
  end if;
  if not private.eva_chips_flag(v_conv.empresa_id, 'eva.ad_lead_approach') then
    return jsonb_build_object('status', 'FLAG_OFF');
  end if;

  select * into v_existing from public.eva_ad_lead_openings o where o.conversation_id = p_conversation;
  if v_existing.id is not null then
    return jsonb_build_object('status', v_existing.status, 'variant', v_existing.variant,
                              'opening_id', v_existing.id, 'duplicate', true);
  end if;

  select * into v_campaign from public.eva_ad_lead_campaigns c
   where c.empresa_id = v_conv.empresa_id and c.campaign_key = v_key;
  v_client := private.eva_ad_lead_client_status(v_conv.empresa_id, v_conv.contact_number);

  if v_campaign.campaign_key is null or not v_campaign.enabled then
    v_status := 'CAMPAIGN_OFF';
  elsif v_client = 'CANCELADO' then
    v_status := 'SKIPPED_CANCELLED';
  elsif v_client is not null and v_client not in ('DEGUSTACAO','OPORTUNIDADE') then
    v_status := 'SKIPPED_CLIENT';
  elsif exists (select 1 from public.crm_contact_suppressions s
                  join public.crm_leads l on l.id = s.lead_id
                 where s.empresa_id = v_conv.empresa_id and s.active
                   and s.channel in ('whatsapp','all')
                   and right(regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g'), 8)
                     = right(regexp_replace(coalesce(v_conv.contact_number, ''), '\D', '', 'g'), 8)) then
    v_status := 'SKIPPED_OPTOUT';
  end if;

  if v_status = 'PENDING' then
    select array_agg(t.step_no order by t.step_no) into v_variants
      from (select distinct on (t.step_no) t.step_no, t.active
              from private.eva_followup_templates t
             where t.touch_kind = 'ad_lead_opener'
               and (t.empresa_id = v_conv.empresa_id or t.empresa_id is null)
             order by t.step_no, t.empresa_id nulls last) t
     where t.active;
    if coalesce(cardinality(v_variants), 0) = 0 then
      v_status := 'SKIPPED_NO_TEMPLATE';
    else
      v_variant := v_variants[1 + mod(abs(hashtext(p_conversation::text)::bigint), cardinality(v_variants))::integer];
    end if;
  end if;

  insert into public.eva_ad_lead_openings
    (empresa_id, conversation_id, lead_id, source, campaign_key, variant, status, client_status)
  values (v_conv.empresa_id, p_conversation, p_lead,
          case when p_source in ('meta_ads','google_ads','landing_page') then p_source else 'outro' end,
          coalesce(nullif(v_key, ''), 'sem_campanha'), v_variant, v_status, v_client)
  returning * into v_existing;
  return jsonb_build_object('status', v_status, 'variant', v_variant, 'opening_id', v_existing.id,
                            'duplicate', false);
end $$;
revoke all on function public.eva_ad_lead_opening_register(uuid, text, text, uuid) from public, anon, authenticated;
grant execute on function public.eva_ad_lead_opening_register(uuid, text, text, uuid) to service_role;

-- ── 6. Contexto para o roteiro (process-message) ─────────────────────────────────────────
create or replace function public.eva_ad_lead_context(p_conversation uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v record;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'ad_lead_context_denied' using errcode = '42501';
  end if;
  select o.id, o.empresa_id, o.source, o.campaign_key, o.variant, o.status, o.created_at,
         c.contact_number, cp.label, cp.offer
    into v
    from public.eva_ad_lead_openings o
    join public.conversations c on c.id = o.conversation_id
    left join public.eva_ad_lead_campaigns cp
      on cp.empresa_id = o.empresa_id and cp.campaign_key = o.campaign_key
   where o.conversation_id = p_conversation;
  if v.id is null or not private.eva_chips_flag(v.empresa_id, 'eva.ad_lead_approach') then
    return null;
  end if;
  return jsonb_build_object(
    'source', v.source,
    'campaign', coalesce(v.label, v.campaign_key),
    'offer', coalesce(v.offer, 'sua consulta grátis'),
    'variant', v.variant,
    'status', v.status,
    'client_status', private.eva_ad_lead_client_status(v.empresa_id, v.contact_number),
    'trial_used',
      private.eva_ad_lead_first_consultation_at(v.empresa_id, v.contact_number, v.created_at) is not null);
end $$;
revoke all on function public.eva_ad_lead_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_ad_lead_context(uuid) to service_role;

-- ── 7. Follow-up: novos toques, passos 15 min / 2 h / 24 h, textos ───────────────────────
alter table private.eva_followup_templates
  drop constraint if exists eva_followup_templates_touch_kind_check;
alter table private.eva_followup_templates
  add constraint eva_followup_templates_touch_kind_check check (touch_kind in
    ('lead_no_reply','proposal_pending','signup_incomplete','payment_abandoned',
     'ad_lead_opener','ad_lead_no_reply','ad_lead_plan_offer'));
alter table private.eva_followup_settings
  add column if not exists ad_lead_steps_minutes integer[] not null default '{15,120,1440}'
    check (cardinality(ad_lead_steps_minutes) between 1 and 5 and 1 <= all (ad_lead_steps_minutes));

-- Variáveis: {{nome}}, {{campanha}} (nome da campanha para o cliente) e {{oferta}}.
-- ad_lead_opener: cada passo é uma variação do teste A/B (1 = A, 2 = B, 3 = C).
insert into private.eva_followup_templates (empresa_id, touch_kind, step_no, body) values
  (null, 'ad_lead_opener', 1, 'Oi{{nome}}, vi que você pediu {{oferta}} em {{campanha}}. Ainda tem interesse? Te mando o link para fazer a primeira consulta grátis, sem compromisso.'),
  (null, 'ad_lead_opener', 2, 'Oi{{nome}}! Aqui é a Eva, da MobiMedical 😊 Recebi seu pedido de {{oferta}} ({{campanha}}). Posso te mandar o link da sua primeira consulta grátis com médico por vídeo?'),
  (null, 'ad_lead_opener', 3, 'Oi{{nome}}, tudo bem? Sou a Eva, da MobiMedical. Você pediu {{oferta}} em {{campanha}}: a primeira consulta é grátis e por vídeo, sem sair de casa. Quer que eu mande o link?'),
  (null, 'ad_lead_no_reply', 1, 'Oi{{nome}}, conseguiu ver minha mensagem? É só responder "sim" que eu te mando o link da consulta grátis.'),
  (null, 'ad_lead_no_reply', 2, 'Oi{{nome}}! Sua primeira consulta com médico por vídeo é grátis e sem compromisso. Quer o link?'),
  (null, 'ad_lead_no_reply', 3, 'Oi{{nome}}! Vou deixar sua consulta grátis guardada por aqui. Quando quiser, responda "quero" que eu mando o link. Se não quiser mais mensagens, responda SAIR.'),
  (null, 'ad_lead_plan_offer', 1, 'Oi{{nome}}! Como foi a sua consulta grátis? Para ter médico 24 horas sempre que precisar, você pode assinar o plano pelo portal. Quer que eu te mande o link?')
on conflict (empresa_id, touch_kind, step_no) do nothing;

create or replace function public.eva_followup_candidates(p_limit integer default 50)
returns table (
  touch_kind text, step_no integer, subject_ref text, tenant_id uuid, conv_id uuid,
  anchor_ts timestamptz, body_template text, vars jsonb
)
language plpgsql stable security definer set search_path = '' as $$
declare
  s record;
  v_local timestamp;
  v_ad boolean;
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  for s in select * from private.eva_followup_settings st where st.enabled loop
    v_local := now() at time zone s.timezone;
    continue when not (extract(isodow from v_local)::integer = any (s.business_days))
      or v_local::time < s.business_start or v_local::time >= s.business_end;
    v_ad := private.eva_chips_flag(s.empresa_id, 'eva.ad_lead_approach');

    return query
    with eligible as (
      select c.id, c.contact_name, c.contact_number,
             regexp_replace(c.contact_number, '\D', '', 'g') as digits,
             o.id as opening_id, o.variant, o.status as opening_status, o.created_at as opened_at,
             cp.label as campaign_label, cp.offer as campaign_offer,
             coalesce(cp.enabled, false) as campaign_enabled,
             -- o intervalo mínimo vale para os toques genéricos; o lead de anúncio segue os
             -- próprios passos (15 min ficaria preso nos 45 min padrão)
             not exists (select 1 from private.eva_followup_touches t
                          where t.conversation_id = c.id and t.status in ('CLAIMED','SENT')
                            and t.created_at > now() - make_interval(mins => s.min_gap_minutes)) as gap_ok
      from public.conversations c
      left join public.eva_ad_lead_openings o on v_ad and o.conversation_id = c.id
      left join public.eva_ad_lead_campaigns cp
        on cp.empresa_id = o.empresa_id and cp.campaign_key = o.campaign_key
      where c.empresa_id = s.empresa_id
        and c.status = 'active' and not c.agent_paused
        and c.device_id is not null and c.archived_at is null
        and coalesce(c.last_message_at, c.created_at) > now() - interval '10 days'
        and (select count(*) from private.eva_followup_touches t
              where t.conversation_id = c.id and t.status in ('CLAIMED','SENT')
                and t.created_at > now() - interval '30 days') < s.max_touches
    ), ad as (
      -- conversa de lead de anúncio ainda dentro do roteiro: campanha ligada e quem não é
      -- cliente pagante; CANCELADO não recebe nada (contrato da coordenação)
      select e.*, private.eva_ad_lead_client_status(s.empresa_id, e.contact_number) as client_status
      from eligible e
      where e.opening_id is not null and e.opening_status = 'PENDING' and e.campaign_enabled
    ), raw as (
      -- lead sem resposta: a última mensagem é nossa; a âncora é a última fala do cliente
      select 'lead_no_reply'::text as k, d.done + 1 as stp, e.id::text as subj, e.id as cid,
             a.anchor as anc, e.contact_name as nm, null::text as lnk, null::jsonb as ext
      from eligible e
      cross join lateral (select m.role from public.messages m
                           where m.conversation_id = e.id order by m.created_at desc limit 1) lm
      cross join lateral (select coalesce(max(m.created_at) filter (where m.role = 'user'),
                                          (select c2.created_at from public.conversations c2 where c2.id = e.id)) as anchor,
                                 count(*) filter (where m.role = 'assistant') as n_ass
                            from public.messages m where m.conversation_id = e.id) a
      cross join lateral (select count(*)::integer as done from private.eva_followup_touches t
                           where t.conversation_id = e.id and t.touch_kind = 'lead_no_reply'
                             and t.anchor_at = a.anchor and t.status in ('CLAIMED','SENT')) d
      where not coalesce((e.opening_status = 'PENDING' and e.campaign_enabled)
                         or e.opening_status = 'SKIPPED_CANCELLED', false)
        and e.gap_ok and lm.role = 'assistant' and a.n_ass > 0
        and d.done < cardinality(s.lead_steps_minutes)
        and now() >= a.anchor + make_interval(mins => s.lead_steps_minutes[d.done + 1])
        and a.anchor > now() - interval '5 days'
      union all
      -- proposta enviada e não aceita
      select 'proposal_pending', d.done + 1, p.id::text, e.id, p.sent_at, e.contact_name, null, null
      from private.eva_sales_proposals p
      join public.crm_leads l on l.id = p.lead_id
      join eligible e on e.digits = regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g')
                      and e.digits <> ''
      cross join lateral (select count(*)::integer as done from private.eva_followup_touches t
                           where t.touch_kind = 'proposal_pending' and t.subject_ref = p.id::text
                             and t.anchor_at = p.sent_at and t.status in ('CLAIMED','SENT')) d
      where e.gap_ok and p.empresa_id = s.empresa_id and p.status = 'SENT'
        and p.valid_until >= (now() at time zone s.timezone)::date
        and d.done < cardinality(s.proposal_steps_minutes)
        and now() >= p.sent_at + make_interval(mins => s.proposal_steps_minutes[d.done + 1])
      union all
      -- cadastro no portal iniciado e não concluído (o telefone só existe no desafio até ele expirar)
      select 'signup_incomplete', 1, ch.id::text, e.id, ch.created_at, e.contact_name, null, null
      from private.eva_patient_self_registration_challenges ch
      join eligible e on e.digits = regexp_replace(coalesce(ch.phone, ''), '\D', '', 'g') and e.digits <> ''
      where e.gap_ok and ch.route_empresa_id = s.empresa_id
        and ch.status in ('OTP_DELIVERED','VERIFIED') and ch.completed_at is null
        and ch.created_at < now() - make_interval(mins => s.signup_delay_minutes)
        and not exists (select 1 from private.eva_followup_touches t
                         where t.touch_kind = 'signup_incomplete' and t.subject_ref = ch.id::text)
      union all
      -- cobrança com link gerado e não paga
      select 'payment_abandoned', 1, pay.id::text, e.id, pay.created_at, e.contact_name, pay.payment_url, null
      from public.eva_finance_payments pay
      join public.eva_finance_installments i on i.id = pay.installment_id
      join public.eva_finance_contracts k on k.id = i.contract_id
      join public.eva_finance_customers cu on cu.id = k.customer_id and cu.empresa_id = pay.empresa_id
      join eligible e on e.digits = regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g') and e.digits <> ''
      where e.gap_ok and pay.empresa_id = s.empresa_id and pay.status = 'pending' and pay.payment_url is not null
        and i.status in ('pending','overdue')
        and pay.created_at < now() - make_interval(mins => s.payment_delay_minutes)
        and pay.created_at > now() - interval '2 days'
        and not exists (select 1 from private.eva_followup_touches t
                         where t.touch_kind = 'payment_abandoned' and t.subject_ref = pay.id::text)
      union all
      -- lead de anúncio: primeira mensagem por template, na variação sorteada no registro
      select 'ad_lead_opener', x.variant, x.opening_id::text, x.id, x.opened_at, x.contact_name, null,
             jsonb_build_object('campanha', coalesce(x.campaign_label, ''), 'oferta', coalesce(x.campaign_offer, ''))
      from ad x
      where x.variant is not null
        and (x.client_status is null or x.client_status = 'DEGUSTACAO')
        and not exists (select 1 from public.messages m where m.conversation_id = x.id)
        and not exists (select 1 from private.eva_followup_touches t
                         where t.touch_kind = 'ad_lead_opener' and t.subject_ref = x.opening_id::text)
        and x.opened_at > now() - interval '2 days'
      union all
      -- lead de anúncio sem resposta: 15 min, 2 h e 24 h depois da última fala nossa sem resposta
      select 'ad_lead_no_reply', d.done + 1, x.opening_id::text, x.id, a.anchor, x.contact_name, null,
             jsonb_build_object('campanha', coalesce(x.campaign_label, ''), 'oferta', coalesce(x.campaign_offer, ''))
      from ad x
      cross join lateral (select m.role from public.messages m
                           where m.conversation_id = x.id order by m.created_at desc limit 1) lm
      cross join lateral (select coalesce(max(m.created_at) filter (where m.role = 'user'), x.opened_at) as anchor
                            from public.messages m where m.conversation_id = x.id) a
      cross join lateral (select count(*)::integer as done from private.eva_followup_touches t
                           where t.conversation_id = x.id and t.touch_kind = 'ad_lead_no_reply'
                             and t.anchor_at = a.anchor and t.status in ('CLAIMED','SENT')) d
      where lm.role = 'assistant'
        and coalesce(x.client_status, '') in ('', 'DEGUSTACAO', 'OPORTUNIDADE')
        and d.done < cardinality(s.ad_lead_steps_minutes)
        and now() >= a.anchor + make_interval(mins => s.ad_lead_steps_minutes[d.done + 1])
        and a.anchor > now() - interval '5 days'
      union all
      -- depois da primeira consulta (grátis), a oferta do plano, uma vez; OPORTUNIDADE (degustação
      -- ou cortesia que acabou sem pagamento) já usou a consulta e recebe a oferta logo
      select 'ad_lead_plan_offer', 1, x.opening_id::text, x.id, ap.start_time, x.contact_name, null,
             jsonb_build_object('campanha', coalesce(x.campaign_label, ''), 'oferta', coalesce(x.campaign_offer, ''))
      from ad x
      cross join lateral (select coalesce(private.eva_ad_lead_first_consultation_at(
                                   s.empresa_id, x.contact_number, x.opened_at),
                                 case when x.client_status = 'OPORTUNIDADE' then x.opened_at end) as start_time) ap
      where ap.start_time > now() - interval '3 days'
        and coalesce(x.client_status, '') in ('', 'DEGUSTACAO', 'OPORTUNIDADE')
        and not exists (select 1 from private.eva_followup_touches t
                         where t.touch_kind = 'ad_lead_plan_offer' and t.subject_ref = x.opening_id::text)
    )
    select r.k, r.stp, r.subj, s.empresa_id, r.cid, r.anc, tpl.body,
           jsonb_build_object(
             'nome', case when nullif(btrim(split_part(coalesce(r.nm, ''), ' ', 1)), '') is null
                          then '' else ' ' || btrim(split_part(r.nm, ' ', 1)) end,
             'link', coalesce(r.lnk, '')) || coalesce(r.ext, '{}'::jsonb)
    from raw r
    cross join lateral (select t.body from private.eva_followup_templates t
                         where t.touch_kind = r.k and t.step_no = r.stp and t.active
                           and (t.empresa_id = s.empresa_id or t.empresa_id is null)
                         order by t.empresa_id nulls last limit 1) tpl
    where not exists (select 1 from private.eva_followup_touches t
                       where t.touch_kind = r.k and t.step_no = r.stp
                         and t.subject_ref = r.subj and t.anchor_at = r.anc)
    order by r.anc
    limit v_limit;
  end loop;
end $$;

-- ── 8. Resultado do teste A/B, medido em vendas (#767) ───────────────────────────────────
create or replace function public.eva_ad_lead_variant_results(
  p_empresa uuid, p_since timestamptz default now() - interval '30 days'
) returns table (
  campaign_key text, source text, variant integer, conversations bigint, replied bigint,
  won bigint, won_amount_cents bigint, win_rate numeric
)
language sql
stable
security invoker
set search_path = pg_catalog, public
as $$
  select o.campaign_key, o.source, o.variant,
         count(*) as conversations,
         count(*) filter (where exists (select 1 from public.messages m
                                         where m.conversation_id = o.conversation_id
                                           and m.role = 'user' and m.created_at >= o.created_at)) as replied,
         count(w.conversation_id) as won,
         coalesce(sum(w.amount_cents), 0)::bigint as won_amount_cents,
         round(count(w.conversation_id)::numeric / nullif(count(*), 0), 4) as win_rate
    from public.eva_ad_lead_openings o
    left join lateral (select oc.conversation_id, oc.amount_cents
                         from public.conversation_outcomes oc
                        where oc.conversation_id = o.conversation_id and oc.outcome = 'won'
                        order by oc.occurred_at limit 1) w on true
   where o.empresa_id = p_empresa and o.status = 'PENDING' and o.created_at >= p_since
   group by o.campaign_key, o.source, o.variant
   order by o.campaign_key, o.source, o.variant;
$$;
revoke all on function public.eva_ad_lead_variant_results(uuid, timestamptz) from public, anon;
grant execute on function public.eva_ad_lead_variant_results(uuid, timestamptz) to authenticated, service_role;

commit;
