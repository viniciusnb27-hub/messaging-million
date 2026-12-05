-- Portal do paciente: popup "Conectando você com o médico" na fila do pronto atendimento
-- por vídeo. Flag desligada por padrão + a prontidão (que o portal já lê) passa a devolver
-- featureFlags.portalPopupFilaVideo. Sem tabela, grant novo ou efeito externo.
begin;

-- dono: Diretoria da MobiMedical liga e desliga por empresa, depois de ver o popup funcionando.
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.portal_popup_fila_video',false)
on conflict(flag_key) do nothing;

-- Acrescenta uma chave ao JSON de public.eva_clinic_patient_readiness(uuid,uuid,uuid), sem mudar
-- assinatura, dono, SECURITY DEFINER, search_path nem GRANT (a função continua como está; o
-- patch confere que nada disso mudou). Só esta flag sai para o paciente, e só quando o
-- vínculo ativo do paciente com a empresa pedida existe (v_link): outra empresa recebe false.
create function private.eva_portal_popup_fila_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'portal_popup_fila_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'portal_popup_fila_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_portal_popup_fila_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_portal_popup_fila_patch('public.eva_clinic_patient_readiness(uuid,uuid,uuid)',
 $old$'sessionStatus', v_session,$old$,
 $new$'sessionStatus', v_session,
    'featureFlags', jsonb_build_object('portalPopupFilaVideo',
      v_link and coalesce(private.eva_patient_plan_flag(p_empresa_id,'eva.portal_popup_fila_video'),false)),$new$);

drop function private.eva_portal_popup_fila_patch(regprocedure,text,text);
notify pgrst,'reload schema';
commit;
