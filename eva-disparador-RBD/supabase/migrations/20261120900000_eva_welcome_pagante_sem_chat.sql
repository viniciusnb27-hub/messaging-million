-- Boas-vindas ("pagamento recebido, como entrar") para quem pagou SEM passar pelo chat do
-- WhatsApp (link do vendedor, portal, finance-sale-checkout). Hoje só quem tem sessão em
-- private.eva_whatsapp_chat_sessions recebe o WELCOME.
--
-- Só aditivo: coluna nova, flag nova e RPC de contagem; eva_whatsapp_chat_followup_candidates
-- é recriada com a mesma assinatura e o mesmo retorno (create or replace), com um terceiro
-- UNION que só devolve linha com a flag nova ligada. O caminho antigo (sessão do chat) fica igual.
-- Recebe boas-vindas só quem tem conversa ATIVA do WhatsApp na mesma empresa com o mesmo
-- telefone; sem conversa ativa não se envia nada (a contagem fica em
-- eva_welcome_pagante_sem_conversa_count). O envio mantém todas as travas do followup-engine
-- (eva_followup_send_gate, opt-out, chip conectado, conversa ativa, marca idempotente).
-- Dedupe: quem tem sessão do chat paga (por telefone ou pelo user_id do vínculo de login) fica no caminho antigo; o resto marca
-- welcome_sent_at no recebimento (eva_clinic_received_entitlements), no máximo uma vez por cliente.
--
-- Tudo DESLIGADO: a flag eva.welcome_pagante_sem_chat nasce OFF e não depende de
-- eva.whatsapp_cadastro_chat.
-- dono: Ederson liga por empresa pela central de Ajustes (eva.welcome_pagante_sem_chat).
-- DEFINER justificado: lê tabelas private (recebimentos, sessões); search_path vazio; GRANT só
-- service_role e checagem de papel dentro das RPCs públicas.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.welcome_pagante_sem_chat',false)
on conflict(flag_key) do nothing;

alter table private.eva_clinic_received_entitlements
  add column if not exists welcome_sent_at timestamptz;

-- Linhas do terceiro caminho: só o primeiro recebimento do cliente, conversa ativa mais recente.
create function private.eva_welcome_pagante_sem_chat_rows()
returns table(entitlement_id uuid, conversation_id uuid, empresa_id uuid, has_conversation boolean)
language sql stable security definer set search_path = '' as $$
  select distinct on (ent.empresa_id, ent.client_id)
         r.entitlement_id, conv.id, ent.empresa_id, conv.id is not null
    from private.eva_clinic_received_entitlements r
    join public.eva_clinic_entitlements ent on ent.id = r.entitlement_id
    join public.crm_leads l on l.id = ent.client_id and l.empresa_id = ent.empresa_id
    left join lateral (
      select c.id from public.conversations c
       where c.empresa_id = ent.empresa_id and c.status = 'active'
         and private.eva_whatsapp_chat_phone(c.contact_number) = private.eva_whatsapp_chat_phone(l.contact_number)
         and length(private.eva_whatsapp_chat_phone(l.contact_number)) >= 12
       order by c.created_at desc limit 1
    ) conv on true
   where r.welcome_sent_at is null
     and r.created_at > now() - interval '2 days'
     and private.eva_patient_plan_flag(ent.empresa_id, 'eva.welcome_pagante_sem_chat')
     -- quem tem sessão do chat paga segue o caminho antigo (sem boas-vindas em dobro)
     and not exists (
       select 1 from private.eva_whatsapp_chat_sessions s
        where s.empresa_id = ent.empresa_id and s.paid_at is not null
          and (s.contact_phone = private.eva_whatsapp_chat_phone(l.contact_number)
            or s.user_id in (select a.user_id from public.eva_client_auth_links a
                              where a.empresa_id = ent.empresa_id and a.client_id = ent.client_id)))
     -- só o PRIMEIRO recebimento do cliente: renovação e cliente antigo não recebem boas-vindas
     and not exists (
       select 1 from private.eva_clinic_received_entitlements r3
        join public.eva_clinic_entitlements e3 on e3.id = r3.entitlement_id
       where e3.empresa_id = ent.empresa_id and e3.client_id = ent.client_id
         and (r3.created_at, r3.entitlement_id) < (r.created_at, r.entitlement_id))
     -- no máximo uma vez por cliente: outro recebimento do mesmo cliente já recebeu
     and not exists (
       select 1 from private.eva_clinic_received_entitlements r2
        join public.eva_clinic_entitlements e2 on e2.id = r2.entitlement_id
       where e2.empresa_id = ent.empresa_id and e2.client_id = ent.client_id and r2.welcome_sent_at is not null)
   order by ent.empresa_id, ent.client_id, r.created_at desc;
$$;
revoke all on function private.eva_welcome_pagante_sem_chat_rows() from public, anon, authenticated, service_role;

-- Mesma assinatura e retorno da 20261028560000; só ganha o terceiro UNION (flag nova).
create or replace function public.eva_whatsapp_chat_followup_candidates(p_limit integer default 50)
returns table(session_id uuid, conversation_id uuid, empresa_id uuid, kind text, step text)
language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_whatsapp_chat_require_service();
  perform private.eva_whatsapp_chat_scrub_expired();
  return query
    select s.id, s.conversation_id, s.empresa_id, 'WELCOME'::text, s.step
      from private.eva_whatsapp_chat_sessions s
     where s.paid_at is not null and s.welcome_sent_at is null and s.paid_at > now() - interval '2 days'
       and private.eva_whatsapp_chat_enabled(s.empresa_id)
    union all
    select s.id, s.conversation_id, s.empresa_id, 'RESUME'::text, s.step
      from private.eva_whatsapp_chat_sessions s
     where s.status = 'ACTIVE' and s.flow in ('REGISTRATION','CHECKOUT') and s.paid_at is null
       and s.step not in ('AWAITING_PAYMENT','REGISTERED') and s.expires_at > now()
       and s.created_at > now() - interval '3 days'
       and ((s.resume_count = 0 and s.last_inbound_at < now() - interval '2 hours')
         or (s.resume_count = 1 and s.last_inbound_at < now() - interval '24 hours'
             and s.last_resume_at < now() - interval '20 hours'))
       and private.eva_whatsapp_chat_enabled(s.empresa_id)
    union all
    select w.entitlement_id, w.conversation_id, w.empresa_id, 'WELCOME_PAID'::text, 'PAID'::text
      from private.eva_welcome_pagante_sem_chat_rows() w
     where w.has_conversation
     limit least(greatest(coalesce(p_limit, 50), 1), 200);
end $$;
revoke all on function public.eva_whatsapp_chat_followup_candidates(integer) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_followup_candidates(integer) to service_role;

-- Pagantes sem conversa ativa: só conta (nada é enviado).
create function public.eva_welcome_pagante_sem_conversa_count()
returns integer language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.eva_whatsapp_chat_require_service();
  return (select count(*)::integer from private.eva_welcome_pagante_sem_chat_rows() w where not w.has_conversation);
end $$;
revoke all on function public.eva_welcome_pagante_sem_conversa_count() from public, anon, authenticated;
grant execute on function public.eva_welcome_pagante_sem_conversa_count() to service_role;

-- Marca antes de enviar. WELCOME e RESUME ficam iguais; WELCOME_PAID marca o recebimento
-- (p_session_id é o entitlement_id) e devolve false se outro ciclo já marcou, se a flag
-- desligou ou se o cliente passou a ter sessão do chat paga.
create or replace function public.eva_whatsapp_chat_followup_mark(p_session_id uuid, p_kind text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; v_done boolean := false;
begin
  perform private.eva_whatsapp_chat_require_service();
  if p_kind = 'WELCOME' then
    update private.eva_whatsapp_chat_sessions set welcome_sent_at = now(), updated_at = now()
     where id = p_session_id and paid_at is not null and welcome_sent_at is null returning * into s;
    if s.id is not null then perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.welcome.sent'); end if;
  elsif p_kind = 'RESUME' then
    update private.eva_whatsapp_chat_sessions set resume_count = resume_count + 1, last_resume_at = now(), updated_at = now()
     where id = p_session_id and status = 'ACTIVE' and resume_count < 2 returning * into s;
    if s.id is not null then perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.session.resumed', jsonb_build_object('attempt', s.resume_count)); end if;
  elsif p_kind = 'WELCOME_PAID' then
    if exists (select 1 from private.eva_welcome_pagante_sem_chat_rows() w
                where w.entitlement_id = p_session_id and w.has_conversation) then
      update private.eva_clinic_received_entitlements set welcome_sent_at = now()
       where entitlement_id = p_session_id and welcome_sent_at is null;
      v_done := found;
    end if;
    return v_done;
  end if;
  return s.id is not null;
end $$;
revoke all on function public.eva_whatsapp_chat_followup_mark(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_followup_mark(uuid, text) to service_role;

notify pgrst, 'reload schema';
commit;
