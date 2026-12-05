-- PIX da consulta não aparece para o paciente do login nativo (dono, 09/11/2026).
--
-- "Na minha conta como pagante não tá aparecendo o PIX." Log da Edge eva-patient-plan-checkout:
-- patient_plan_checkout_unavailable, reason claim_42501, kind consultationId. O pedido
-- (eva_clinic_paid_consultation_request) aceita o paciente pela prova de titular de hoje
-- (private.eva_patient_plan_scope, que entende o paciente nativo de eva_patient_principal_*), mas
-- as claims de cobrança do portal ainda exigem um vínculo legado em public.eva_client_auth_links.
-- O paciente nativo não tem esse vínculo, então a claim recusa (42501) e o portal mostra "Não foi
-- possível gerar o PIX agora", mesmo com a cobrança já CREATED no provedor.
--
-- Correção: nas 4 claims de cobrança do portal (consulta paga, pacote de sessões, upgrade e
-- anual), a checagem do vínculo legado vira a MESMA prova de titular do pedido: o escopo do
-- paciente (private.eva_patient_plan_scope, sem materializar) tem de ser a empresa e o cliente do
-- contrato da cobrança. O paciente legado (com vínculo) continua aceito, porque o escopo dele vem
-- do mesmo vínculo. Ficam iguais: service_role, prova do BFF (eva_patient_plan_native_actor),
-- requested_by = ator, account_ref, leases e o resto do corpo.
--
-- Remendo no corpo vivo (padrão de 20261031230400/20261106160000): só o trecho do vínculo muda.
-- SECURITY: a função nova é private, SECURITY INVOKER e sem EXECUTE para nenhum papel da API; só é
-- chamada de dentro das claims SECURITY DEFINER (service_role). Sem flag: corrige uma recusa
-- indevida, não liga nada novo. Nenhuma chamada a provedor, segredo ou cobrança nova aqui.
begin;

-- O ator é o titular do contrato: o escopo dele no portal é a empresa e o cliente do contrato.
-- Escopo recusado (42501: sem acesso, ambíguo, indisponível) ou com mais de uma linha
-- (cardinality_violation) conta como não titular; qualquer outro erro sobe.
create function private.eva_patient_charge_claim_holder(p_actor uuid, p_empresa_id uuid, p_client_id uuid)
returns boolean language plpgsql security invoker set search_path = '' as $$
declare scope jsonb;
begin
  if p_actor is null or p_empresa_id is null or p_client_id is null then
    return false;
  end if;
  begin
    scope := private.eva_patient_plan_scope(p_actor, false);
  exception
    when sqlstate '42501' then return false;
    when cardinality_violation then return false;
  end;
  return coalesce(scope->>'empresaId' = p_empresa_id::text and scope->>'clientId' = p_client_id::text, false);
end; $$;
revoke all on function private.eva_patient_charge_claim_holder(uuid, uuid, uuid)
  from public, anon, authenticated, service_role;

create function private.eva_charge_claim_holder_patch(p_target regprocedure)
returns void language plpgsql security invoker set search_path = '' as $$
declare
  d text := pg_get_functiondef(p_target);
  v_old text := $o$  or not exists(select 1 from public.eva_client_auth_links l where l.empresa_id=c.empresa_id and l.client_id=c.source_lead_id
   and l.user_id=p_actor_user_id and l.status='ACTIVE') then$o$;
  v_new text := $n$  or not private.eva_patient_charge_claim_holder(p_actor_user_id,c.empresa_id,c.source_lead_id) then$n$;
  n integer;
begin
  n := (length(d) - length(replace(d, v_old, ''))) / length(v_old);
  if n <> 1 then
    raise exception 'eva_charge_claim_holder_patch: % ocorrência(s) do vínculo legado em %', n, p_target;
  end if;
  execute replace(d, v_old, v_new);
end; $$;

select private.eva_charge_claim_holder_patch('public.eva_clinic_paid_consultation_charge_claim(uuid,jsonb)'::regprocedure);
select private.eva_charge_claim_holder_patch('public.eva_clinic_session_package_charge_claim(uuid,jsonb)'::regprocedure);
select private.eva_charge_claim_holder_patch('public.eva_patient_plan_upgrade_charge_claim(uuid,jsonb)'::regprocedure);
select private.eva_charge_claim_holder_patch('public.eva_patient_plan_annual_charge_claim(uuid,jsonb)'::regprocedure);

drop function private.eva_charge_claim_holder_patch(regprocedure);

notify pgrst, 'reload schema';
commit;
