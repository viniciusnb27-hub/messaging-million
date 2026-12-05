-- eva_permissoes_authenticated_20261020: duas permissões do papel authenticated que
-- quebram só em produção (os testes rodam como postgres e não veem).
--
-- 1. Ficha do lead, aba Histórico. O authenticated não tem USAGE no schema private
--    (revogado em 20260712150000/20260713235017/20260822090000), mas os três wrappers
--    public eram SECURITY INVOKER e citavam private.* no corpo. Em prod (19/10, com
--    SET LOCAL ROLE authenticated) os três dão 42501 "permission denied for schema private":
--      * crm_get_lead_identities e crm_find_lead_duplicates continuam INVOKER (a RLS de
--        crm_leads/crm_lead_identities segue valendo: vendedor só vê os próprios leads);
--        só sai a chamada a private.crm_has_empresa_access, que a RLS já cobre. A exigência
--        de auth.uid() mantém o service_role sem retorno, como antes.
--      * crm_get_lead_timeline só delega para private.crm_get_lead_timeline, que já é
--        SECURITY DEFINER e confere private.crm_has_empresa_access. O authenticated não tem
--        privilégio em crm_lead_audit_events, então o wrapper precisa ser DEFINER; ele não
--        lê nada além do que a função private já autoriza. GRANT só authenticated/service_role.
-- 2. Plano de chips (/devices/plano). Em prod o authenticated tem SELECT por coluna em
--    public.agents e a coluna empresa_id ficou de fora (criada depois do GRANT por coluna).
--    O filtro .eq("empresa_id") da tela dá 42501 "permission denied for table agents" e a
--    lista de agentes fica vazia. empresa_id não é segredo; a RLS continua filtrando linhas.
--    Em bancos onde o authenticated já tem SELECT na tabela inteira (repo/CI) é um no-op.
--
-- Não lê nem grava dados, não apaga nada, não toca segredos, Edge Functions nem provedores.

begin;

create or replace function public.crm_get_lead_identities(p_lead_id uuid)
returns table (
  id uuid,
  kind text,
  canonical_value text,
  display_value text,
  verified_at timestamptz,
  first_seen_at timestamptz,
  last_seen_at timestamptz
)
language sql
stable
security invoker
set search_path = pg_catalog, public
as $$
  select identity_row.id,
         identity_row.kind,
         identity_row.canonical_value,
         identity_row.display_value,
         identity_row.verified_at,
         identity_row.first_seen_at,
         identity_row.last_seen_at
  from public.crm_lead_identities identity_row
  join public.crm_leads lead on lead.id = identity_row.lead_id
  where identity_row.lead_id = p_lead_id
    and identity_row.empresa_id = lead.empresa_id
    and (select auth.uid()) is not null
  order by identity_row.kind, identity_row.last_seen_at desc, identity_row.id
$$;
revoke all on function public.crm_get_lead_identities(uuid) from public, anon;
grant execute on function public.crm_get_lead_identities(uuid) to authenticated, service_role;

create or replace function public.crm_find_lead_duplicates(p_lead_id uuid)
returns table (
  lead_id uuid,
  contact_name text,
  contact_number text,
  primary_email text,
  matched_on text[]
)
language sql
stable
security invoker
set search_path = pg_catalog, public
as $$
  with target as (
    select lead.*,
           regexp_replace(coalesce(lead.contact_number, ''), '[^0-9]', '', 'g') as normalized_phone,
           lower(btrim(coalesce(lead.primary_email, ''))) as normalized_email
    from public.crm_leads lead
    where lead.id = p_lead_id
      and (select auth.uid()) is not null
  )
  select candidate.id,
         candidate.contact_name,
         candidate.contact_number,
         candidate.primary_email,
         array_remove(array[
           case when target.normalized_phone <> ''
                     and regexp_replace(coalesce(candidate.contact_number, ''), '[^0-9]', '', 'g') = target.normalized_phone
                then 'phone' end,
           case when target.normalized_email <> ''
                     and lower(btrim(coalesce(candidate.primary_email, ''))) = target.normalized_email
                then 'email' end
         ], null)::text[]
  from target
  join public.crm_leads candidate
    on candidate.empresa_id = target.empresa_id
   and candidate.id <> target.id
  where (
      target.normalized_phone <> ''
      and regexp_replace(coalesce(candidate.contact_number, ''), '[^0-9]', '', 'g') = target.normalized_phone
    ) or (
      target.normalized_email <> ''
      and lower(btrim(coalesce(candidate.primary_email, ''))) = target.normalized_email
    )
  order by candidate.updated_at desc, candidate.id
  limit 25
$$;
revoke all on function public.crm_find_lead_duplicates(uuid) from public, anon;
grant execute on function public.crm_find_lead_duplicates(uuid) to authenticated, service_role;

alter function public.crm_get_lead_timeline(uuid, integer) security definer;
alter function public.crm_get_lead_timeline(uuid, integer) set search_path = pg_catalog, public, private;
revoke all on function public.crm_get_lead_timeline(uuid, integer) from public, anon;
grant execute on function public.crm_get_lead_timeline(uuid, integer) to authenticated, service_role;

grant select (empresa_id) on public.agents to authenticated;

commit;
