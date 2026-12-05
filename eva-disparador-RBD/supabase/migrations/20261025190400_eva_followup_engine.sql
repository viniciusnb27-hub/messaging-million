-- Frente 5: motor de follow-up por template (sem LLM), tudo desligado.
--
-- Quatro tipos de toque, sempre para quem JÁ tem conversa (nunca contato frio):
--   lead_no_reply       lead sem resposta, 1h / 24h / 72h (minutos editáveis)
--   proposal_pending    proposta enviada e não aceita, 24h / 72h
--   signup_incomplete   cadastro no portal iniciado e não concluído
--   payment_abandoned   cobrança Asaas com link gerado e não paga, 30 min
--                       (o link de pagamento não tem rastreio de abertura: o
--                       gatilho é "link gerado e não pago")
-- Regras: settings.enabled nasce false; horário comercial e dias da semana por
-- empresa; teto de toques por conversa em 30 dias e intervalo mínimo entre
-- toques; cada toque é registrado em private.eva_followup_touches (at-most-once:
-- o toque é reservado antes do envio). Opt-out, blacklist, limites e saúde do
-- chip são aplicados pela Edge Function followup-engine / messageDelivery.
-- Nenhuma mensagem, chamada externa ou cobrança é criada aqui.
begin;

create table private.eva_followup_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  enabled boolean not null default false,
  timezone text not null default 'America/Sao_Paulo',
  business_start time not null default '09:00',
  business_end time not null default '19:00',
  business_days integer[] not null default '{1,2,3,4,5,6}',
  max_touches integer not null default 6 check (max_touches between 1 and 20),
  min_gap_minutes integer not null default 45 check (min_gap_minutes between 5 and 1440),
  lead_steps_minutes integer[] not null default '{60,1440,4320}'
    check (cardinality(lead_steps_minutes) between 1 and 5 and 1 <= all (lead_steps_minutes)),
  proposal_steps_minutes integer[] not null default '{1440,4320}'
    check (cardinality(proposal_steps_minutes) between 1 and 5 and 1 <= all (proposal_steps_minutes)),
  signup_delay_minutes integer not null default 3 check (signup_delay_minutes between 1 and 1440),
  payment_delay_minutes integer not null default 30 check (payment_delay_minutes between 5 and 1440),
  updated_at timestamptz not null default now(),
  check (business_start < business_end),
  check (business_days <@ array[1,2,3,4,5,6,7])
);

create table private.eva_followup_templates (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete cascade,
  touch_kind text not null check (touch_kind in
    ('lead_no_reply','proposal_pending','signup_incomplete','payment_abandoned')),
  step_no integer not null check (step_no between 1 and 5),
  body text not null check (length(btrim(body)) between 5 and 900),
  active boolean not null default true,
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id, touch_kind, step_no)
);

create table private.eva_followup_touches (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  touch_kind text not null,
  step_no integer not null,
  subject_ref text not null,
  anchor_at timestamptz not null,
  status text not null default 'CLAIMED' check (status in ('CLAIMED','SENT','FAILED','SKIPPED')),
  reason text,
  created_at timestamptz not null default now(),
  finished_at timestamptz,
  unique (touch_kind, step_no, subject_ref, anchor_at)
);
create index eva_followup_touches_conversation_idx
  on private.eva_followup_touches (conversation_id, created_at desc);
create index eva_followup_touches_empresa_idx
  on private.eva_followup_touches (empresa_id, created_at desc);

alter table private.eva_followup_settings enable row level security;
alter table private.eva_followup_templates enable row level security;
alter table private.eva_followup_touches enable row level security;
revoke all on table private.eva_followup_settings, private.eva_followup_templates,
  private.eva_followup_touches from public, anon, authenticated, service_role;
create policy eva_followup_settings_deny on private.eva_followup_settings using (false);
create policy eva_followup_templates_deny on private.eva_followup_templates using (false);
create policy eva_followup_touches_deny on private.eva_followup_touches using (false);

-- Textos padrão (editáveis por empresa). Variáveis: {{nome}} e {{link}}.
insert into private.eva_followup_templates (empresa_id, touch_kind, step_no, body) values
  (null, 'lead_no_reply', 1, 'Oi{{nome}}! Ficou alguma dúvida sobre a MobiMedical? Posso te explicar em 1 minuto. 😊'),
  (null, 'lead_no_reply', 2, 'Oi{{nome}}, tudo bem? Passando para saber se ainda tem interesse no atendimento médico por vídeo. É só me responder aqui.'),
  (null, 'lead_no_reply', 3, 'Oi{{nome}}! Vou deixar nossa conversa aberta por aqui. Quando quiser conhecer o plano, é só mandar um oi. 🙂'),
  (null, 'proposal_pending', 1, 'Oi{{nome}}! Sua proposta da MobiMedical continua válida. Quer que eu tire alguma dúvida antes de você aceitar?'),
  (null, 'proposal_pending', 2, 'Oi{{nome}}, sua proposta está perto de vencer. Posso te ajudar a concluir? É rápido.'),
  (null, 'signup_incomplete', 1, 'Oi{{nome}}! Vi que seu cadastro no portal ficou pela metade. Quer ajuda para terminar? Leva poucos minutos.'),
  (null, 'payment_abandoned', 1, 'Oi{{nome}}! Seu link de pagamento ainda está aberto: {{link}}. Se tiver qualquer dificuldade com o PIX, me avise que eu ajudo.');

insert into private.eva_followup_settings (empresa_id)
select id from public.crm_empresas where id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'
on conflict do nothing;

-- Quais empresas usam o motor novo (o followup-cron legado pula essas).
create function public.eva_followup_engine_enabled_empresas()
returns uuid[] language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  return coalesce((select array_agg(s.empresa_id) from private.eva_followup_settings s where s.enabled), '{}');
end $$;

-- Toques devidos agora. SECURITY DEFINER porque lê tabelas private; só service_role.
create function public.eva_followup_candidates(p_limit integer default 50)
returns table (
  touch_kind text, step_no integer, subject_ref text, tenant_id uuid, conv_id uuid,
  anchor_ts timestamptz, body_template text, vars jsonb
)
language plpgsql stable security definer set search_path = '' as $$
declare
  s record;
  v_local timestamp;
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  for s in select * from private.eva_followup_settings st where st.enabled loop
    v_local := now() at time zone s.timezone;
    continue when not (extract(isodow from v_local)::integer = any (s.business_days))
      or v_local::time < s.business_start or v_local::time >= s.business_end;

    return query
    with eligible as (
      select c.id, c.contact_name, c.contact_number,
             regexp_replace(c.contact_number, '\D', '', 'g') as digits
      from public.conversations c
      where c.empresa_id = s.empresa_id
        and c.status = 'active' and not c.agent_paused
        and c.device_id is not null and c.archived_at is null
        and c.last_message_at > now() - interval '10 days'
        and (select count(*) from private.eva_followup_touches t
              where t.conversation_id = c.id and t.status in ('CLAIMED','SENT')
                and t.created_at > now() - interval '30 days') < s.max_touches
        and not exists (select 1 from private.eva_followup_touches t
              where t.conversation_id = c.id and t.status in ('CLAIMED','SENT')
                and t.created_at > now() - make_interval(mins => s.min_gap_minutes))
    ), raw as (
      -- lead sem resposta: a última mensagem é nossa; a âncora é a última fala do cliente
      select 'lead_no_reply'::text as k, d.done + 1 as stp, e.id::text as subj, e.id as cid,
             a.anchor as anc, e.contact_name as nm, null::text as lnk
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
      where lm.role = 'assistant' and a.n_ass > 0
        and d.done < cardinality(s.lead_steps_minutes)
        and now() >= a.anchor + make_interval(mins => s.lead_steps_minutes[d.done + 1])
        and a.anchor > now() - interval '5 days'
      union all
      -- proposta enviada e não aceita
      select 'proposal_pending', d.done + 1, p.id::text, e.id, p.sent_at, e.contact_name, null
      from private.eva_sales_proposals p
      join public.crm_leads l on l.id = p.lead_id
      join eligible e on e.digits = regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g')
                      and e.digits <> ''
      cross join lateral (select count(*)::integer as done from private.eva_followup_touches t
                           where t.touch_kind = 'proposal_pending' and t.subject_ref = p.id::text
                             and t.anchor_at = p.sent_at and t.status in ('CLAIMED','SENT')) d
      where p.empresa_id = s.empresa_id and p.status = 'SENT'
        and p.valid_until >= (now() at time zone s.timezone)::date
        and d.done < cardinality(s.proposal_steps_minutes)
        and now() >= p.sent_at + make_interval(mins => s.proposal_steps_minutes[d.done + 1])
      union all
      -- cadastro no portal iniciado e não concluído (o telefone só existe no desafio até ele expirar)
      select 'signup_incomplete', 1, ch.id::text, e.id, ch.created_at, e.contact_name, null
      from private.eva_patient_self_registration_challenges ch
      join eligible e on e.digits = regexp_replace(coalesce(ch.phone, ''), '\D', '', 'g') and e.digits <> ''
      where ch.route_empresa_id = s.empresa_id
        and ch.status in ('OTP_DELIVERED','VERIFIED') and ch.completed_at is null
        and ch.created_at < now() - make_interval(mins => s.signup_delay_minutes)
        and not exists (select 1 from private.eva_followup_touches t
                         where t.touch_kind = 'signup_incomplete' and t.subject_ref = ch.id::text)
      union all
      -- cobrança com link gerado e não paga
      select 'payment_abandoned', 1, pay.id::text, e.id, pay.created_at, e.contact_name, pay.payment_url
      from public.eva_finance_payments pay
      join public.eva_finance_installments i on i.id = pay.installment_id
      join public.eva_finance_contracts k on k.id = i.contract_id
      join public.eva_finance_customers cu on cu.id = k.customer_id and cu.empresa_id = pay.empresa_id
      join eligible e on e.digits = regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g') and e.digits <> ''
      where pay.empresa_id = s.empresa_id and pay.status = 'pending' and pay.payment_url is not null
        and i.status in ('pending','overdue')
        and pay.created_at < now() - make_interval(mins => s.payment_delay_minutes)
        and pay.created_at > now() - interval '2 days'
        and not exists (select 1 from private.eva_followup_touches t
                         where t.touch_kind = 'payment_abandoned' and t.subject_ref = pay.id::text)
    )
    select r.k, r.stp, r.subj, s.empresa_id, r.cid, r.anc, tpl.body,
           jsonb_build_object(
             'nome', case when nullif(btrim(split_part(coalesce(r.nm, ''), ' ', 1)), '') is null
                          then '' else ' ' || btrim(split_part(r.nm, ' ', 1)) end,
             'link', coalesce(r.lnk, ''))
    from raw r
    cross join lateral (select t.body from private.eva_followup_templates t
                         where t.touch_kind = r.k and t.step_no = r.stp and t.active
                           and (t.empresa_id = s.empresa_id or t.empresa_id is null)
                         order by t.empresa_id nulls last limit 1) tpl
    order by r.anc
    limit v_limit;
  end loop;
end $$;

-- Reserva o toque antes do envio (at-most-once). Devolve null se já reservado.
create function public.eva_followup_claim(
  p_kind text, p_step integer, p_subject text, p_empresa uuid, p_conversation uuid, p_anchor timestamptz
) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  insert into private.eva_followup_touches
    (empresa_id, conversation_id, touch_kind, step_no, subject_ref, anchor_at)
  values (p_empresa, p_conversation, p_kind, p_step, p_subject, p_anchor)
  on conflict do nothing
  returning id into v_id;
  return v_id;
end $$;

create function public.eva_followup_finish(p_touch uuid, p_status text, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  if p_status not in ('SENT','FAILED','SKIPPED') then
    raise exception 'followup_invalid_status' using errcode = '22023';
  end if;
  update private.eva_followup_touches
     set status = p_status, reason = left(p_reason, 200), finished_at = now()
   where id = p_touch and status = 'CLAIMED';
end $$;

-- Dono: configuração, templates e histórico (mesma checagem de capacidade da cortesia).
create function public.eva_followup_settings_set(
  p_empresa uuid, p_enabled boolean, p_max_touches integer default null,
  p_business_start time default null, p_business_end time default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  insert into private.eva_followup_settings (empresa_id) values (p_empresa) on conflict do nothing;
  update private.eva_followup_settings
     set enabled = coalesce(p_enabled, enabled),
         max_touches = coalesce(p_max_touches, max_touches),
         business_start = coalesce(p_business_start, business_start),
         business_end = coalesce(p_business_end, business_end),
         updated_at = now()
   where empresa_id = p_empresa;
  return jsonb_build_object('ok', true, 'externalEffects', false);
end $$;

create function public.eva_followup_template_upsert(
  p_empresa uuid, p_kind text, p_step integer, p_body text, p_active boolean default true
) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  insert into private.eva_followup_templates (empresa_id, touch_kind, step_no, body, active)
  values (p_empresa, p_kind, p_step, p_body, coalesce(p_active, true))
  on conflict (empresa_id, touch_kind, step_no)
  do update set body = excluded.body, active = excluded.active, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

create function public.eva_followup_history(p_empresa uuid, p_limit integer default 100)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  return coalesce((select jsonb_agg(to_jsonb(q) order by q.created_at desc) from (
    select t.id, t.conversation_id, t.touch_kind, t.step_no, t.status, t.reason, t.created_at, t.finished_at
    from private.eva_followup_touches t where t.empresa_id = p_empresa
    order by t.created_at desc limit greatest(1, least(coalesce(p_limit, 100), 500))) q), '[]'::jsonb);
end $$;

revoke all on function public.eva_followup_engine_enabled_empresas(),
  public.eva_followup_candidates(integer),
  public.eva_followup_claim(text, integer, text, uuid, uuid, timestamptz),
  public.eva_followup_finish(uuid, text, text),
  public.eva_followup_settings_set(uuid, boolean, integer, time, time),
  public.eva_followup_template_upsert(uuid, text, integer, text, boolean),
  public.eva_followup_history(uuid, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_followup_engine_enabled_empresas(),
  public.eva_followup_candidates(integer),
  public.eva_followup_claim(text, integer, text, uuid, uuid, timestamptz),
  public.eva_followup_finish(uuid, text, text) to service_role;
grant execute on function public.eva_followup_settings_set(uuid, boolean, integer, time, time),
  public.eva_followup_template_upsert(uuid, text, integer, text, boolean),
  public.eva_followup_history(uuid, integer) to authenticated;

commit;
