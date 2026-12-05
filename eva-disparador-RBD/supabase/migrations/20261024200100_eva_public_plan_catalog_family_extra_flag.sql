-- Página pública de planos respeita a flag da pessoa adicional.
--
-- Bug (frente 1, 23/10/2026): public.eva_patient_public_plan_catalog lista
-- Familiar + 1 / + 2 (FAMILY_PLUS_1/2) sempre que a oferta está aprovada, mesmo
-- com eva.patient_plan_family_extra desligada. Depois do login,
-- eva_patient_plan_prepare e eva_patient_plan_self_context barram esses planos
-- (20261023142100), então o cliente via na página pública um plano que não
-- conseguia contratar. Agora a página pública aplica a mesma flag, da empresa
-- MobiMedical, aos planos FAMILY_PLUS_*. Os demais planos não mudam.
--
-- Fragment patch (técnica de 20261023110100): só o trecho exato é trocado; OID,
-- dono, grants, security definer, search_path e volatilidade são conferidos.
-- Definição inesperada faz a migration falhar fechada. Nenhum dado muda.
begin;

create function private.eva_public_plan_catalog_patch_20261024(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'public_plan_catalog_definition_mismatch: %',p_target; end if;
 d:=replace(d,p_old,p_new);
 execute d;
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'public_plan_catalog_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_public_plan_catalog_patch_20261024(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_public_plan_catalog_patch_20261024('public.eva_patient_public_plan_catalog()',
$old$  and private.eva_patient_plan_offer_approved(t.offer_id)),'[]'::jsonb));$old$,
$new$  and private.eva_patient_plan_offer_approved(t.offer_id)
  -- 20261024200100: same flag the logged-in plan list and checkout use.
  and (t.plan_code not like 'FAMILY_PLUS_%' or private.eva_patient_plan_flag(t.empresa_id,'eva.patient_plan_family_extra'))),'[]'::jsonb));$new$);

drop function private.eva_public_plan_catalog_patch_20261024(regprocedure,text,text);

commit;
