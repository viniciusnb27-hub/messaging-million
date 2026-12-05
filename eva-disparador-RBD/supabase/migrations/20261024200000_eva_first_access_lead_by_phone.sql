-- Link assinado do portal também para quem já tem lead em outra conversa.
--
-- Bug (frente 1, 23/10/2026): public.ensure_crm_lead_for_ai acha o lead pelo
-- telefone e mantém o conversation_id antigo (coalesce). Quando o mesmo cliente
-- abre uma conversa nova (outro chip da empresa, ou outro agente no mesmo chip
-- depois de a conversa antiga sair do caminho), nenhum lead aponta para a
-- conversa nova. public.eva_patient_first_access_whatsapp_issue só aceitava,
-- nesse caso, um lead de conversa encerrada E arquivada; com a conversa antiga
-- ainda ativa ela devolvia DENIED e o cliente recebia "O primeiro acesso ainda
-- não está disponível" em vez do link. Em produção, 4 conversas ativas do SPIN
-- estavam assim (lead do mesmo telefone em outra conversa).
--
-- Correção: se não houver exatamente uma conversa encerrada e arquivada para
-- reconciliar, a RPC usa o lead ATIVO da empresa com o mesmo telefone (o mesmo
-- critério de ensure_crm_lead_for_ai: lifecycle 'active', o mais recente). O
-- lead NÃO muda de conversa (pode estar com um vendedor na conversa antiga);
-- só o desafio guarda a conversa nova. O resgate do link já confere lead +
-- telefone, não a conversa. Telefone vazio ou com menos de 10 dígitos continua
-- DENIED. Todas as outras travas ficam iguais (service_role, mensagem de entrada
-- do próprio contato no mesmo chip, agente receptivo ou de campanha com escopo,
-- produto MobiMedical ativo, chip UAZAPI conectado da empresa, 20 minutos,
-- idempotência por mensagem).
--
-- Fragment patch (técnica de 20261023110100): só o trecho exato é trocado; OID,
-- dono, grants, security definer, search_path e volatilidade são conferidos.
-- Definição inesperada faz a migration falhar fechada. Nenhum dado muda.
begin;

create function private.eva_first_access_lead_patch_20261024(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'first_access_lead_definition_mismatch: %',p_target; end if;
 d:=replace(d,p_old,p_new);
 execute d;
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'first_access_lead_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_first_access_lead_patch_20261024(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_first_access_lead_patch_20261024('public.eva_patient_first_access_whatsapp_issue(uuid,uuid,uuid,uuid)',
$old$    if v_closed_lead_count <> 1 then
      return jsonb_build_object('outcome', 'DENIED');
    end if;

    select l.* into v_lead
      from public.crm_leads l
      join public.conversations prior on prior.id = l.conversation_id
     where l.empresa_id = v_conversation.empresa_id
       and regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g')
           = regexp_replace(coalesce(v_conversation.contact_number, ''), '[^0-9]', '', 'g')
       and prior.id <> p_conversation_id
       and prior.status = 'closed'
       and prior.archived_at is not null
     for update of l;

    update public.crm_leads
       set conversation_id = p_conversation_id
     where id = v_lead.id;
    v_reconciled_from_closed_conversation := true;$old$,
$new$    if v_closed_lead_count <> 1 then
      -- 20261024200000: same customer, lead kept on another conversation by
      -- ensure_crm_lead_for_ai. Use the active lead with this phone without
      -- moving it; the challenge alone records the new conversation.
      select l.* into v_lead
        from public.crm_leads l
       where l.empresa_id = v_conversation.empresa_id
         and l.lifecycle_status = 'active'
         and length(regexp_replace(coalesce(v_conversation.contact_number, ''), '[^0-9]', '', 'g')) >= 10
         and regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g')
             = regexp_replace(coalesce(v_conversation.contact_number, ''), '[^0-9]', '', 'g')
       order by l.updated_at desc, l.id
       limit 1
       for share;
      if v_lead.id is null then
        return jsonb_build_object('outcome', 'DENIED');
      end if;
    else
    select l.* into v_lead
      from public.crm_leads l
      join public.conversations prior on prior.id = l.conversation_id
     where l.empresa_id = v_conversation.empresa_id
       and regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g')
           = regexp_replace(coalesce(v_conversation.contact_number, ''), '[^0-9]', '', 'g')
       and prior.id <> p_conversation_id
       and prior.status = 'closed'
       and prior.archived_at is not null
     for update of l;

    update public.crm_leads
       set conversation_id = p_conversation_id
     where id = v_lead.id;
    v_reconciled_from_closed_conversation := true;
    end if;$new$);

drop function private.eva_first_access_lead_patch_20261024(regprocedure,text,text);

commit;
