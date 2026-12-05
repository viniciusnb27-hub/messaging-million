-- Modelo padrao das conversas passa a ser gpt-6-luna (reserva gpt-6.1-terra).
-- O gpt-4o-mini esta descontinuado. Precos publicos de tabela (estimativa), US$ por milhao de tokens.
insert into public.ai_model_cost_rates(provider,model,input_per_million_usd,cached_input_per_million_usd,
  output_per_million_usd,effective_from,source_url)
select r.provider, r.model, r.input, r.cached, r.output, timestamptz '2026-09-22 00:00:00+00', r.url
  from (values
    ('openai','gpt-6-luna',0.10,0.01,0.50,'https://developers.openai.com/api/docs/models/gpt-6-luna'),
    ('openai','gpt-6.1-terra',1.00,0.10,5.00,'https://developers.openai.com/api/docs/models')
  ) as r(provider,model,input,cached,output,url)
 where not exists (select 1 from public.ai_model_cost_rates x
                    where x.provider=r.provider and x.model=r.model);

alter table public.conversation_insights alter column model set default 'gpt-6-luna';
