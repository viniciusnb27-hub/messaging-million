-- Três funis na mesma base: MobiMedical, FreeMobi e Cardápio Digital. Não envia mensagem nem liga
-- nada; só organiza o funil e o que pode entrar numa campanha em rascunho.
--   * Cria o funil do Cardápio Digital (chave MOBIPEDIDOS) nas empresas que já têm o funil Freemobi.
--   * Venda cruzada: ser cliente de um produto só tira da campanha do mesmo produto. Quem recebeu
--     disparo de outro produto volta a poder entrar depois de 90 dias.
--   * A campanha guarda se o contato é MEI ou empresa e se tem iFood.

do $$
declare
  v record;
  v_pipeline uuid;
  v_stage text;
  v_pos integer;
begin
  for v in
    select p.empresa_id, p.owner_id from public.pipelines p
     where p.product_key = 'FREEMOBI' and p.archived_at is null
       and not exists (select 1 from public.pipelines x
                        where x.empresa_id = p.empresa_id and x.product_key = 'MOBIPEDIDOS'
                          and x.archived_at is null)
  loop
    insert into public.pipelines (name, owner_id, position, empresa_id, product_key)
    values ('Cardápio Digital', v.owner_id,
      coalesce((select max(position) + 1 from public.pipelines where empresa_id = v.empresa_id), 0),
      v.empresa_id, 'MOBIPEDIDOS')
    returning id into v_pipeline;
    v_pos := 0;
    foreach v_stage in array array['Novo', 'Qualificação', 'Proposta', 'Fechado'] loop
      insert into public.pipeline_stages (pipeline_id, empresa_id, name, position, color)
      values (v_pipeline, v.empresa_id, v_stage, v_pos,
        case v_pos when 0 then 'slate' when 1 then 'blue' when 2 then 'amber' else 'mint' end);
      v_pos := v_pos + 1;
    end loop;
  end loop;
end $$;

-- O produto da campanha vem do filtro do público (mobimedical, freemobi, mobipedidos): a coluna
-- blast_campaigns.product_key guarda outra coisa (a oferta do agente) e não casa com o funil.
-- As duas funções recebem só as regras acima. Partem da definição instalada para não reescrever o
-- resto; se um trecho esperado não existir, a migration falha em vez de publicar pela metade.
do $$
declare
  v_def text;
  v_new text;
begin
  v_def := pg_get_functiondef(
    'private.eva_campaign_import_leads_batch_core(uuid, text, jsonb, jsonb)'::regprocedure);

  v_new := replace(v_def,
    $f$        and (c.status::text in ('sent', 'replied', 'delivery_unknown')
             or (c.status::text in ('pending', 'processing') and k.archived_at is null$f$,
    $f$        and ((c.status::text in ('sent', 'replied', 'delivery_unknown')
              and (coalesce(k.source_query #>> '{filters,product}', 'mobimedical')
                     = coalesce(v_filters ->> 'product', 'mobimedical')
                   or c.sent_at > now() - interval '90 days'))
             or (c.status::text in ('pending', 'processing') and k.archived_at is null$f$);
  if v_new = v_def then
    raise exception 'eva_tres_funis: trecho de quem já recebeu não encontrado';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$      join public.crm_lead_identities i on i.empresa_id = v_campaign.empresa_id and i.kind = 'phone'
       and i.canonical_value in (m.phone, substr(m.phone, 3))
     where m.reason is null
  loop$f$,
    $f$      join public.crm_lead_identities i on i.empresa_id = v_campaign.empresa_id and i.kind = 'phone'
       and i.canonical_value in (m.phone, substr(m.phone, 3))
      join public.crm_leads l on l.id = i.lead_id
      join public.pipelines pl on pl.id = l.pipeline_id
     where m.reason is null
       and pl.product_key = upper(coalesce(v_filters ->> 'product', 'mobimedical'))
  loop$f$);
  if v_new = v_def then
    raise exception 'eva_tres_funis: trecho de cliente não encontrado';
  end if;
  execute v_new;

  v_def := pg_get_functiondef(
    'public.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb)'::regprocedure);

  v_new := replace(v_def,
    $f$'produto', v_product, 'segmento', r.segmento, 'praca', r.praca))$f$,
    $f$'produto', v_product, 'segmento', r.segmento, 'praca', r.praca,
                              'tipo_pessoa', r.tipo_pessoa, 'tem_ifood', r.tem_ifood))$f$);
  if v_new = v_def then
    raise exception 'eva_tres_funis: trecho das marcas não encontrado';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$case when e.v ->> 'fonte' in ('ifood', 'receita', 'planilha') then e.v ->> 'fonte' end as fonte,$f$,
    $f$case when e.v ->> 'fonte' ~ '^[a-z0-9_]{2,30}$' then e.v ->> 'fonte' end as fonte,
                 case when e.v ->> 'tipo_pessoa' in ('mei', 'empresa') then e.v ->> 'tipo_pessoa' end as tipo_pessoa,
                 case when e.v ->> 'tem_ifood' in ('true', 'false') then (e.v ->> 'tem_ifood')::boolean end as tem_ifood,$f$);
  if v_new = v_def then
    raise exception 'eva_tres_funis: trecho da fonte não encontrado';
  end if;
  execute v_new;
end
$$;
