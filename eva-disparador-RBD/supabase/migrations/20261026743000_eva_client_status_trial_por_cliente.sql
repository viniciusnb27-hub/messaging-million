-- Status do cliente: a degustação passa a ser lida por cliente, não pela empresa inteira.
--
-- Problema: public.eva_client_status_resolve (uma linha de status) chamava
-- private.eva_clinic_trial_active(empresa) e private.eva_clinic_trial_ended(empresa) e só
-- depois filtrava por cliente. Essas duas funções são SECURITY DEFINER (o planner não as
-- expande), então CADA cliente resolvia as degustações de TODA a empresa. Com a carteira
-- inteira (eva_client_status sem lista de clientes) o custo é clientes x degustações; com 130 mil
-- leads a tela de Clientes estoura o statement timeout.
--
-- Correção: duas funções irmãs com o filtro de cliente dentro da consulta, mesmo corpo e mesma
-- porta de acesso (service_role ou quem acessa a empresa), e o resolve passa a chamá-las. O
-- resultado de cada cliente é idêntico ao anterior (pgTAP confere linha a linha). As funções
-- por empresa continuam como estão. Nenhuma regra de negócio, tabela, GRANT ou flag muda.
--
-- Patch do texto vivo de public.eva_client_status_resolve: cada trecho tem de aparecer uma
-- única vez; dono, ACL, SECURITY DEFINER, volatilidade e search_path ficam iguais.
begin;

-- SECURITY DEFINER (justificativa): lê tabelas do schema private, sem USAGE para authenticated.
-- Só devolve o cliente pedido e só para service_role ou quem acessa a empresa. Sem EXECUTE para
-- os papéis da API: só o resolve (DEFINER) a chama.
create function private.eva_clinic_trial_active_one(p_empresa uuid,p_client uuid)
returns table(client_id uuid,trial_until timestamptz,kind text)
language sql stable security definer set search_path='' as $$
  select x.client_id,x.trial_until,x.kind from (
    select d.client_id,d.ends_at trial_until,d.kind from private.eva_clinic_degustacoes d
    where d.empresa_id=p_empresa and d.client_id=p_client and d.status='ATIVA' and private.eva_clinic_degustacao_live(d)
    union all
    -- Trial 207 antigo (consentimento no portal): provisionado e sem consulta encerrada.
    select t.client_id,null::timestamptz,'CONSULTA' from private.eva_clinic_trial_provisionings t
    where t.empresa_id=p_empresa and t.client_id=p_client and t.status='VERIFIED'
      and not exists(select 1 from private.eva_clinic_degustacoes d where d.empresa_id=t.empresa_id and d.client_id=t.client_id)
      and not exists(select 1 from private.eva_clinic_consultation_terminal_receipts r
        join private.eva_clinic_emergency_sessions s on s.id=r.attempt_id and s.access_kind='TRIAL'
        where r.empresa_id=t.empresa_id and r.product_id=t.product_id and r.client_id=t.client_id)) x
  where auth.role() is not distinct from 'service_role' or private.crm_has_empresa_access(p_empresa);
$$;
revoke all on function private.eva_clinic_trial_active_one(uuid,uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): igual à anterior, para a degustação que acabou.
create function private.eva_clinic_trial_ended_one(p_empresa uuid,p_client uuid)
returns table(client_id uuid,ended_at timestamptz)
language sql stable security definer set search_path='' as $$
  select x.client_id,max(x.ended_at) from (
    select d.client_id,coalesce(d.closed_at,d.ends_at,d.updated_at) ended_at from private.eva_clinic_degustacoes d
    where d.empresa_id=p_empresa and d.client_id=p_client
      and (d.status='ENCERRADA' or (d.status='ATIVA' and not private.eva_clinic_degustacao_live(d)))
    union all
    -- Trial 207 antigo: a consulta grátis terminou.
    select r.client_id,coalesce(r.ended_at,r.created_at) from private.eva_clinic_consultation_terminal_receipts r
    join private.eva_clinic_emergency_sessions s on s.id=r.attempt_id and s.access_kind='TRIAL'
    where r.empresa_id=p_empresa and r.client_id=p_client
      and not exists(select 1 from private.eva_clinic_degustacoes d where d.empresa_id=r.empresa_id and d.client_id=r.client_id)) x
  where auth.role() is not distinct from 'service_role' or private.crm_has_empresa_access(p_empresa)
  group by x.client_id;
$$;
revoke all on function private.eva_clinic_trial_ended_one(uuid,uuid) from public,anon,authenticated,service_role;

create function private.eva_client_status_trial_patch(p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
  t regprocedure:='public.eva_client_status_resolve(uuid,uuid)'::regprocedure;
begin
  select * into strict b from pg_catalog.pg_proc where oid=t;
  d:=pg_catalog.pg_get_functiondef(t);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'client_status_trial_patch_mismatch'; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=t;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'client_status_trial_security_changed'; end if;
end; $$;
revoke all on function private.eva_client_status_trial_patch(text,text) from public,anon,authenticated,service_role;

select private.eva_client_status_trial_patch(
 $old$from private.eva_clinic_trial_active(p_empresa) t$old$,
 $new$from private.eva_clinic_trial_active_one(p_empresa,p_client_id) t$new$);
select private.eva_client_status_trial_patch(
 $old$from private.eva_clinic_trial_ended(p_empresa) t where t.client_id=p_client_id$old$,
 $new$from private.eva_clinic_trial_ended_one(p_empresa,p_client_id) t$new$);

drop function private.eva_client_status_trial_patch(text,text);

notify pgrst,'reload schema';
commit;
