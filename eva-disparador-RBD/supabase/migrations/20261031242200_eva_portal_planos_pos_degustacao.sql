-- F50-C (29/10): depois da degustação usada, o portal oferece os planos, não a "primeira consulta".
--
-- Causa (prod, 29/10): a degustação do titular ficou ENCERRADA (consultations_used=1, direito PA
-- EXPIRED, sessão PAID FINISHED), mas a elegibilidade da consulta grátis 207
-- (eva_patient_clinic_trial_eligibility) e a prontidão (eva_clinic_patient_readiness) só olham
-- sessão com access_kind='TRIAL' e direito PA vivo. A degustação abre o PA como PAID, então as
-- duas voltaram a dizer "consulta grátis disponível"; o clique cai no
-- eva_patient_clinic_trial_prepare, que recusa (403 patient_clinic_trial_unavailable, pelo vínculo
-- na clínica parceira).
--
-- Correção: um teste único "consulta grátis já usada" (degustação ativada pelo cliente ou pelo
-- mesmo CPF, ou cliente já cadastrado na clínica sem consulta grátis 207 em preparo) entra na
-- elegibilidade, na prontidão e no preparo. 1 por CPF, só titular (o preparo já barra dependente).
-- Atrás da flag NOVA eva.portal_planos_pos_degustacao (desligada, por empresa): desligada, nada muda.
-- Só leitura: nenhuma linha gravada, nenhum provedor chamado, nenhuma cobrança.
begin;

-- dono: Ederson (Diretoria) liga por empresa; ligada, quem já usou a degustação deixa de ver a
-- consulta grátis no portal e vê os planos.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.portal_planos_pos_degustacao', false, '{"release":"eva_trem_49_20261029"}'::jsonb)
on conflict (flag_key) do nothing;

-- SECURITY INVOKER: só é chamada de dentro das três RPCs DEFINER abaixo (que já leem estas
-- tabelas privadas); nenhum papel da API tem EXECUTE.
create function private.eva_clinic_free_visit_used(
  p_empresa_id uuid, p_product_id uuid, p_client_id uuid, p_cpf_sha256 text default null)
returns boolean language sql stable security invoker set search_path='' as $$
  select coalesce(private.eva_chips_flag(p_empresa_id, 'eva.portal_planos_pos_degustacao'), false)
    and (
      exists(select 1 from private.eva_clinic_degustacoes d
        where d.empresa_id=p_empresa_id and d.product_id=p_product_id
          and d.portal_activated_at is not null
          and (d.client_id=p_client_id or (p_cpf_sha256 is not null and d.cpf_sha256=p_cpf_sha256)))
      or (exists(select 1 from public.eva_clinic_provider_bindings b
            where b.empresa_id=p_empresa_id and b.product_id=p_product_id and b.client_id=p_client_id
              and b.provider_key='MOBIMEDICAL')
          and not exists(select 1 from private.eva_clinic_trial_provisionings t
            where t.empresa_id=p_empresa_id and t.product_id=p_product_id and t.client_id=p_client_id)));
$$;
revoke all on function private.eva_clinic_free_visit_used(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;

-- Troca de texto exata (falha se o trecho não existir uma vez só; segurança conferida).
create function private.eva_f50_free_visit_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'f50_free_visit_patch_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'f50_free_visit_patch_security_changed: %', p_target;
  end if;
end; $$;
revoke all on function private.eva_f50_free_visit_patch(regprocedure, text, text) from public, anon, authenticated, service_role;

-- Elegibilidade (o portal decide a oferta por ela).
select private.eva_f50_free_visit_patch('public.eva_patient_clinic_trial_eligibility()',
 $old$x.access_kind='TRIAL');$old$,
 $new$x.access_kind='TRIAL')
   and not private.eva_clinic_free_visit_used((s->>'empresaId')::uuid,(s->>'productId')::uuid,(s->>'clientId')::uuid,h);$new$);

-- Prontidão (trialAvailable e o status PAYMENT_REQUIRED).
select private.eva_f50_free_visit_patch('public.eva_clinic_patient_readiness(uuid,uuid,uuid)',
 $old$  ) into v_trial;$old$,
 $new$  ) and not private.eva_clinic_free_visit_used(p_empresa_id, p_product_id, v_beneficiary) into v_trial;$new$);

-- Preparo: a mesma regra, inclusive pelo CPF (uma degustação por CPF).
select private.eva_f50_free_visit_patch('public.eva_patient_clinic_trial_prepare(boolean)',
 $old$ then raise exception 'patient_clinic_trial_unavailable' using errcode='42501'; end if;$old$,
 $new$  or private.eva_clinic_free_visit_used((scope->>'empresaId')::uuid,(scope->>'productId')::uuid,(scope->>'clientId')::uuid,h)
 then raise exception 'patient_clinic_trial_unavailable' using errcode='42501'; end if;$new$);

drop function private.eva_f50_free_visit_patch(regprocedure, text, text);

notify pgrst, 'reload schema';
commit;
