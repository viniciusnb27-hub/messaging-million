-- Trem vender, frente cobranca (2.4-H): 1ª cobrança vencida não trava mais o portal. Flag nova
-- eva.checkout_cobranca_vencida, desligada.
--
-- A regra deixa pagar em até 30 dias (docs/empresa/financeiro.md §4.1), mas a reconciliação do checkout
-- recusa cobrança OVERDUE: o paciente nunca vê o PIX e o id da assinatura se perde a cada tentativa.
--
-- Com a flag ligada, a edge eva-patient-plan-checkout reconcilia com unissuableIsUnknown e aceita
-- OVERDUE, e o finish aceita parcela 'overdue'. Sem isso a edge passaria e o banco recusaria, porque
-- PAYMENT_OVERDUE marca a parcela como overdue (20261026160000).
--
-- A edge consulta a flag por esta RPC. Falha na leitura conta como desligada.
--
-- SECURITY DEFINER (justificativa): as duas funções leem a flag da empresa no schema private. A RPC
-- pública só atende service_role e só devolve um booleano; o helper não tem EXECUTE para papéis da
-- API. O remendo mantém OID, dono e GRANT do comando. Migration só aditiva.
--
-- dono: a Diretoria liga eva.checkout_cobranca_vencida por empresa junto com o deploy da edge eva-patient-plan-checkout.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.checkout_cobranca_vencida', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create function private.eva_patient_plan_checkout_installment_open(p_empresa uuid, p_status text)
returns boolean language sql stable security definer set search_path='' as $$
  select p_status is not distinct from 'pending'
    or (p_status is not distinct from 'overdue'
        and private.eva_chips_flag(p_empresa, 'eva.checkout_cobranca_vencida'))
$$;
revoke all on function private.eva_patient_plan_checkout_installment_open(uuid, text)
  from public, anon, authenticated, service_role;

create function public.eva_patient_plan_checkout_overdue_enabled(p_empresa_id uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  return coalesce(private.eva_chips_flag(p_empresa_id, 'eva.checkout_cobranca_vencida'), false);
end; $$;
revoke all on function public.eva_patient_plan_checkout_overdue_enabled(uuid) from public, anon, authenticated;
grant execute on function public.eva_patient_plan_checkout_overdue_enabled(uuid) to service_role;

do $patch$
declare v_target regprocedure := 'public.eva_patient_plan_checkout_command(uuid,text,jsonb)'::regprocedure;
  v_def text := pg_catalog.pg_get_functiondef(v_target); v_acl aclitem[]; v_owner oid;
  v_old text := $o$if i.status not in ('DISPATCHING','UNKNOWN') or c.status is distinct from 'draft' or n.status is distinct from 'pending' or n.external_charge_id is not null then$o$;
  v_new text := $n$if i.status not in ('DISPATCHING','UNKNOWN') or c.status is distinct from 'draft' or not private.eva_patient_plan_checkout_installment_open(c.empresa_id,n.status) or n.external_charge_id is not null then$n$;
begin
  select p.proacl, p.proowner into v_acl, v_owner from pg_catalog.pg_proc p where p.oid = v_target;
  if strpos(v_def, v_old) = 0 or strpos(substr(v_def, strpos(v_def, v_old) + length(v_old)), v_old) > 0 then
    raise exception 'checkout_overdue_patch_mismatch';
  end if;
  execute replace(v_def, v_old, v_new);
  if not exists (select 1 from pg_catalog.pg_proc p where p.oid = v_target
      and p.proacl is not distinct from v_acl and p.proowner = v_owner) then
    raise exception 'checkout_overdue_patch_identity_changed';
  end if;
end;
$patch$;

notify pgrst, 'reload schema';
commit;
