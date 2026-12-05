-- Base de Leads organizada (28/10): SÓ entra na campanha quem tem WhatsApp confirmado.
--
-- A Base fica no Cofre (fora do Supabase): ficha única por telefone/CNPJ, validação de WhatsApp pelo
-- job da VPS e faixas P1/P2/P3. Esta migration cobre só a parte da Eva:
--   1. a RPC que importa o lote da Base na campanha passa a exigir whatsapp_confirmado = true em cada
--      linha. A linha sem a confirmação nunca chega ao núcleo: sai contada como
--      sem_whatsapp_confirmado. É a defesa do banco; o Cofre já só entrega confirmados e o servidor
--      da Eva confere de novo;
--   2. cada contato importado guarda a faixa (P1/P2), a fonte (ifood/receita/planilha), o produto, o
--      segmento e a praça do piloto (Curitiba ou Porto Alegre) em custom_vars, para o painel do cartão
--      "Base de Leads" mostrar quem respondeu e quem comprou, separado por praça;
--   3. eva_base_leads_funnel e eva_base_leads_funnel_region: por fonte e faixa, e por produto x DDD,
--      cidade, praça ou segmento, quantos foram disparados, responderam e compraram. Só contagens,
--      só Diretoria ou dono.
-- O núcleo continua sendo a função do S4 (20261028300000), renomeada e fechada no schema private.
-- Nenhum provedor é chamado, nenhuma flag é ligada, nenhuma mensagem sai.

begin;

alter function public.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb) set schema private;
alter function private.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb)
  rename to eva_campaign_import_leads_batch_core;
revoke all on function private.eva_campaign_import_leads_batch_core(uuid, text, jsonb, jsonb)
  from public, anon, authenticated;

-- SECURITY DEFINER (justificativa): o núcleo está fechado no schema private e quem decide a
-- Diretoria é ele (private.eva_campaign_is_director, 42501); este wrapper só filtra as linhas sem
-- confirmação de WhatsApp antes de chamá-lo e grava faixa, fonte, produto, segmento e praça nos
-- contatos que acabaram de entrar. A assinatura pública não muda.
create or replace function public.eva_campaign_import_leads_batch(
  p_campaign_id uuid, p_batch_key text, p_filters jsonb, p_rows jsonb
) returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_in jsonb;
  v_dropped integer;
  v_res jsonb;
  v_product text := case when p_filters ->> 'product' ~ '^[a-z0-9_]{2,30}$' then p_filters ->> 'product' end;
begin
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    return private.eva_campaign_import_leads_batch_core(p_campaign_id, p_batch_key, p_filters, p_rows);
  end if;
  select coalesce(jsonb_agg(e.v order by e.o), '[]'::jsonb) into v_in
    from jsonb_array_elements(p_rows) with ordinality as e(v, o)
   where jsonb_typeof(e.v) = 'object' and e.v ->> 'whatsapp_confirmado' = 'true';
  v_dropped := jsonb_array_length(p_rows) - jsonb_array_length(v_in);

  v_res := private.eva_campaign_import_leads_batch_core(p_campaign_id, p_batch_key, p_filters, v_in);

  update public.blast_contacts c
     set custom_vars = coalesce(c.custom_vars, '{}'::jsonb) || jsonb_strip_nulls(
           jsonb_build_object('faixa', r.faixa, 'fonte_base', r.fonte, 'whatsapp', 'confirmado',
                              'produto', v_product, 'segmento', r.segmento, 'praca', r.praca))
    from (select regexp_replace(coalesce(e.v ->> 'cnpj', ''), '\D', '', 'g') as cnpj,
                 case when e.v ->> 'faixa' in ('P1', 'P2') then e.v ->> 'faixa' end as faixa,
                 case when e.v ->> 'fonte' in ('ifood', 'receita', 'planilha') then e.v ->> 'fonte' end as fonte,
                 case when e.v ->> 'segment' ~ '^[a-z0-9_]{2,40}$' then e.v ->> 'segment' end as segmento,
                 case when e.v ->> 'praca' ~ '^[a-z0-9_]{2,40}$' then e.v ->> 'praca' end as praca
            from jsonb_array_elements(v_in) as e(v)) r
   where c.campaign_id = p_campaign_id and r.cnpj <> '' and c.source_cnpj_digits = r.cnpj
     and c.source_system = 'cofre_receita_mei';

  if v_dropped > 0 then
    v_res := v_res || jsonb_build_object(
      'received', coalesce((v_res ->> 'received')::integer, 0) + v_dropped,
      'excluded', coalesce(v_res -> 'excluded', '{}'::jsonb)
                  || jsonb_build_object('sem_whatsapp_confirmado', v_dropped));
  end if;
  return v_res;
end $$;
revoke all on function public.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb) from public, anon;
grant execute on function public.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb) to authenticated;

-- Painel: por fonte e faixa, disparados, responderam e compraram (só o que a Eva sabe).
-- Comprou = o telefone é de um lead que já teve plano pago (pagante, inadimplente, suspenso ou
-- cancelado), pela fonte única eva_client_status_resolve. Contatos de antes da validação (sem faixa)
-- saem como "sem_faixa".
-- SECURITY DEFINER (justificativa): lê contatos de campanha, identidades de lead e o status do cliente,
-- que o chamador não lê por inteiro. Só Diretoria ou dono (42501) e só contagens, sem telefone.
create or replace function public.eva_base_leads_funnel(p_empresa_id uuid)
returns table (origin text, band text, dispatched integer, replied integer, bought integer)
language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
begin
  if p_empresa_id is null or not private.eva_campaign_is_director(p_empresa_id, auth.uid()) then
    raise exception 'base_leads_director_required' using errcode = '42501';
  end if;
  return query
  select coalesce(c.custom_vars ->> 'fonte_base', 'receita') as origin,
         coalesce(c.custom_vars ->> 'faixa', 'sem_faixa') as band,
         count(*)::integer as dispatched,
         (count(*) filter (where c.status::text = 'replied'))::integer as replied,
         (count(*) filter (where exists (
            select 1 from public.crm_lead_identities i
             where i.empresa_id = p_empresa_id and i.kind = 'phone'
               and i.canonical_value in (c.phone, substr(c.phone, 3))
               and (public.eva_client_status_resolve(p_empresa_id, i.lead_id) ->> 'status')
                   in ('PAGANTE', 'INADIMPLENTE', 'SUSPENSO', 'CANCELADO'))))::integer as bought
    from public.blast_contacts c
    join public.blast_campaigns k on k.id = c.campaign_id
   where k.empresa_id = p_empresa_id and c.source_system = 'cofre_receita_mei'
     and c.status::text in ('sent', 'replied', 'delivery_unknown')
   group by 1, 2
   order by 1, 2;
end $$;
revoke all on function public.eva_base_leads_funnel(uuid) from public, anon;
grant execute on function public.eva_base_leads_funnel(uuid) to authenticated;

-- Painel por produto x DDD, cidade, praça do piloto ou segmento: disparados, responderam e compraram. O
-- DDD vem do telefone do contato; a cidade é a que o núcleo grava no custom_vars; praça e segmento, o
-- wrapper acima. Só contagens, só Diretoria ou dono.
-- SECURITY DEFINER (justificativa): mesma leitura do funil por fonte (contatos de campanha, identidades
-- de lead e status do cliente), com a mesma conferência de Diretoria (42501).
create or replace function public.eva_base_leads_funnel_region(
  p_empresa_id uuid, p_product text, p_by text
) returns table (region text, dispatched integer, replied integer, bought integer)
language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
begin
  if p_empresa_id is null or not private.eva_campaign_is_director(p_empresa_id, auth.uid()) then
    raise exception 'base_leads_director_required' using errcode = '42501';
  end if;
  if p_by not in ('ddd', 'cidade', 'praca', 'segmento') or p_product !~ '^[a-z0-9_]{2,30}$' then
    raise exception 'base_leads_invalid_request' using errcode = '22023';
  end if;
  return query
  select case when p_by = 'ddd' then substr(c.phone, 3, 2)
              when p_by = 'praca' then coalesce(nullif(c.custom_vars ->> 'praca', ''), '-')
              when p_by = 'segmento' then coalesce(nullif(c.custom_vars ->> 'segmento', ''), '-')
              else coalesce(nullif(c.custom_vars ->> 'uf', ''), '--') || '/'
                   || coalesce(upper(nullif(c.custom_vars ->> 'cidade', '')), '-') end as region,
         count(*)::integer as dispatched,
         (count(*) filter (where c.status::text = 'replied'))::integer as replied,
         (count(*) filter (where exists (
            select 1 from public.crm_lead_identities i
             where i.empresa_id = p_empresa_id and i.kind = 'phone'
               and i.canonical_value in (c.phone, substr(c.phone, 3))
               and (public.eva_client_status_resolve(p_empresa_id, i.lead_id) ->> 'status')
                   in ('PAGANTE', 'INADIMPLENTE', 'SUSPENSO', 'CANCELADO'))))::integer as bought
    from public.blast_contacts c
    join public.blast_campaigns k on k.id = c.campaign_id
   where k.empresa_id = p_empresa_id and c.source_system = 'cofre_receita_mei'
     and coalesce(c.custom_vars ->> 'produto', 'mobimedical') = p_product
     and c.status::text in ('sent', 'replied', 'delivery_unknown')
   group by 1
   order by 2 desc, 1
   limit 60;
end $$;
revoke all on function public.eva_base_leads_funnel_region(uuid, text, text) from public, anon;
grant execute on function public.eva_base_leads_funnel_region(uuid, text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
