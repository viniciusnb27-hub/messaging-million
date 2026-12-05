-- Status do cliente: vencida a carência, INADIMPLENTE vira SUSPENSO (revisão de 25/10, item 2).
--
-- Antes: SUSPENSO só saía de eva_finance_contracts.status='suspended', que nada grava. O
-- autosync da LSX (20261026250000) segurava INADIMPLENTE para sempre (HOLD GRACE_PERIOD) e
-- ninguém perdia acesso.
--
-- Regra do dono (25/10): INADIMPLENTE é tratado pelo CRM. Depois da carência vira SUSPENSO e
-- perde acesso na LSX. A carência é configurável por empresa; o padrão é 10 dias depois do
-- vencimento mais antigo em aberto. Durante a carência (vencimento + 1 até vencimento + 10) o
-- status é INADIMPLENTE e a LSX fica como está; no 11º dia é SUSPENSO, o mapa da LSX diz
-- inativo e a reconciliação existente inativa (estado ATRASADO, sem HOLD).
--
-- * private.eva_client_status_settings: carência por empresa (0 a 60 dias). Sem linha vale 10.
-- * public.eva_client_status_grace_set: a Diretoria muda a carência, com motivo e evento.
-- * public.eva_client_status_settings: leitura da carência para quem é membro da empresa.
-- * public.eva_client_status_resolve (patch do texto vivo, ocorrências exatas):
--   - SUSPENSO também quando hoje (São Paulo) > vencimento mais antigo + carência;
--   - status_since do SUSPENSO derivado = primeiro dia sem acesso;
--   - detail.suspension_on = primeiro dia de SUSPENSO;
--   - a parcela avulsa do upgrade (eva_patient_plan_upgrade) não conta como vencimento, como no
--     estado financeiro (20261024270500).
-- CANCELADO continua sem nada, e cortesia vencida continua OPORTUNIDADE (nada aqui muda isso).
-- Sem provedor, segredo ou cobrança. Nenhum status é gravado à mão.
begin;

create table private.eva_client_status_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete restrict,
  suspension_grace_days integer not null default 10 check (suspension_grace_days between 0 and 60),
  reason text not null check (length(btrim(reason)) between 3 and 500),
  updated_by_user_id uuid references auth.users(id),
  updated_at timestamptz not null default now()
);
alter table private.eva_client_status_settings enable row level security;
create policy eva_client_status_settings_no_direct_access on private.eva_client_status_settings
  for all using (false) with check (false);
revoke all on private.eva_client_status_settings from public,anon,authenticated,service_role;

-- Carência da empresa em dias (padrão 10). Sem EXECUTE para os papéis da API: só as funções
-- DEFINER do status a chamam.
create function private.eva_client_status_grace_days(p_empresa uuid)
returns integer language sql stable set search_path='' as $$
  select coalesce((select s.suspension_grace_days from private.eva_client_status_settings s where s.empresa_id=p_empresa),10);
$$;
revoke all on function private.eva_client_status_grace_days(uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): grava em private.eva_client_status_settings (schema private,
-- sem GRANT). Autoriza dentro: só a Diretoria (private.eva_patient_principal_assert). EXECUTE só
-- para authenticated.
create function public.eva_client_status_grace_set(p_empresa uuid,p_days integer,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_before integer;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if p_days is null or p_days not between 0 and 60 then
    raise exception 'client_status_grace_days_invalid' using errcode='22023'; end if;
  if length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
    raise exception 'client_status_grace_reason_required' using errcode='22023'; end if;
  v_before:=private.eva_client_status_grace_days(p_empresa);
  insert into private.eva_client_status_settings(empresa_id,suspension_grace_days,reason,updated_by_user_id,updated_at)
  values(p_empresa,p_days,btrim(p_reason),auth.uid(),now())
  on conflict(empresa_id) do update set suspension_grace_days=excluded.suspension_grace_days,reason=excluded.reason,
    updated_by_user_id=excluded.updated_by_user_id,updated_at=now();
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa,'empresa',p_empresa,'client_status.grace_changed','CLEVEL_DECISION',
    jsonb_build_object('empresa_id',p_empresa,'actor',auth.uid(),'source','diretoria',
      'grace_days_before',v_before,'grace_days_after',p_days),auth.uid());
  return jsonb_build_object('graceDays',p_days,'graceDaysBefore',v_before,'externalEffects',false);
end; $$;
revoke all on function public.eva_client_status_grace_set(uuid,integer,text) from public,anon,service_role;
grant execute on function public.eva_client_status_grace_set(uuid,integer,text) to authenticated;

-- SECURITY DEFINER (justificativa): lê private.eva_client_status_settings; exige membro ativo da
-- empresa (ou service_role) e devolve só o número de dias. EXECUTE só authenticated e service_role.
create function public.eva_client_status_settings(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if auth.role() is distinct from 'service_role'
    and not coalesce(private.eva_is_member(p_empresa,auth.uid()),false) then
    raise exception 'client_status_access_denied' using errcode='42501';
  end if;
  return jsonb_build_object('graceDays',private.eva_client_status_grace_days(p_empresa),'defaultGraceDays',10,
    'externalEffects',false);
end; $$;
revoke all on function public.eva_client_status_settings(uuid) from public,anon;
grant execute on function public.eva_client_status_settings(uuid) to authenticated,service_role;

-- Patch do texto vivo de public.eva_client_status_resolve: cada trecho tem de aparecer uma
-- única vez; dono, ACL, SECURITY DEFINER, volatilidade e search_path ficam iguais.
create function private.eva_client_status_carencia_patch(p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
  t regprocedure:='public.eva_client_status_resolve(uuid,uuid)'::regprocedure;
begin
  select * into strict b from pg_catalog.pg_proc where oid=t;
  d:=pg_catalog.pg_get_functiondef(t);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'client_status_carencia_patch_mismatch'; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=t;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'client_status_carencia_security_changed'; end if;
end; $$;
revoke all on function private.eva_client_status_carencia_patch(text,text) from public,anon,authenticated,service_role;

select private.eva_client_status_carencia_patch(
 $old$        and i.due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date;$old$,
 $new$        and i.due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date
        and i.legacy_source is distinct from 'eva_patient_plan_upgrade';$new$);

select private.eva_client_status_carencia_patch(
 $old$    v_status:=case when v_contract.status='suspended' then 'SUSPENSO' else 'INADIMPLENTE' end;
    v_since:=case when v_status='SUSPENSO' then v_contract.updated_at else v_overdue::timestamptz end;$old$,
 $new$    -- 20261026490000: past the grace period (default 10 days after the oldest open due date) it is SUSPENSO.
    v_status:=case when v_contract.status='suspended'
      or (v_overdue is not null and (pg_catalog.now() at time zone 'America/Sao_Paulo')::date
        >v_overdue+private.eva_client_status_grace_days(p_empresa))
      then 'SUSPENSO' else 'INADIMPLENTE' end;
    v_since:=case when v_contract.status='suspended' then v_contract.updated_at
      when v_status='SUSPENSO' then ((v_overdue+private.eva_client_status_grace_days(p_empresa)+1)::timestamp at time zone 'America/Sao_Paulo')
      else v_overdue::timestamptz end;$new$);

select private.eva_client_status_carencia_patch(
 $old$'overdue_since',v_overdue,$old$,
 $new$'overdue_since',v_overdue,'suspension_on',case when v_overdue is not null and v_contract.status is distinct from 'suspended'
        then v_overdue+private.eva_client_status_grace_days(p_empresa)+1 end,$new$);

drop function private.eva_client_status_carencia_patch(text,text);

notify pgrst,'reload schema';
commit;
