-- Consulta por vídeo de dependente: a conferência na LSX antes do reuso passa a valer.
--
-- Mesma família do incidente de 25/10 (link reaproveitado já usado). Quando o
-- titular abre o pronto atendimento de um dependente, a sessão nasce com o titular
-- como actor_user_id e a consulta é criada na LSX com o CPF do dependente
-- (private.eva_clinic_document_for_scope). Mas a prova de escopo da conferência
-- (private.eva_clinic_terminal_scope_ok) exigia que o vínculo de login do
-- beneficiário fosse do próprio actor, e o CPF consultado no histórico era o do
-- actor. Resultado: para dependente a conferência nunca rodava
-- (terminal_scope_not_ok) e, por 45 minutos, uma consulta já encerrada tinha o
-- link reaproveitado; o worker de histórico também nunca fechava essas sessões.
--
-- Agora a prova aceita o vínculo de login do próprio beneficiário (o mesmo que
-- forneceu o CPF da consulta) e o CPF consultado é o do beneficiário. Os eventos
-- claimed/completed continuam presos ao actor. Para o titular consultando para si,
-- nada muda (o vínculo dele é o do beneficiário).
--
-- Patches pelo texto vivo, uma ocorrência exata cada; dono, ACL, DEFINER,
-- search_path e volatilidade iguais. Sem chamada à LSX, segredo, flag ou cobrança.
begin;

create function private.eva_clinic_reuso_dependente_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clinic_reuso_dependente_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clinic_reuso_dependente_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_reuso_dependente_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- 1. A prova de escopo usa o vínculo de login do beneficiário (não mais só o do actor).
select private.eva_clinic_reuso_dependente_patch('private.eva_clinic_terminal_scope_ok(private.eva_clinic_emergency_sessions)',
 $old$l.status='ACTIVE' and l.user_id=s.actor_user_id$old$,
 $new$l.status='ACTIVE'$new$);

-- 2. A conferência antes do reuso consulta o histórico com o CPF do beneficiário.
select private.eva_clinic_reuso_dependente_patch('public.eva_clinic_emergency_session_recheck_target(uuid,uuid,uuid,uuid)',
 $old$select ip.cpf_digits into cpf from public.eva_identity_profiles ip where ip.user_id=s.actor_user_id and ip.status='active';$old$,
 $new$cpf:=private.eva_clinic_document_for_scope(s.empresa_id,s.product_id,s.beneficiary_client_id);$new$);

-- 3. O worker de histórico também.
select private.eva_clinic_reuso_dependente_patch('public.eva_clinic_consultation_terminal_candidates(uuid,uuid,integer)',
 $old$ join public.eva_identity_profiles ip on ip.user_id=s.actor_user_id;$old$,
 $new$ cross join lateral (select private.eva_clinic_document_for_scope(s.empresa_id,s.product_id,s.beneficiary_client_id) as cpf_digits) ip
 where ip.cpf_digits is not null;$new$);

drop function private.eva_clinic_reuso_dependente_patch(regprocedure,text,text);
notify pgrst,'reload schema';
commit;
