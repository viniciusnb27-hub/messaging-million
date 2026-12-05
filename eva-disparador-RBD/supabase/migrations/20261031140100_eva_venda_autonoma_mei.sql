-- Escala S3 (26/10): a Eva vende sozinha para MEI e pessoa física, sem vendedor.
--
-- Tudo atrás da flag eva.venda_autonoma_mei (nasce DESLIGADA, por empresa). Desligada, nada muda:
-- o contexto devolve null e as duas fontes novas de follow-up não devolvem nada.
--
-- 1. public.eva_venda_autonoma_context(conversa) — só service_role. O process-message lê, por
--    turno, o estado de venda da conversa: status do cliente (fonte única), se já fez a primeira
--    consulta, se o link do portal já foi enviado, se há cobrança aberta no portal, há quantas
--    horas foi a fala anterior do cliente (retomada) e a tabela única de preço de consulta.
-- 2. Dois toques novos no motor de follow-up já existente (N1), com os mesmos portões
--    (janela 8h-20h, teto por chip, opt-out, descadastro, "não quero"):
--    - venda_plan_offer: fez a primeira consulta grátis e não assinou → oferta do plano, uma vez;
--    - venda_welcome: primeiro pagamento confirmado E ativação na LSX conferida → confirmação e
--      boas-vindas, uma vez por contrato.
--    A cobrança aberta e não paga continua com o payment_abandoned do N1 (30 min e 24 h).
-- 3. public.eva_followup_candidates (mesma assinatura) passa a juntar a fonte nova.
--
-- Nenhum preço novo, nenhuma regra de venda nova, nenhuma chamada externa, nenhum envio aqui.

-- ── 0. Flag ──────────────────────────────────────────────────────────────────────────────
-- dono: Diretoria da MobiMedical (ou o coordenador da escala) liga e desliga por empresa.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.venda_autonoma_mei', false)
on conflict (flag_key) do nothing;

-- ── 1. Contexto do turno ─────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê flags, status do cliente, consultas e cobranças em tabelas
-- private e financeiras; execute só para service_role e a função recusa outro papel. Não devolve
-- CPF, telefone, nome nem valores de cobrança.
create or replace function public.eva_venda_autonoma_context(p_conversation uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v record;
  v_tail text;
  v_prices jsonb := null;
  v_hours numeric;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'venda_autonoma_denied' using errcode = '42501';
  end if;
  select c.id, c.empresa_id, c.contact_number into v
    from public.conversations c where c.id = p_conversation;
  if v.id is null or v.empresa_id is null
     or not private.eva_patient_plan_flag(v.empresa_id, 'eva.venda_autonoma_mei') then
    return null;
  end if;
  v_tail := right(regexp_replace(coalesce(v.contact_number, ''), '\D', '', 'g'), 8);

  -- Fala anterior do cliente (a atual já está gravada): base da retomada "sumiu e voltou".
  select extract(epoch from (now() - m.created_at)) / 3600 into v_hours
    from public.messages m
   where m.conversation_id = p_conversation and m.role = 'user'
   order by m.created_at desc offset 1 limit 1;

  -- Tabela única de preço de consulta (20261027200000), quando já existe neste banco.
  if to_regprocedure('public.eva_consultation_price_table()') is not null then
    execute 'select public.eva_consultation_price_table()' into v_prices;
  end if;

  return jsonb_build_object(
    'enabled', true,
    'client_status', private.eva_ad_lead_client_status(v.empresa_id, v.contact_number),
    'trial_used',
      private.eva_ad_lead_first_consultation_at(v.empresa_id, v.contact_number, '-infinity'::timestamptz) is not null,
    'portal_link_sent', exists (
      select 1 from public.messages m
       where m.conversation_id = p_conversation and m.role = 'assistant'
         and m.content like '%/entrada-clinica?challenge=%'),
    'pending_payment', length(v_tail) = 8 and exists (
      select 1
        from public.eva_finance_payments pay
        join public.eva_finance_installments i on i.id = pay.installment_id
        join public.eva_finance_contracts k on k.id = i.contract_id
        join public.eva_finance_customers cu on cu.id = k.customer_id and cu.empresa_id = pay.empresa_id
       where pay.empresa_id = v.empresa_id and pay.status = 'pending'
         and i.status in ('pending', 'overdue')
         and pay.created_at > now() - interval '10 days'
         and right(regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g'), 8) = v_tail),
    'hours_since_previous_user', case when v_hours is null then null else round(v_hours, 1) end,
    'consultation_prices', coalesce(v_prices, '[]'::jsonb));
end $$;
revoke all on function public.eva_venda_autonoma_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_venda_autonoma_context(uuid) to service_role;

-- ── 2. Toques novos do follow-up ─────────────────────────────────────────────────────────
alter table private.eva_followup_templates
  drop constraint if exists eva_followup_templates_touch_kind_check;
alter table private.eva_followup_templates
  add constraint eva_followup_templates_touch_kind_check check (touch_kind in
    ('lead_no_reply','proposal_pending','signup_incomplete','payment_abandoned',
     'ad_lead_opener','ad_lead_no_reply','ad_lead_plan_offer',
     'venda_plan_offer','venda_welcome'));

-- Textos padrão (a empresa edita pela RPC do dono, eva_followup_template_upsert).
insert into private.eva_followup_templates (empresa_id, touch_kind, step_no, body) values
  (null, 'venda_plan_offer', 1, 'Oi{{nome}}! Como foi sua consulta grátis na MobiMedical? Para continuar com médico 24 horas pelo celular, sem fila e sem sair do trabalho, você pode assinar o plano no portal. Quer que eu te mande o link? Se não quiser mais mensagens, responda SAIR.'),
  (null, 'venda_welcome', 1, 'Oi{{nome}}! Pagamento confirmado ✅ Seu plano MobiMedical já está ativo. Quando precisar de médico, é só me mandar "quero consulta" aqui ou entrar no portal do paciente com o seu celular. Boas-vindas à MobiMedical!')
on conflict (empresa_id, touch_kind, step_no) do nothing;

-- SECURITY DEFINER (justificativa): lê tabelas private (follow-up, flags, consultas, LSX) e
-- financeiras de todas as empresas; fica em private, execute só para service_role.
create or replace function private.eva_venda_autonoma_candidates(p_limit integer default 50)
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
    continue when not private.eva_patient_plan_flag(s.empresa_id, 'eva.venda_autonoma_mei');
    v_local := now() at time zone s.timezone;
    continue when not (extract(isodow from v_local)::integer = any (s.business_days))
      or v_local::time < greatest(s.business_start, time '08:00')
      or v_local::time >= least(s.business_end, time '20:00');

    return query
    with raw as (
      -- Boas-vindas: 1ª parcela confirmada e acesso conferido na LSX (sincronização VERIFIED
      -- como PAGANTE, fora da degustação, depois do pagamento). Uma por contrato.
      select distinct on (k.id)
             'venda_welcome'::text as k, 1 as stp, k.id::text as subj, c.id as cid,
             pay.paid_at as anc, c.contact_name as nm
        from public.eva_finance_payments pay
        join public.eva_finance_installments i on i.id = pay.installment_id and i.installment_number = 1
        join public.eva_finance_contracts k on k.id = i.contract_id and k.source_lead_id is not null
        join public.eva_finance_customers cu on cu.id = k.customer_id and cu.empresa_id = pay.empresa_id
        join public.conversations c
          on c.empresa_id = s.empresa_id
         and regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g') <> ''
         and right(regexp_replace(c.contact_number, '\D', '', 'g'), 8)
             = right(regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g'), 8)
       where pay.empresa_id = s.empresa_id and pay.status = 'confirmed'
         and pay.paid_at is not null and pay.paid_at > now() - interval '2 days'
         and k.status = 'active'
         and c.status = 'active' and not c.agent_paused and c.device_id is not null and c.archived_at is null
         and exists (
           select 1 from private.eva_clinic_financial_syncs fs
            where fs.empresa_id = s.empresa_id and fs.client_id = k.source_lead_id
              and fs.status = 'VERIFIED' and fs.updated_at >= pay.paid_at - interval '10 minutes'
              and fs.financial_state->>'financialStatus' = 'PAGANTE'
              and coalesce(fs.financial_state->>'billingMode', '') <> 'TRIAL'
           union all
           select 1 from private.eva_clinic_financial_reconciliations fr
            where fr.empresa_id = s.empresa_id and fr.client_id = k.source_lead_id
              and fr.status = 'VERIFIED' and fr.updated_at >= pay.paid_at - interval '10 minutes'
              and fr.financial_state->>'financialStatus' = 'PAGANTE'
              and coalesce(fr.financial_state->>'billingMode', '') <> 'TRIAL')
         and not exists (select 1 from private.eva_followup_touches t
                          where t.touch_kind = 'venda_welcome' and t.subject_ref = k.id::text)
       order by k.id, c.last_message_at desc nulls last
    ), offer as (
      -- Oferta do plano: primeira consulta concluída há 2 h a 3 dias, ainda sem plano
      -- (degustação, oportunidade ou sem status). Lead de anúncio fica com o ad_lead_plan_offer.
      select distinct on (c.id)
             'venda_plan_offer'::text as k, 1 as stp, c.id::text as subj, c.id as cid,
             r.ended_at as anc, c.contact_name as nm
        from private.eva_clinic_consultation_terminal_receipts r
        join public.crm_leads l on l.id = r.client_id
        join public.conversations c
          on c.empresa_id = s.empresa_id
         and length(right(regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g'), 8)) = 8
         and right(regexp_replace(c.contact_number, '\D', '', 'g'), 8)
             = right(regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g'), 8)
       where r.empresa_id = s.empresa_id and r.status = 'FINISHED'
         and r.ended_at > now() - interval '3 days' and r.ended_at < now() - interval '2 hours'
         and c.status = 'active' and not c.agent_paused and c.device_id is not null and c.archived_at is null
         and coalesce(c.last_message_at, c.created_at) > now() - interval '10 days'
         and coalesce(private.eva_ad_lead_client_status(s.empresa_id, c.contact_number), '')
             in ('', 'DEGUSTACAO', 'OPORTUNIDADE')
         and not exists (select 1 from public.eva_ad_lead_openings o where o.conversation_id = c.id)
         and not exists (select 1 from private.eva_followup_touches t
                          where t.touch_kind = 'venda_plan_offer' and t.subject_ref = c.id::text)
         and (select count(*) from private.eva_followup_touches t
               where t.conversation_id = c.id and t.status in ('CLAIMED', 'SENT')
                 and t.created_at > now() - interval '30 days') < s.max_touches
         and not exists (select 1 from private.eva_followup_touches t
                          where t.conversation_id = c.id and t.status in ('CLAIMED', 'SENT')
                            and t.created_at > now() - make_interval(mins => s.min_gap_minutes))
       order by c.id, r.ended_at
    )
    select u.k, u.stp, u.subj, s.empresa_id, u.cid, u.anc, tpl.body,
           jsonb_build_object(
             'nome', case when nullif(btrim(split_part(coalesce(u.nm, ''), ' ', 1)), '') is null
                          then '' else ' ' || btrim(split_part(u.nm, ' ', 1)) end,
             'link', '')
      from (select * from raw union all select * from offer) u
      cross join lateral (select t.body from private.eva_followup_templates t
                           where t.touch_kind = u.k and t.step_no = u.stp and t.active
                             and (t.empresa_id = s.empresa_id or t.empresa_id is null)
                           order by t.empresa_id nulls last limit 1) tpl
     order by u.anc
     limit v_limit;
  end loop;
end $$;
revoke all on function private.eva_venda_autonoma_candidates(integer) from public, anon, authenticated;
grant execute on function private.eva_venda_autonoma_candidates(integer) to service_role;

-- ── 3. A pública junta as fontes N1 e a venda autônoma ──────────────────────────────────────
-- SECURITY DEFINER (justificativa): chama as fontes brutas em private e lê conversas de todas as empresas; execute só para service_role e a função recusa outro papel.
create or replace function public.eva_followup_candidates(p_limit integer default 50)
returns table (
  touch_kind text, step_no integer, subject_ref text, tenant_id uuid, conv_id uuid,
  anchor_ts timestamptz, body_template text, vars jsonb
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  return query
  select d.touch_kind, d.step_no, d.subject_ref, d.tenant_id, d.conv_id,
         d.anchor_ts, d.body_template, d.vars
  from (
    select distinct on (u.touch_kind, u.step_no, u.subject_ref)
           u.touch_kind, u.step_no, u.subject_ref, u.tenant_id, u.conv_id,
           u.anchor_ts, u.body_template, u.vars
    from (
      select raw.touch_kind, raw.step_no, raw.subject_ref, raw.tenant_id, raw.conv_id,
             raw.anchor_ts, raw.body_template, raw.vars
        from private.eva_followup_candidates_raw(least(v_limit * 3, 200)) as raw
      union all
      select rem.touch_kind, rem.step_no, rem.subject_ref, rem.tenant_id, rem.conv_id,
             rem.anchor_ts, rem.body_template, rem.vars
        from private.eva_followup_payment_reminders(least(v_limit * 3, 200)) as rem
      union all
      select sr.touch_kind, sr.step_no, sr.subject_ref, sr.tenant_id, sr.conv_id,
             sr.anchor_ts, sr.body_template, sr.vars
        from private.eva_followup_signup_retained(least(v_limit * 3, 200)) as sr
      union all
      select va.touch_kind, va.step_no, va.subject_ref, va.tenant_id, va.conv_id,
             va.anchor_ts, va.body_template, va.vars
        from private.eva_venda_autonoma_candidates(least(v_limit * 3, 200)) as va
    ) u
    join public.conversations conversation_row on conversation_row.id = u.conv_id
    where not private.eva_contact_whatsapp_blocked(u.tenant_id, conversation_row.contact_number)
    order by u.touch_kind, u.step_no, u.subject_ref, u.anchor_ts
  ) d
  order by d.anchor_ts
  limit v_limit;
end $$;
revoke all on function public.eva_followup_candidates(integer) from public, anon, authenticated;
grant execute on function public.eva_followup_candidates(integer) to service_role;
