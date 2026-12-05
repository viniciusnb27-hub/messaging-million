-- eva_followup_candidates_finished_touch_20261025: um toque que terminou SKIPPED ou FAILED
-- (chip fora, agente inativo, blacklist, desinteresse, envio recusado) continuava na lista de
-- candidatos: lead_no_reply e proposal_pending contam só CLAIMED/SENT e devolvem o mesmo passo,
-- o claim (unique por tipo, passo, assunto e âncora) não reserva de novo e o toque ocupa um dos
-- p_limit lugares da lista, ordenada pela âncora mais antiga. Com 50 desses, nenhum follow-up
-- novo saía por até 5 dias. Agora a lista ignora o passo que já tem toque em qualquer status.
-- O comportamento de envio não muda: esse passo já não era reservado de novo.
create or replace function public.eva_followup_candidates(p_limit integer default 50)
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
    where not exists (select 1 from private.eva_followup_touches t
                       where t.touch_kind = r.k and t.step_no = r.stp
                         and t.subject_ref = r.subj and t.anchor_at = r.anc)
    order by r.anc
    limit v_limit;
  end loop;
end $$;
