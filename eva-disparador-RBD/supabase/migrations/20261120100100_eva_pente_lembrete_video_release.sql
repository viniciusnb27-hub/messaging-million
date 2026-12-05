-- Pente fino (próximo lote), mensagens: o claim do lembrete da consulta por vídeo não se perde mais.
--
-- Achado (pente-fino-20261109): eva_whatsapp_consulta_lembrete_claim (20261028510000) grava
-- reminder_sent_at ANTES do envio. Com o chip desconectado (a Edge pula) ou com falha passageira do
-- provedor, o lembrete nunca sai: a sessão já parece lembrada.
--
-- O que entra:
-- * public.eva_whatsapp_consulta_lembrete_release(p_conversation_id): a Edge devolve o claim que não
--   enviou. Só solta a sessão ATIVA dessa conversa cujo reminder_sent_at foi gravado há menos de 10
--   minutos (o claim da rodada atual), e só enquanto a janela de 2 horas do lembrete estiver aberta.
--   O claim usa FOR UPDATE SKIP LOCKED sob o lease do cron. A faixa transacional não tem
--   idempotência durável, então a Edge só chama release quando o provedor não foi chamado.
-- A Edge só chama release em chip desconectado ou falha de trava antes do envio (kill switch,
-- dependência fora do ar); erro sem código, timeout e 5xx NÃO soltam.
-- Atrás da flag eva.whatsapp_cadastro_chat (a mesma do lembrete), DESLIGADA.
-- SECURITY DEFINER (justificativa): a sessão fica no schema private e a Edge roda com service_role;
-- a função recusa outro papel e o EXECUTE é só do service_role. search_path vazio.
begin;

create or replace function public.eva_whatsapp_consulta_lembrete_release(p_conversation_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare r record;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_consulta_denied' using errcode = '42501';
  end if;
  if p_conversation_id is null then return false; end if;
  select s.id, s.empresa_id, s.product_id into r
    from private.eva_clinic_whatsapp_video_sessions s
   where s.conversation_id = p_conversation_id
     and s.status = 'ACTIVE'
     and s.reminder_sent_at is not null
     and s.reminder_sent_at > now() - interval '10 minutes'
     and s.updated_at > now() - interval '2 hours'
     and private.eva_patient_plan_flag(s.empresa_id, 'eva.whatsapp_cadastro_chat')
   order by s.reminder_sent_at desc
   limit 1
     for update of s;
  if not found then return false; end if;
  update private.eva_clinic_whatsapp_video_sessions set reminder_sent_at = null where id = r.id;
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
  values (r.empresa_id, r.product_id, 'conversation', p_conversation_id, 'whatsapp.consulta.lembrete_liberado',
    'CLINIC_OPERATION', jsonb_build_object('channel', 'whatsapp', 'externalEffects', false));
  return true;
end;
$$;
revoke all on function public.eva_whatsapp_consulta_lembrete_release(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_consulta_lembrete_release(uuid) to service_role;

commit;
