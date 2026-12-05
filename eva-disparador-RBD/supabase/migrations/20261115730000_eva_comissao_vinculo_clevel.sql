-- Comissão semanal passa a usar o vínculo (CLT/PJ/MEI) registrado pelo C-Level.
--
-- Decisão do dono (09/11/2026): "Sim, a partir da próxima semana". O fechamento semanal
-- (private.eva_finance_weekly_commission_snapshot, 20261015060400 + 20261019200000) lia o tipo de
-- private.eva_sales_seller_profiles.employment_type. Agora, para semanas que COMEÇAM em 16/11/2026 ou
-- depois, lê o vínculo atual de private.eva_user_employment_links; sem vínculo marcado, cai no tipo do
-- perfil, como hoje. Semanas que começam antes do corte seguem exatamente como estavam.
--
-- Como:
--   1. private.eva_finance_employment_link_cutover(): a data de corte, num lugar só (mudar o corte =
--      nova migration que recria só esta função).
--   2. private.eva_finance_effective_employment_type(empresa, usuário, tipo do perfil, início da semana):
--      devolve o tipo do vínculo (só se started_at <= fim da semana) ou, senão, o do perfil, em maiúsculas (CLT/PJ/MEI; PJ_HOME_OFFICE do perfil legado passa como está e o
--      fechamento continua mapeando para PJ).
--   3. Corpo vivo do snapshot corrigido no lugar (mesma técnica de 20261019200000): as 10 leituras de
--      upper(profile.employment_type) viram a chamada ao helper com p_week_start. Dono, ACL e assinatura
--      ficam; a migration aborta se o corpo não bater.
--
-- O que NÃO muda: o perfil de vendedor (employment_type não é tocado, ver 20261115720000), semanas já
-- abertas ou fechadas, tiers/planos, nenhum dado. Sem flag, sem Edge, sem pg_cron.
-- Atenção (área financeira): o vínculo do C-Level passa a definir CLT x PJ x MEI na comissão a partir do corte.
-- Rollback: forward-fix.

begin;

create or replace function private.eva_finance_employment_link_cutover()
returns date
language sql
immutable
set search_path = ''
as $fn$
  select date '2026-11-16';
$fn$;
revoke all on function private.eva_finance_employment_link_cutover()
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê private.eva_user_employment_links, que o authenticated não alcança;
-- só funções private do fechamento chamam este helper e ele não tem EXECUTE para os papéis da API.
-- Vínculo que começa no futuro (started_at depois do fim da semana) não vale antes da hora.
create or replace function private.eva_finance_effective_employment_type(
  p_empresa_id uuid, p_user_id uuid, p_profile_type text, p_week_start date
)
returns text
language sql
stable
security definer
set search_path = ''
as $fn$
  select case
    when p_week_start >= private.eva_finance_employment_link_cutover()
      then coalesce((select l.employment_type from private.eva_user_employment_links l
                      where l.empresa_id = p_empresa_id and l.user_id = p_user_id
                         and l.started_at <= p_week_start + 6),
                    upper(p_profile_type))
    else upper(p_profile_type)
  end;
$fn$;
revoke all on function private.eva_finance_effective_employment_type(uuid, uuid, text, date)
  from public, anon, authenticated, service_role;

do $patch$
declare
  v_fn regprocedure := 'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure;
  v_marker constant text := 'upper(profile.employment_type)';
  v_replacement constant text :=
    'private.eva_finance_effective_employment_type(profile.empresa_id,profile.seller_user_id,profile.employment_type,p_week_start)';
  v_def text := pg_catalog.pg_get_functiondef(v_fn);
  v_owner oid;
  v_acl aclitem[];
  v_count integer;
begin
  select p.proowner, p.proacl into v_owner, v_acl from pg_catalog.pg_proc p where p.oid = v_fn;
  if strpos(v_def, 'eva_finance_effective_employment_type') > 0 then
    raise exception 'comissao_vinculo_already_patched';
  end if;
  v_count := (length(v_def) - length(replace(v_def, v_marker, ''))) / length(v_marker);
  if v_count <> 10 then
    raise exception 'comissao_vinculo_definition_mismatch: % ocorrencias (esperado 10)', v_count;
  end if;
  execute replace(v_def, v_marker, v_replacement);
  if not exists (select 1 from pg_catalog.pg_proc p
                  where p.oid = v_fn and p.proowner = v_owner and p.proacl is not distinct from v_acl) then
    raise exception 'comissao_vinculo_identity_changed';
  end if;
end;
$patch$;

commit;
