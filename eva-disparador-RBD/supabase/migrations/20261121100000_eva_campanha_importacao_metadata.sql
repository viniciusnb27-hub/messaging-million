-- Importação da Base de Leads: grava blast_contacts.metadata (17/11/2026).
-- Contrato: chaves que o blast-processor lê em leadFromContact (mei, razao_social, cnae, cidade,
-- nome_fantasia, tem_ifood, porte, primeiro_nome). Até aqui a importação gravava só custom_vars e o
-- metadata ficava vazio; o compositor de mensagens variadas caía no texto fixo, sem nome.
--   * razao_social: a razão social da Receita enviada à parte pelo Cofre (ficha.nome prefere a fantasia),
--     sem o prefixo do CNPJ dos MEIs ("64.164.298 RICHARD ..."); sem o campo, não grava (nunca usa o nome);
--   * primeiro_nome: só o que o Cofre mandou (sócio-administrador PF dos não-MEI), só letras, com
--     inicial maiúscula; o do MEI não é gravado aqui: o processor calcula pela razão social, com as
--     regras de primeiroNomeMei (palavras de empresa, vogais, letra tripla);
--   * tem_ifood nunca volta de true para false numa reimportação;
--   * custom_vars continuam como estão.
-- Parte da definição instalada do wrapper público: se um trecho esperado não existir, a migration
-- falha em vez de publicar pela metade. Não envia mensagem, não liga flag nem provedor.

begin;

do $$
declare
  v_def text;
  v_new text;
begin
  v_def := pg_get_functiondef(
    'public.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb)'::regprocedure);

  v_new := replace(v_def,
    $f$                 case when e.v ->> 'segment' ~ '^[a-z0-9_]{2,40}$' then e.v ->> 'segment' end as segmento,$f$,
    $f$                 nullif(left(btrim(coalesce(e.v ->> 'nome_fantasia', '')), 120), '') as nome_fantasia,
                 nullif(left(btrim(coalesce(e.v ->> 'razao_social', '')), 150), '') as razao_social,
                 case when e.v ->> 'porte' in ('mei', 'me', 'epp', 'demais') then e.v ->> 'porte' end as porte,
                 case when e.v ->> 'primeiro_nome' ~ '^[A-Za-zÀ-ÖØ-öø-ÿ]{2,30}$' then e.v ->> 'primeiro_nome' end as primeiro_nome,
                 case when e.v ->> 'segment' ~ '^[a-z0-9_]{2,40}$' then e.v ->> 'segment' end as segmento,$f$);
  if v_new = v_def then
    raise exception 'eva_importacao_metadata: trecho do segmento na importação não encontrado';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$         custom_vars = coalesce(c.custom_vars, '{}'::jsonb) || jsonb_strip_nulls($f$,
    $f$         metadata = coalesce(c.metadata, '{}'::jsonb) || jsonb_strip_nulls(jsonb_build_object(
           'mei', coalesce(r.tipo_pessoa, 'mei') <> 'empresa',
           'razao_social', nullif(btrim(regexp_replace(coalesce(r.razao_social, ''), '^\d{2}\.\d{3}\.\d{3}\s+', '')), ''),
           'cnae', nullif(c.custom_vars ->> 'cnae', ''),
           'cidade', nullif(c.custom_vars ->> 'cidade', ''),
           'nome_fantasia', r.nome_fantasia,
           'tem_ifood', case when r.tem_ifood is true or c.metadata ->> 'tem_ifood' = 'true'
                             then true else r.tem_ifood end,
           'porte', r.porte,
           'primeiro_nome', case when coalesce(r.tipo_pessoa, 'mei') = 'empresa'
                                 then initcap(lower(r.primeiro_nome)) end)),
         custom_vars = coalesce(c.custom_vars, '{}'::jsonb) || jsonb_strip_nulls($f$);
  if v_new = v_def then
    raise exception 'eva_importacao_metadata: update de custom_vars da importação não encontrado';
  end if;
  execute v_new;
end
$$;

notify pgrst, 'reload schema';
commit;
