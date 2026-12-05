-- Proposta do vendedor: o paciente recém-cadastrado consegue aceitar.
--
-- Bug (análise ponta a ponta 19/10/2026, conferido em produção somente leitura):
-- public.eva_patient_sales_proposal_accept lê o escopo com
-- private.eva_patient_plan_scope(uid, false), que NÃO cria o vínculo conta→lead
-- (public.eva_client_auth_links). Quem se cadastrou pelo portal e ainda não abriu a
-- primeira consulta nem o checkout não tem vínculo: clientId volta nulo e o aceite
-- cai em 'sales_proposal_lead_mismatch' antes de chegar ao prepare (que criaria o
-- vínculo). O portal mostra "a proposta mudou ou venceu". Em produção, 8 contas de
-- paciente vieram do cadastro do portal e só 4 têm vínculo.
--
-- Correção: depois de a proposta ter sido validada para o CPF de quem está logado
-- (private.eva_sales_proposal_for_patient: SENT, no prazo, CPF do titular), se a conta
-- ainda não tem NENHUM vínculo, ela é vinculada ao lead da proposta, desde que esse
-- lead seja da mesma empresa, não esteja vinculado a outra conta e não seja dependente
-- de outro titular (mesmas travas do reuso de lead de 20261019230050). Fora disso o
-- comportamento é idêntico: conta já vinculada a outro lead continua recebendo
-- 'sales_proposal_lead_mismatch'. O vínculo é auditado em eva_commands e
-- eva_event_ledger como no escopo do plano. Uma falha posterior desfaz tudo (mesma
-- transação).
--
-- Fragment patch (mesma técnica de 20261019230050 e 20261020210000): só o trecho
-- exato é trocado; OID, dono, grants, security definer, search_path e volatilidade
-- são conferidos. Definição inesperada em produção faz a migration falhar fechada.
-- Nenhum provedor é chamado, nenhum efeito externo, nenhum dado existente muda.
begin;

create function private.eva_proposal_accept_patch_20261022(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'proposal_accept_definition_mismatch: %',p_target; end if;
 d:=replace(d,p_old,p_new);
 execute d;
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'proposal_accept_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_proposal_accept_patch_20261022(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_proposal_accept_patch_20261022('public.eva_patient_sales_proposal_accept(uuid,text)',
$old$  if p.lead_id is distinct from (scope->>'clientId')::uuid then$old$,
$new$  -- A patient registered on the portal has no account link until the first
  -- consultation or checkout. The proposal was already proven for the caller's
  -- CPF, so an unlinked account takes the proposal's lead (20261023110000).
  if scope->>'clientId' is null and p.lead_id is not null
    and exists(select 1 from public.crm_leads l where l.id=p.lead_id and l.empresa_id=p.empresa_id)
    and not exists(select 1 from public.eva_client_auth_links al where al.user_id=uid)
    and not exists(select 1 from public.eva_client_auth_links al where al.client_id=p.lead_id)
    and not exists(select 1 from public.eva_client_relationships r where r.beneficiary_client_id=p.lead_id
      and r.responsible_client_id<>p.lead_id and r.status='ACTIVE'
      and r.relationship_type in ('DEPENDENT','BENEFICIARY','GUARDIAN')) then
   declare v_link_command uuid:=gen_random_uuid();
   begin
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-client:'||uid::text,0));
    insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
      values(p.empresa_id,p.lead_id,uid,'ACTIVE',uid);
    insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
      values(v_link_command,p.empresa_id,(scope->>'productId')::uuid,'patient.plan.dependent.claim','client',p.lead_id,'patient-self-client:'||uid,
        jsonb_build_object('userId',uid,'clientId',p.lead_id,'salesProposalId',p.id),'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION',uid);
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
      values(p.empresa_id,(scope->>'productId')::uuid,'client',p.lead_id,'patient.plan.client.linked','CLINIC_OPERATION',
        jsonb_build_object('clientId',p.lead_id,'salesProposalId',p.id),v_link_command,uid);
    scope:=private.eva_patient_plan_scope(uid,false);
   end;
  end if;
  if p.lead_id is distinct from (scope->>'clientId')::uuid then$new$);

drop function private.eva_proposal_accept_patch_20261022(regprocedure,text,text);

commit;
