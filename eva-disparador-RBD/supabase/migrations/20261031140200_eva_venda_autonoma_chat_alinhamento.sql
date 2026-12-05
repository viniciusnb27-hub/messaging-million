-- Escala S3, alinhamento 27/10: a venda passa a ser 100% pelo WhatsApp quando a flag
-- eva.whatsapp_cadastro_chat estiver ligada (C1 #955 e C2 #960 fazem o cadastro com CPF, o PIN do
-- paciente e o PIX no chat). Esta migration só evita mensagem em dobro e tira o portal do texto:
--
-- 1. private.eva_venda_chat_welcome_owned(conversa): verdadeiro quando a compra desta conversa
--    foi feita pelo chat da C1, que já envia as próprias boas-vindas (WELCOME do follow-up da
--    C1). O toque venda_welcome não repete. Sem as tabelas da C1 no banco devolve falso (a leitura
--    é dinâmica de propósito: esta migration roda antes da C1 numa banco novo e não depende dela).
-- 2. private.eva_venda_autonoma_candidates recriada: mesmo corpo e mesmas travas, mais a
--    exclusão acima nas boas-vindas.
-- 3. O texto padrão da oferta do plano (venda_plan_offer) deixa de falar de portal e de link: o
--    mesmo texto serve ao chat (a pessoa responde SIM) e, com a flag do chat desligada, ao link do
--    portal. Só troca o texto padrão que ainda é o original; texto editado pela empresa não muda.
--
-- Nenhum preço, nenhuma flag ligada, nenhum envio e nenhuma chamada externa aqui.

-- ── 1. Quem manda as boas-vindas ─────────────────────────────────────────────────────────
-- Sem SECURITY DEFINER: só a função de candidatos (definer, em private) chama; sem grant.
create or replace function private.eva_venda_chat_welcome_owned(p_conversation uuid)
returns boolean
language plpgsql
stable
set search_path = ''
as $$
declare
  v_owned boolean := false;
begin
  if to_regclass('private.eva_whatsapp_chat_sessions') is null
     or to_regprocedure('private.eva_whatsapp_chat_enabled(uuid)') is null then
    return false;
  end if;
  execute 'select exists (select 1 from private.eva_whatsapp_chat_sessions s '
       || 'where s.conversation_id = $1 and s.paid_at is not null '
       || 'and (s.welcome_sent_at is not null or private.eva_whatsapp_chat_enabled(s.empresa_id)))'
     into v_owned using p_conversation;
  return coalesce(v_owned, false);
end $$;
revoke all on function private.eva_venda_chat_welcome_owned(uuid) from public, anon, authenticated;

-- ── 2. Fonte de candidatos (mesmo corpo da 20261031140100 + exclusão do chat) ────────────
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
         and not private.eva_venda_chat_welcome_owned(c.id)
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

-- ── 3. Texto padrão da oferta do plano, sem portal e sem link ─────────────────────────────
update private.eva_followup_templates
   set body = 'Oi{{nome}}! Como foi sua consulta grátis na MobiMedical? Para continuar com médico 24 horas pelo celular, sem fila e sem sair do trabalho, é só assinar um plano. Quer que eu te ajude a assinar agora? Se não quiser mais mensagens, responda SAIR.',
       updated_at = now()
 where empresa_id is null and touch_kind = 'venda_plan_offer' and step_no = 1
   and body = 'Oi{{nome}}! Como foi sua consulta grátis na MobiMedical? Para continuar com médico 24 horas pelo celular, sem fila e sem sair do trabalho, você pode assinar o plano no portal. Quer que eu te mande o link? Se não quiser mais mensagens, responda SAIR.';
