-- Sem follow-up para quem recebeu a abertura em 2 bolhas (formato 8) e não respondeu.
-- Mesma função da 20261031140100, com um filtro a mais; mesmo contrato e mesmos GRANTs.
begin;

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
  with f8 as materialized (
    -- Aberturas em 2 bolhas, uma vez só (evita subconsulta por linha): telefone pelos 8 últimos
    -- dígitos e o instante do envio.
    select comp.empresa_id as empresa_id, comp.enviado_em as enviado_em,
           right(regexp_replace(bc.phone, '\D', '', 'g'), 8) as fone8
      from public.eva_mv_composicoes comp
      join public.blast_contacts bc on bc.id = comp.contact_id
     where comp.formato = 8
  )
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
      -- Formato 8 (saudação, depois quem fala): quem não respondeu não recebe prospecção.
      -- Resposta = qualquer mensagem do cliente na conversa depois do envio (respondeu_em não é
      -- confiável). Lembrete de pagamento, retenção e venda autônoma seguem normais.
      and not (
        u.touch_kind in ('lead_no_reply', 'proposal_pending', 'ad_lead_opener', 'ad_lead_no_reply')
        and exists (
          select 1
            from f8
           where f8.empresa_id = u.tenant_id
             and f8.fone8 = right(regexp_replace(conversation_row.contact_number, '\D', '', 'g'), 8)
             and not exists (
               select 1 from public.messages m
                where m.conversation_id = u.conv_id and m.role = 'user'
                  and m.created_at > f8.enviado_em
             )
        )
      )
    order by u.touch_kind, u.step_no, u.subject_ref, u.anchor_ts
  ) d
  order by d.anchor_ts
  limit v_limit;
end $$;
revoke all on function public.eva_followup_candidates(integer) from public, anon, authenticated;
grant execute on function public.eva_followup_candidates(integer) to service_role;

commit;
