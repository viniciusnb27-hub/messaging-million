-- Agente de prospecção (campanha) também pode mandar o link assinado de primeiro acesso.
--
-- Bug (subtarefa 2, 22/10/2026): o Agente 4 (prospecção B2C/MEI) responde aos leads
-- da campanha, mas nunca manda o link temporário e assinado do portal. Dois
-- bloqueios: process-message só ensina o marcador OPEN_EVA_PATIENT_REGISTRATION
-- para agente receptivo, e public.eva_patient_first_access_whatsapp_issue nega
-- (DENIED) quando o agente da conversa não é 'receptive'.
--
-- Correção: a RPC passa a aceitar também o agente 'prospecting', mas só enquanto
-- ele tiver um escopo de resposta de campanha ativo e no prazo para o mesmo chip
-- (private.eva_whatsapp_agent_reply_scopes, route_kind='campaign_reply'): é o
-- mesmo limite que process-message já exige para um agente de prospecção
-- responder. Todas as outras travas continuam iguais (service_role, mensagem de
-- entrada do próprio contato, lead da conversa, produto MobiMedical ativo, chip
-- UAZAPI conectado e da mesma empresa, desafio de 20 minutos, idempotência).
--
-- Fragment patch (mesma técnica de 20261019230050): só o trecho exato é trocado;
-- OID, dono, grants, security definer, search_path e volatilidade são conferidos.
-- Definição inesperada em produção faz a migration falhar fechada. Nenhum
-- provedor é chamado, nenhum dado existente muda.
begin;

create function private.eva_first_access_agent_patch_20261022(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'first_access_agent_definition_mismatch: %',p_target; end if;
 d:=replace(d,p_old,p_new);
 execute d;
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'first_access_agent_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_first_access_agent_patch_20261022(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_first_access_agent_patch_20261022('public.eva_patient_first_access_whatsapp_issue(uuid,uuid,uuid,uuid)',
$old$         and a.type = 'receptive'$old$,
$new$         and (a.type = 'receptive'
           -- 20261023110100: a campaign (prospecting) agent only while it holds
           -- an active, unexpired campaign reply scope on this same device.
           or (a.type = 'prospecting' and exists (
             select 1 from private.eva_whatsapp_agent_reply_scopes rs
              where rs.empresa_id = v_conversation.empresa_id
                and rs.device_id = p_device_id
                and rs.agent_id = a.id
                and rs.route_kind = 'campaign_reply'
                and rs.active
                and rs.starts_at <= now()
                and rs.expires_at > now())))$new$);

drop function private.eva_first_access_agent_patch_20261022(regprocedure,text,text);

commit;
