-- 2ª consulta de um plano pago já verificado.
--
-- eva_clinic_financial_sync_command('claim') devolvia só o resumo para um sync
-- VERIFIED (sem URL do provedor, agente, CPF, nome, plano...). A Edge
-- eva-clinic-emergency-session confere esses campos antes de reconferir o
-- paciente na LSX (somente leitura) e recusava a 2ª consulta com
-- paid_claim_provider_mismatch.
--
-- Agora VERIFIED segue o mesmo ramo do claim normal e devolve o payload completo,
-- sem novo comando de provisionamento (esse só existe em READY) e com allowCreate
-- false quando já há binding. SUPERSEDED continua devolvendo só o resumo.
begin;

create function private.eva_clinic_verified_claim_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clinic_verified_claim_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clinic_verified_claim_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_verified_claim_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_clinic_verified_claim_patch('public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)',
 $old$if p_action='claim' then
  if t.status in ('VERIFIED','SUPERSEDED') then return private.eva_clinic_financial_summary(t); end if;$old$,
 $new$if p_action='claim' then
  if t.status='SUPERSEDED' then return private.eva_clinic_financial_summary(t); end if;$new$);

drop function private.eva_clinic_verified_claim_patch(regprocedure,text,text);
notify pgrst,'reload schema';
commit;
