-- Desempenho: métricas da lista de campanhas calculadas no banco.
--
-- Problema: a tela /blasts baixava TODOS os contatos de TODAS as campanhas (e depois os leads
-- deles num .in() com milhares de ids). Com disparo em massa isso passa do limite de 1000
-- linhas do PostgREST (números errados em silêncio) e estoura o tamanho da URL (tela girando).
--
-- Solução: uma função só, que devolve uma linha por campanha. SECURITY INVOKER de propósito:
-- a RLS de blast_contacts e crm_leads continua valendo para quem chama; nada de DEFINER.
begin;

create or replace function public.eva_blast_campaign_metrics(p_campaign_ids uuid[])
returns table (campaign_id uuid, sent bigint, replies bigint, closed_customers bigint)
language sql
stable
security invoker
set search_path = public, pg_temp
as $$
  select c.campaign_id,
         count(*) filter (where c.status in ('sent','replied')),
         count(*) filter (where c.status = 'replied'),
         count(distinct c.lead_id) filter (
           where c.status in ('sent','replied') and l.lifecycle_status = 'won')
    from public.blast_contacts c
    left join public.crm_leads l on l.id = c.lead_id
   where c.campaign_id = any (coalesce(p_campaign_ids[1:200], '{}'::uuid[]))
   group by c.campaign_id
$$;

revoke all on function public.eva_blast_campaign_metrics(uuid[]) from public, anon;
grant execute on function public.eva_blast_campaign_metrics(uuid[]) to authenticated;

comment on function public.eva_blast_campaign_metrics(uuid[]) is
  'Enviados, respostas e clientes fechados por campanha (até 200). SECURITY INVOKER: respeita a RLS.';

commit;
