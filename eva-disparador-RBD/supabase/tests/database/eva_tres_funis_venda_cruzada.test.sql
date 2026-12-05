-- Três funis e venda cruzada (20261110270000): as regras chegaram às funções de importação.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(
  pg_get_functiondef('private.eva_campaign_import_leads_batch_core(uuid, text, jsonb, jsonb)'::regprocedure)
    like '%pl.product_key = upper(coalesce(v_filters ->> ''product'', ''mobimedical''))%',
  'ser cliente só tira da campanha do mesmo produto');
select ok(
  pg_get_functiondef('private.eva_campaign_import_leads_batch_core(uuid, text, jsonb, jsonb)'::regprocedure)
    like '%c.sent_at > now() - interval ''90 days''%',
  'disparo de outro produto só bloqueia por 90 dias');
select ok(
  pg_get_functiondef('public.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb)'::regprocedure)
    like '%''tipo_pessoa'', r.tipo_pessoa%',
  'a campanha guarda se é MEI ou empresa');

select * from finish();
rollback;
