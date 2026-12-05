-- Conversões para Meta CAPI e Google Ads (20261026320000): estrutura, grants e flag desligado; o
-- gatilho do ledger enfileira um pedido idempotente por destino e marco; o mesmo PIX por dois
-- eventos não duplica; o claim só entrega hash SHA-256 e exige consentimento LGPD; retry e
-- revogação. Sintético, desfeito no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Estrutura, RLS e grants ───────────────────────────────────────────────────────────────
select extensions.ok((select relrowsecurity from pg_class where oid=t::regclass),format('%s tem RLS',t))
 from unnest(array['private.eva_ads_conversion_jobs','private.eva_ads_lead_attribution','private.eva_ads_conversion_event_map']) t;
select extensions.ok(not has_table_privilege(r,t,p),format('%s sem %s em %s',r,p,t))
 from unnest(array['anon','authenticated','service_role']) r,unnest(array['SELECT','INSERT','UPDATE','DELETE']) p,
  unnest(array['private.eva_ads_conversion_jobs','private.eva_ads_lead_attribution']) t;
select extensions.hasnt_column('private','eva_ads_conversion_jobs',c,format('a fila nunca guarda %s',c))
 from unnest(array['phone','email','contact_number','contact_name','cpf']) c;
select extensions.ok(has_function_privilege('service_role',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE')
 and not has_function_privilege('authenticated',f,'EXECUTE'),format('%s só service_role',f))
 from unnest(array['public.eva_ads_conversion_claim(text[],integer)','public.eva_ads_conversion_finish(uuid,uuid,text,text)',
  'public.eva_ads_lead_attribution_record(uuid,uuid,jsonb,jsonb,text)']) f;
select extensions.ok(has_function_privilege('authenticated','public.eva_ads_conversion_summary(uuid,timestamptz,timestamptz)','EXECUTE')
 and not has_function_privilege('anon','public.eva_ads_conversion_summary(uuid,timestamptz,timestamptz)','EXECUTE'),'resumo só para usuário logado');
select extensions.ok(not has_function_privilege(r,f,'EXECUTE'),format('%s não executa %s',r,f))
 from unnest(array['anon','authenticated','service_role']) r,
  unnest(array['private.eva_ads_conversion_on_ledger()','private.eva_ads_lead_hashed_contact(uuid,uuid)',
   'private.eva_ads_conversion_resolve(public.eva_event_ledger,text)']) f;
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.ads_conversions'),false,'flag nasce desligado');
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.ads_conversions_google'),false,'flag do Google nasce desligada');
select extensions.has_trigger('public','eva_event_ledger','eva_ads_conversion_on_ledger','o ledger dispara a fila');

-- ── Fixture ───────────────────────────────────────────────────────────────────────────────
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('ad000000-0000-4000-8000-000000000001','authenticated','authenticated','owner.ads@example.invalid',now(),now());
insert into public.crm_empresas(id,name,slug,active) values
 ('ad100000-0000-4000-8000-000000000001','Ads Test','ads-test',true),
 ('ad100000-0000-4000-8000-000000000002','Ads Other','ads-other',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values ('ad400000-0000-4000-8000-000000000001','Ads','ad000000-0000-4000-8000-000000000001','ad100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('ad500000-0000-4000-8000-000000000001','ad400000-0000-4000-8000-000000000001','Novo','ad100000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,primary_email) values
 ('ad600000-0000-4000-8000-000000000001','ad100000-0000-4000-8000-000000000001','ad400000-0000-4000-8000-000000000001','ad500000-0000-4000-8000-000000000001','Lead Anúncio','(41) 99234-5678',' Lead.Anuncio@Exemplo.com.br '),
 ('ad600000-0000-4000-8000-000000000002','ad100000-0000-4000-8000-000000000001','ad400000-0000-4000-8000-000000000001','ad500000-0000-4000-8000-000000000001','Lead Sem Clique','41991110000',null);
select set_config('test.empresa','ad100000-0000-4000-8000-000000000001',true);

create function pg_temp.as_service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.jwt.claim.role','service_role',true);
end; $$;
create function pg_temp.as_nobody() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','',true);
 perform set_config('request.jwt.claim.role','',true);
end; $$;
create function pg_temp.emit(p_empresa uuid,p_type text,p_payload jsonb) returns uuid language sql as $$
 insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload)
 values(p_empresa,'crm.lead',null,p_type,p_payload) returning id;
$$;
create function pg_temp.jobs(p_lead uuid,p_conversion text default null) returns integer language sql as $$
 select count(*)::integer from private.eva_ads_conversion_jobs where lead_id=p_lead and (p_conversion is null or conversion=p_conversion);
$$;
create function pg_temp.due() returns void language sql as $$
 update private.eva_ads_conversion_jobs set next_attempt_at=now()-interval '1 second' where status='PENDING';
$$;

-- ── Flag desligado: nada entra na fila ────────────────────────────────────────────────────
select pg_temp.emit(current_setting('test.empresa')::uuid,'lead.created','{"lead_id":"ad600000-0000-4000-8000-000000000001","source":"LANDING"}');
select extensions.is(pg_temp.jobs('ad600000-0000-4000-8000-000000000001'),0,'flag off: lead.created não enfileira');

-- ── Flag ligado: um pedido por destino, idempotente ───────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values(current_setting('test.empresa')::uuid,'eva.ads_conversions',true);
-- Sem a flag do Google só a Meta entra na fila.
select pg_temp.emit(current_setting('test.empresa')::uuid,'lead.created','{"lead_id":"ad600000-0000-4000-8000-000000000002","source":"LANDING"}');
select extensions.is((select array_agg(destination order by destination) from private.eva_ads_conversion_jobs
 where lead_id='ad600000-0000-4000-8000-000000000002'),array['META'],'flag Google off: só META é enfileirada');
delete from private.eva_ads_conversion_jobs where lead_id='ad600000-0000-4000-8000-000000000002';
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values(current_setting('test.empresa')::uuid,'eva.ads_conversions_google',true);
select pg_temp.emit(current_setting('test.empresa')::uuid,'lead.created','{"lead_id":"ad600000-0000-4000-8000-000000000002","source":"LANDING"}');
select extensions.is((select array_agg(destination order by destination) from private.eva_ads_conversion_jobs
 where lead_id='ad600000-0000-4000-8000-000000000002'),array['GOOGLE','META'],'flag Google on: GOOGLE volta a ser enfileirada, sem código novo');
delete from private.eva_ads_conversion_jobs where lead_id='ad600000-0000-4000-8000-000000000002';
select pg_temp.emit(current_setting('test.empresa')::uuid,'lead.created','{"lead_id":"ad600000-0000-4000-8000-000000000001","source":"LANDING"}');
select pg_temp.emit(current_setting('test.empresa')::uuid,'lead.created','{"lead_id":"ad600000-0000-4000-8000-000000000001","source":"LANDING"}');
select extensions.is(pg_temp.jobs('ad600000-0000-4000-8000-000000000001','Lead'),2,'Lead: um pedido Meta e um Google, evento repetido não duplica');
select extensions.is((select event_key from private.eva_ads_conversion_jobs where lead_id='ad600000-0000-4000-8000-000000000001' and destination='META'),
 'lead:lead:ad600000-0000-4000-8000-000000000001','event_id estável para deduplicar com o pixel');

-- Lead de outra empresa no payload: ignorado.
select pg_temp.emit('ad100000-0000-4000-8000-000000000002','lead.created','{"lead_id":"ad600000-0000-4000-8000-000000000002"}');
select extensions.is(pg_temp.jobs('ad600000-0000-4000-8000-000000000002'),0,'lead de outra empresa não entra');
-- Evento não mapeado: ignorado.
select pg_temp.emit(current_setting('test.empresa')::uuid,'lead.owner_changed','{"lead_id":"ad600000-0000-4000-8000-000000000002"}');
select extensions.is(pg_temp.jobs('ad600000-0000-4000-8000-000000000002'),0,'evento fora do mapa não entra');

-- Purchase: valor do PIX; o mesmo pagamento pelo evento canônico e pelo do Asaas não duplica.
select pg_temp.emit(current_setting('test.empresa')::uuid,'payment.received','{"client_id":"ad600000-0000-4000-8000-000000000001","paymentId":"pay_abc","amount_cents":3990}');
select pg_temp.emit(current_setting('test.empresa')::uuid,'finance.asaas_payment.received','{"clientId":"ad600000-0000-4000-8000-000000000001","inboxId":"inbox-1","grossAmountCents":3990}');
select extensions.is(pg_temp.jobs('ad600000-0000-4000-8000-000000000001','Purchase'),2,'Purchase: um por destino, sem duplicar o mesmo PIX');
select extensions.is((select value_cents from private.eva_ads_conversion_jobs where lead_id='ad600000-0000-4000-8000-000000000001' and conversion='Purchase' and destination='META'),
 3990::bigint,'Purchase leva o valor em centavos');
-- Cortesia, valor zero e dependente nunca viram Purchase.
select pg_temp.emit(current_setting('test.empresa')::uuid,'payment.received','{"client_id":"ad600000-0000-4000-8000-000000000002","paymentId":"pay_c1","amount_cents":3990,"billingMode":"COURTESY"}');
select pg_temp.emit(current_setting('test.empresa')::uuid,'payment.received','{"client_id":"ad600000-0000-4000-8000-000000000002","paymentId":"pay_c2","amount_cents":0}');
select pg_temp.emit(current_setting('test.empresa')::uuid,'payment.received','{"client_id":"ad600000-0000-4000-8000-000000000002","paymentId":"pay_c3","amount_cents":3990,"clientStatus":"DEPENDENTE"}');
select extensions.is(pg_temp.jobs('ad600000-0000-4000-8000-000000000002','Purchase'),0,'cortesia, valor zero e dependente não contam como venda');
select pg_temp.emit(current_setting('test.empresa')::uuid,'trial.started','{"client_id":"ad600000-0000-4000-8000-000000000002"}');
select extensions.is(pg_temp.jobs('ad600000-0000-4000-8000-000000000002','StartTrial'),2,'StartTrial entra pela degustação');

-- ── Claim: só service_role ────────────────────────────────────────────────────────────────
select pg_temp.as_nobody();
select extensions.throws_ok($q$select public.eva_ads_conversion_claim(array['META'],10)$q$,'42501',null,'sem service_role o claim é recusado');
select pg_temp.as_service();
select pg_temp.due();
select extensions.is(jsonb_array_length(public.eva_ads_conversion_claim(array['META'],10)->'records'),0,
 'sem consentimento registrado nada sai (espera até 24 h)');
select extensions.is((select count(*)::integer from private.eva_ads_conversion_jobs where status='PENDING'),6,'os pedidos esperam na fila');

-- Captação grava clique e consentimento.
select extensions.throws_ok($q$select public.eva_ads_lead_attribution_record(current_setting('test.empresa')::uuid,'ad600000-0000-4000-8000-000000000001','{}','{"granted":true}')$q$,
 '22023','ads_attribution_consent_version_required','consentimento exige a versão do texto');
select extensions.is(public.eva_ads_lead_attribution_record(current_setting('test.empresa')::uuid,'ad600000-0000-4000-8000-000000000001',
 '{"fbclid":"IwAR0abcdefgh","gclid":"Cj0KCQjwabcdefgh","utm_source":"meta","utm_campaign":"mobimedical-out","clickAt":"2026-10-24T15:00:00Z"}',
 '{"granted":true,"version":"anuncios-v1"}')->>'consent','GRANTED','captação registra o consentimento');
select public.eva_ads_lead_attribution_record(current_setting('test.empresa')::uuid,'ad600000-0000-4000-8000-000000000002',
 '{"utm_source":"google"}','{"granted":true,"version":"anuncios-v1"}');

select pg_temp.due();
create temp table claimed on commit drop as select public.eva_ads_conversion_claim(array['META'],10) c;
select extensions.is(jsonb_array_length((select c->'records' from claimed)),3,'Meta: Lead, Purchase e StartTrial reivindicados');
select extensions.is((select r#>>'{user,phSha256}' from claimed,jsonb_array_elements(c->'records') r where r->>'conversion'='Lead'),
 encode(extensions.digest('5541992345678','sha256'),'hex'),'telefone normalizado E.164 e com hash');
select extensions.is((select r#>>'{user,phE164Sha256}' from claimed,jsonb_array_elements(c->'records') r where r->>'conversion'='Lead'),
 encode(extensions.digest('+5541992345678','sha256'),'hex'),'hash com + para o Google');
select extensions.is((select r#>>'{user,emSha256}' from claimed,jsonb_array_elements(c->'records') r where r->>'conversion'='Lead'),
 encode(extensions.digest('lead.anuncio@exemplo.com.br','sha256'),'hex'),'e-mail minúsculo, sem espaço e com hash');
select extensions.ok((select c::text from claimed) !~* '(99234|exemplo\.com|Lead Anúncio)','o claim não entrega dado pessoal em claro');
select extensions.is((select r#>>'{click,fbclid}' from claimed,jsonb_array_elements(c->'records') r where r->>'conversion'='Lead'),
 'IwAR0abcdefgh','o fbclid gravado no lead vai junto');

-- Google sem gclid em lugar nenhum: SKIPPED. Com toque da captação (gclid): vai com o gclid do toque.
create temp table claimed_g1 on commit drop as select public.eva_ads_conversion_claim(array['GOOGLE'],10) c;
select extensions.is((select last_code from private.eva_ads_conversion_jobs where lead_id='ad600000-0000-4000-8000-000000000002' and destination='GOOGLE'),
 'google_click_id_missing','Google sem gclid não é enviado');

-- Finish: retry com backoff, lease perdido.
select extensions.is(public.eva_ads_conversion_finish((r->>'jobId')::uuid,(r->>'leaseId')::uuid,'RETRY','meta_http_503')->>'status','PENDING',
 'RETRY volta para a fila') from claimed,jsonb_array_elements(c->'records') r where r->>'conversion'='Lead';
select extensions.is((select attempts from private.eva_ads_conversion_jobs where lead_id='ad600000-0000-4000-8000-000000000001' and conversion='Lead' and destination='META'),
 1,'a tentativa é contada');
select extensions.throws_ok(format($q$select public.eva_ads_conversion_finish(%L,gen_random_uuid(),'SUCCEEDED','meta_sent')$q$,r->>'jobId'),
 '55000','ads_conversion_lease_lost','lease errado é recusado') from claimed,jsonb_array_elements(c->'records') r where r->>'conversion'='Purchase';
select extensions.is(public.eva_ads_conversion_finish((r->>'jobId')::uuid,(r->>'leaseId')::uuid,'SUCCEEDED','meta_sent')->>'status','SUCCEEDED',
 'envio confirmado fecha o pedido') from claimed,jsonb_array_elements(c->'records') r where r->>'conversion'='Purchase';
select extensions.ok(exists(select 1 from public.eva_event_ledger where event_type='ads.conversion.succeeded'
 and payload->>'lead_id'='ad600000-0000-4000-8000-000000000001' and payload::text !~* '(99234|exemplo)'),'ledger registra o envio sem dado pessoal');

-- Clique vindo da captação (crm_lead_acquisition_touches) é usado quando a atribuição não tem clique.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('ad600000-0000-4000-8000-000000000003','ad100000-0000-4000-8000-000000000001','ad400000-0000-4000-8000-000000000001','ad500000-0000-4000-8000-000000000001','Lead Toque','41988887777');
insert into public.crm_lead_acquisition_touches(empresa_id,lead_id,source_key,capture_kind,channel,gclid,fbclid,utm_source,external_key,outcome)
 values('ad100000-0000-4000-8000-000000000001','ad600000-0000-4000-8000-000000000003','landing','form','ANUNCIO_GOOGLE','Cj0KCQjwtoque1234','IwARtoque1234','google','touch-ads-test-1','created');
select pg_temp.emit(current_setting('test.empresa')::uuid,'trial.started','{"client_id":"ad600000-0000-4000-8000-000000000003"}');
select pg_temp.as_service();
select public.eva_ads_lead_attribution_record(current_setting('test.empresa')::uuid,'ad600000-0000-4000-8000-000000000003','{}','{"granted":true,"version":"anuncios-v1"}');
select pg_temp.due();
create temp table claimed_g on commit drop as select public.eva_ads_conversion_claim(array['GOOGLE'],10) c;
select extensions.is((select r#>>'{click,gclid}' from claimed_g,jsonb_array_elements(c->'records') r
  where r->>'conversion'='StartTrial'),'Cj0KCQjwtoque1234','Google usa o gclid do toque da captação');
select extensions.is((select r#>>'{utm,source}' from claimed_g,jsonb_array_elements(c->'records') r
  where r->>'conversion'='StartTrial'),'google','UTM do toque acompanha o envio');

-- Revogação: o que não saiu não sai mais.
select public.eva_ads_lead_attribution_record(current_setting('test.empresa')::uuid,'ad600000-0000-4000-8000-000000000001','{}','{"granted":false}');
select extensions.is((select count(*)::integer from private.eva_ads_conversion_jobs where lead_id='ad600000-0000-4000-8000-000000000001' and status='PENDING'),
 0,'revogar o consentimento cancela os pendentes');

select * from extensions.finish();
rollback;
