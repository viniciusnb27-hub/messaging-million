-- Razão social da proposta do vendedor com o mesmo limite do checkout do portal.
--
-- Bug (subtarefa 2, 22/10/2026): public.eva_seller_proposal_save aceitava razão social
-- de 2 a 200 caracteres, mas o checkout do paciente (private.eva_patient_plan_company_input_valid,
-- usado por eva_patient_plan_prepare no aceite de empresa pré-paga de 1 a 4 vidas) só aceita
-- de 3 a 180 e sem caractere de controle. Uma proposta com 2 ou com 181 a 200 caracteres era
-- enviada, mas o aceite no portal falhava com patient_plan_invalid_selection e o cliente via
-- um erro genérico.
--
-- Correção: a gravação da proposta passa a recusar (sales_proposal_company_name_required)
-- o que o checkout recusaria. Propostas já gravadas não mudam; a tela do vendedor já mostra
-- o limite. Fragment patch (mesma técnica de 20261019230050): só o trecho exato é trocado;
-- OID, dono, grants, security definer, search_path e volatilidade são conferidos. Nenhum
-- provedor é chamado, nenhum dado existente muda.
begin;

create function private.eva_seller_proposal_patch_20261022(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'seller_proposal_definition_mismatch: %',p_target; end if;
 d:=replace(d,p_old,p_new);
 execute d;
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'seller_proposal_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_seller_proposal_patch_20261022(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_seller_proposal_patch_20261022('public.eva_seller_proposal_save(uuid,jsonb)',
$old$if v_company is null or length(v_company) < 2 or length(v_company) > 200 then$old$,
$new$if v_company is null or length(v_company) < 3 or length(v_company) > 180
      or v_company ~ '[[:cntrl:]]' then$new$);

drop function private.eva_seller_proposal_patch_20261022(regprocedure,text,text);

commit;
