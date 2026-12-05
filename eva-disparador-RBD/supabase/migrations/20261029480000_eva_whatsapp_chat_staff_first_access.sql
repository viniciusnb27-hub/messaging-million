-- WhatsApp: CPF de equipe (ou de paciente sem celular confirmado) não trava mais no PIN.
--
-- Produção, 27/10: a equipe (C-Level e vendedores) informava o CPF no chat do WhatsApp
-- e a EVA pedia o PIN e depois dizia que não conseguia mandar o código. A conta de
-- equipe não tem celular confirmado no Auth (auth.users.phone vazio), então o chat a
-- tratava como "outro número" e não tinha para onde mandar o código.
--
-- O primeiro acesso dessas contas já existe no portal (20261029460000): o código vai só
-- para o celular do cadastro e confirma o número. Aqui o chat passa a reconhecer esse caso
-- (private.eva_patient_first_access_kind não nulo) e responde FIRST_ACCESS sem ligar a
-- sessão à conta; a Edge manda a pessoa para o primeiro acesso no portal. Nenhum número
-- passa a valer sem código e nada novo é enviado. Depois do primeiro acesso, o chat segue
-- como para qualquer paciente.
--
-- Remendo por fragmento exato em public.eva_whatsapp_chat_session_save (uma ocorrência;
-- mesmo dono, ACL, SECURITY DEFINER, volatilidade e search_path; auxiliar apagado no fim).
--
-- SECURITY DEFINER (justificativa): a função remendada já é SECURITY DEFINER, lê tabelas
-- private e auth.users e só service_role tem EXECUTE; o remendo não muda nada disso.
begin;

create function private.eva_whatsapp_chat_first_access_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'whatsapp_chat_first_access_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'whatsapp_chat_first_access_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_whatsapp_chat_first_access_patch(regprocedure,text,text)
  from public,anon,authenticated,service_role;

select private.eva_whatsapp_chat_first_access_patch('public.eva_whatsapp_chat_session_save(uuid,jsonb)',
 $old$v_cpf_status := case when v_owner_phone = s.contact_phone then 'SAME_PHONE_ACCOUNT' else 'OTHER_ACCOUNT' end;$old$,
 $new$v_cpf_status := case
        when private.eva_patient_first_access_kind(v_owner) is not null then 'FIRST_ACCESS'
        when v_owner_phone = s.contact_phone then 'SAME_PHONE_ACCOUNT' else 'OTHER_ACCOUNT' end;
      -- First access happens only in the portal: the chat session stays unlinked.
      if v_cpf_status = 'FIRST_ACCESS' then s.user_id := null; end if;$new$);

drop function private.eva_whatsapp_chat_first_access_patch(regprocedure,text,text);

notify pgrst,'reload schema';
commit;
