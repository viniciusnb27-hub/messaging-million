-- eva_meta_social_inbound_20261031 (F15, marco 40): lead do Instagram/Facebook (Lead Ads e mensagens
-- diretas) entra direto na Eva pela Edge meta-social-webhook, que usa o inbound existente
-- (eva_lead_intake_submit para Lead Ads, crm-inbound-lead para mensagens).
--
-- O que entra: a flag eva.meta_social_inbound (DESLIGADA por padrão e por empresa) e a RPC
-- public.eva_meta_social_gate, que diz à Edge se existe fonte ativa com a flag ligada. Com a flag
-- desligada a Edge responde 404 sem nem conferir assinatura. A fonte é a mesma tabela da captação
-- (private.eva_lead_intake_sources.meta_page_ids): o dono põe ali o id da página do Facebook e o id
-- da conta do Instagram Business. Nenhum provedor é chamado aqui; nenhum segredo é lido.
--
-- SECURITY DEFINER (justificativa): a tabela de fontes é private (RLS, sem GRANT). EXECUTE só para
-- service_role (a Edge). Devolve apenas enabled, source_key e empresa_id, sem dado pessoal.

begin;

-- dono: Ederson liga por empresa (private.eva_feature_flag_overrides) depois de configurar o app
-- do Meta e os segredos da Edge. Desligada, o webhook responde 404.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values ('eva.meta_social_inbound', false, jsonb_build_object(
  'description', 'Recebe lead do Instagram/Facebook (Lead Ads e mensagens) pela Edge meta-social-webhook.',
  'release', 'eva_trem_47_20261029'))
on conflict (flag_key) do nothing;

-- Mesma página em fontes de duas empresas: o gate recusa (enabled=false); o lead de uma empresa nunca
-- cai em outra. O gatilho abaixo impede o cadastro novo duplicado.
create or replace function public.eva_meta_social_gate(p_ids text[] default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with m as (
    select s.source_key, s.empresa_id, s.created_at
      from private.eva_lead_intake_sources s
     where s.active
       and private.eva_patient_plan_flag(s.empresa_id, 'eva.meta_social_inbound')
       and (p_ids is null or s.meta_page_ids && p_ids)
  )
  select case
    when p_ids is null then jsonb_build_object('enabled', exists (select 1 from m))
    when (select count(distinct empresa_id) from m) = 1 and not exists (
        select 1 from private.eva_lead_intake_sources o
         where o.meta_page_ids && p_ids and o.empresa_id <> (select empresa_id from m limit 1))
      then (select jsonb_build_object('enabled', true, 'source_key', source_key, 'empresa_id', empresa_id)
              from m order by created_at limit 1)
    else jsonb_build_object('enabled', false)
  end;
$$;
revoke all on function public.eva_meta_social_gate(text[]) from public, anon, authenticated;
grant execute on function public.eva_meta_social_gate(text[]) to service_role;

create or replace function private.eva_meta_page_ids_unique()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if cardinality(new.meta_page_ids) > 0 and exists (
    select 1 from private.eva_lead_intake_sources o
     where o.id <> new.id and o.empresa_id <> new.empresa_id and o.meta_page_ids && new.meta_page_ids) then
    raise exception 'meta_page_id_em_outra_empresa' using errcode = '23505';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_meta_page_ids_unique() from public, anon, authenticated;
drop trigger if exists eva_meta_page_ids_unique on private.eva_lead_intake_sources;
create trigger eva_meta_page_ids_unique before insert or update of meta_page_ids, empresa_id
  on private.eva_lead_intake_sources for each row execute function private.eva_meta_page_ids_unique();

-- Limite de leads por remetente e dia (3). O id do remetente fica só como hash.
create table if not exists private.eva_meta_social_dm_hits (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  sender_hash text not null check (sender_hash ~ '^[0-9a-f]{64}$'),
  day date not null default current_date,
  hits integer not null default 0,
  primary key (empresa_id, sender_hash, day)
);
alter table private.eva_meta_social_dm_hits enable row level security;
create policy eva_meta_social_dm_hits_deny on private.eva_meta_social_dm_hits
  as restrictive for all to public using (false) with check (false);
revoke all on private.eva_meta_social_dm_hits from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava em tabela private; EXECUTE só service_role (a Edge).
create or replace function public.eva_meta_social_dm_allow(p_empresa uuid, p_sender text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare v_hits integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  delete from private.eva_meta_social_dm_hits where day < current_date - 2;
  insert into private.eva_meta_social_dm_hits as h (empresa_id, sender_hash, hits)
  values (p_empresa, encode(extensions.digest(coalesce(p_sender, ''), 'sha256'), 'hex'), 1)
  on conflict (empresa_id, sender_hash, day) do update set hits = h.hits + 1
  returning hits into v_hits;
  return v_hits <= 3;
end;
$$;
revoke all on function public.eva_meta_social_dm_allow(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_meta_social_dm_allow(uuid, text) to service_role;

commit;
