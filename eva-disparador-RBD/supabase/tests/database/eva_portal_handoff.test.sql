-- Synthetic database contract only: no patient, provider, or production data.
-- Pré-cadastro do site → cadastro no portal (20261031150000 e 20261031150100):
--   1. passagem de uso único (emitir e trocar): só service role, hash do token, uso único,
--      validade, 5 tentativas, limite por IP, nome e telefone apagados depois do uso;
--   2. registration.completed uma vez por conta do autocadastro, com o lead que o gatilho das
--      conversões (CompleteRegistration) e os Fluxos acham;
--   3. gatilhos novos dos Fluxos: cadastro_portal_concluido, consulta_gratis_liberada e
--      consulta_solicitada (pedido de consulta), matriculados a partir do ledger;
--   4. limpeza LGPD limitada nas duas RPCs;
--   5. (20261031150400) origem do lead no payload do registration.completed; falha do gatilho
--      contada em private.eva_portal_conversion_failures; flag eva.portal_handoff_whatsapp desligada.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
end; $$;
create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.as_nobody() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','',true);
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.sha(p text) returns text language sql as $$
  select encode(extensions.digest(p,'sha256'),'hex') $$;

-- ── 1. Grants, RLS e atributos ────────────────────────────────────────────────────────────────
select extensions.ok(
  (select bool_and(has_function_privilege('service_role',p,'execute')
     and not has_function_privilege('authenticated',p,'execute')
     and not has_function_privilege('anon',p,'execute')
     and not has_function_privilege('public',p,'execute'))
   from unnest(array['public.eva_portal_handoff_issue(uuid,uuid,text,text,text)'::regprocedure,
                     'public.eva_portal_handoff_redeem(text,text)'::regprocedure]) p),
  'emitir e trocar: só o service role executa');
select extensions.ok(
  (select bool_and(pr.prosecdef and pr.proconfig=array['search_path=""']) from pg_proc pr
   where pr.oid in ('public.eva_portal_handoff_issue(uuid,uuid,text,text,text)'::regprocedure,
                    'public.eva_portal_handoff_redeem(text,text)'::regprocedure,
                    'private.eva_portal_registration_completed_on_link()'::regprocedure)),
  'DEFINER com search_path vazio');
select extensions.ok(
  not has_function_privilege('service_role','private.eva_portal_registration_completed_on_link()','execute')
  and not has_function_privilege('authenticated','private.eva_portal_registration_completed_on_link()','execute'),
  'o gatilho do cadastro concluído não é chamável pela API');
select extensions.ok(
  (select bool_and(c.relrowsecurity) from pg_class c where c.oid in (
    'private.eva_portal_handoffs'::regclass,'private.eva_portal_handoff_redeem_budgets'::regclass,
    'private.eva_portal_registration_conversions'::regclass)),
  'RLS ligada nas tabelas novas');
select extensions.ok(
  (select bool_and(not has_table_privilege(r,t,'select') and not has_table_privilege(r,t,'insert')
     and not has_table_privilege(r,t,'update') and not has_table_privilege(r,t,'delete'))
   from unnest(array['anon','authenticated','service_role']) r,
        unnest(array['private.eva_portal_handoffs','private.eva_portal_handoff_redeem_budgets',
                      'private.eva_portal_registration_conversions']) t),
  'nenhum GRANT nas tabelas novas (nem para o service role)');
select extensions.ok(
  (select count(*) = 3 from pg_policies where schemaname='private' and tablename in
    ('eva_portal_handoffs','eva_portal_handoff_redeem_budgets','eva_portal_registration_conversions')
    and permissive='RESTRICTIVE' and qual='false'),
  'policy que nega tudo nas tabelas novas');
select extensions.ok(not exists(select 1 from information_schema.columns
  where table_schema='private' and table_name='eva_portal_handoffs' and column_name in ('token','raw_token')),
  'a tabela não tem coluna para o token cru');

-- ── Fixture ─────────────────────────────────────────────────────────────────────────────────
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('ef010000-0000-4000-8000-000000000001','authenticated','authenticated','owner.handoff@example.invalid',now(),now()),
 ('ef010000-0000-4000-8000-000000000002','authenticated','authenticated','patient1.handoff@example.invalid',now(),now()),
 ('ef010000-0000-4000-8000-000000000003','authenticated','authenticated','staff.handoff@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('ef010000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('ef010000-0000-4000-8000-000000000002','Synthetic patient',true),
 ('ef010000-0000-4000-8000-000000000003','Synthetic staff',true) on conflict(id) do update set active=true;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('ef010000-0000-4000-8000-000000000002','Synthetic patient',null,'5541977006001','52998224725','client','active','portal_self_registration'),
 ('ef010000-0000-4000-8000-000000000003','Synthetic staff',null,'5541977006002','11144477735','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values
 ('ef020000-0000-4000-8000-000000000001','Handoff clinic','handoff-clinic',true),
 ('ef020000-0000-4000-8000-000000000002','Handoff other','handoff-other',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('ef020000-0000-4000-8000-000000000001','ef010000-0000-4000-8000-000000000001','c_level',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,metadata)
 values ('ef020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('ef040000-0000-4000-8000-000000000001','Handoff','ef010000-0000-4000-8000-000000000001','ef020000-0000-4000-8000-000000000001'),
 ('ef040000-0000-4000-8000-000000000002','Handoff other','ef010000-0000-4000-8000-000000000001','ef020000-0000-4000-8000-000000000002');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('ef050000-0000-4000-8000-000000000001','ef040000-0000-4000-8000-000000000001','Synthetic','ef020000-0000-4000-8000-000000000001'),
 ('ef050000-0000-4000-8000-000000000002','ef040000-0000-4000-8000-000000000002','Synthetic','ef020000-0000-4000-8000-000000000002');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('ef060000-0000-4000-8000-000000000001','ef020000-0000-4000-8000-000000000001','ef040000-0000-4000-8000-000000000001',
  'ef050000-0000-4000-8000-000000000001','Synthetic Site Lead','5541977006001'),
 ('ef060000-0000-4000-8000-000000000002','ef020000-0000-4000-8000-000000000002','ef040000-0000-4000-8000-000000000002',
  'ef050000-0000-4000-8000-000000000002','Synthetic Other Lead','5541977006003'),
 ('ef060000-0000-4000-8000-000000000003','ef020000-0000-4000-8000-000000000001','ef040000-0000-4000-8000-000000000001',
  'ef050000-0000-4000-8000-000000000001','Synthetic Staff Lead','5541977006002');

-- ── 2. Emitir ───────────────────────────────────────────────────────────────────────────────
select pg_temp.as_user('ef010000-0000-4000-8000-000000000001');
select extensions.throws_ok($$select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001',
  'ef060000-0000-4000-8000-000000000001',pg_temp.sha('tok-a'),'Maria Site','5541977006001')$$,
  '42501',null,'usuário logado não emite passagem');
select extensions.throws_ok($$select public.eva_portal_handoff_redeem(pg_temp.sha('tok-a'),pg_temp.sha('ip-1'))$$,
  '42501',null,'usuário logado não troca passagem');
select pg_temp.as_nobody();
select extensions.throws_ok($$select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001',
  'ef060000-0000-4000-8000-000000000001',pg_temp.sha('tok-a'),'Maria Site','5541977006001')$$,
  '42501',null,'sem papel não emite passagem');

select pg_temp.as_service();
select extensions.is(public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000002',
  'ef060000-0000-4000-8000-000000000002',pg_temp.sha('tok-x'),'Maria Site','5541977006003')->>'reason','NOT_ELIGIBLE',
  'empresa sem o portal da MobiMedical: nada emitido');
select extensions.is(public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001',
  'ef060000-0000-4000-8000-000000000002',pg_temp.sha('tok-x'),'Maria Site','5541977006003')->>'reason','NOT_ELIGIBLE',
  'lead de outra empresa: nada emitido');
select extensions.is(public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001',
  'ef060000-0000-4000-8000-000000000001','not-a-hash','Maria Site','5541977006001')->>'reason','INVALID_INPUT',
  'hash fora do formato: nada emitido');
select extensions.is(public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001',
  'ef060000-0000-4000-8000-000000000001',pg_temp.sha('tok-x'),'Maria Site','554133334444')->>'reason','INVALID_INPUT',
  'telefone fixo ou fora do formato canônico: nada emitido');
select extensions.is(public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001',
  'ef060000-0000-4000-8000-000000000001',pg_temp.sha('tok-x'),'  ','5541977006001')->>'reason','INVALID_INPUT',
  'sem nome: nada emitido');
select extensions.is((select count(*)::integer from private.eva_portal_handoffs), 0, 'recusas não gravam nada');

create temp table issued as select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001',
  'ef060000-0000-4000-8000-000000000001',pg_temp.sha('tok-a'),'  Maria   da  Silva ','5541977006001') j;
select extensions.ok((select (j->>'issued')::boolean and (j->>'expiresAt')::timestamptz > clock_timestamp() + interval '29 minutes'
  and (j->>'expiresAt')::timestamptz <= clock_timestamp() + interval '30 minutes' from issued),
  'emite com validade de 30 minutos');
select extensions.is((select array_agg(k order by k) from issued, jsonb_object_keys(j) k), array['expiresAt','issued'],
  'a resposta não leva token nem lead');
select extensions.ok((select h.token_sha256=pg_temp.sha('tok-a') and h.display_name='Maria da Silva' and h.phone='5541977006001'
  and h.redeemed_at is null and h.redeem_attempts=0 from private.eva_portal_handoffs h),
  'guarda o hash, o nome normalizado e o telefone canônico');
select extensions.ok(not exists(select 1 from private.eva_portal_handoffs h where h::text like '%tok-a%'),
  'o token cru não aparece na linha');

-- ── 3. Trocar ───────────────────────────────────────────────────────────────────────────────
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('tok-wrong'),pg_temp.sha('ip-1')), '{}'::jsonb,
  'token errado: resposta vazia');
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('tok-a'),'bad-ip'), '{}'::jsonb,
  'IP fora do formato: resposta vazia');
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('tok-a'),pg_temp.sha('ip-1')),
  '{"fullName":"Maria da Silva","phone":"5541977006001"}'::jsonb, 'token certo: só nome e telefone');
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('tok-a'),pg_temp.sha('ip-1')), '{}'::jsonb,
  'uso único: a segunda troca volta vazia');
select extensions.ok((select h.redeemed_at is not null and h.scrubbed_at is not null and h.display_name is null and h.phone is null
  and h.redeem_attempts=2 from private.eva_portal_handoffs h where h.token_sha256=pg_temp.sha('tok-a')),
  'depois do uso, nome e telefone saem da linha e as tentativas ficam contadas');

-- Passagem anterior com 60 s ou mais é revogada pela nova.
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000001',
  pg_temp.sha('tok-b'),'Maria da Silva','5541977006001');
-- Desloca as duas datas a partir da própria linha: dois clock_timestamp() passariam do CHECK de 30 min.
update private.eva_portal_handoffs set created_at=created_at-interval '2 minutes',
  expires_at=expires_at-interval '2 minutes' where token_sha256=pg_temp.sha('tok-b');
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000001',
  pg_temp.sha('tok-c'),'Maria da Silva','5541977006001');
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('tok-b'),pg_temp.sha('ip-1')), '{}'::jsonb,
  'a passagem anterior do mesmo lead é revogada pela nova');
select extensions.ok((select h.revoked_at is not null and h.display_name is null from private.eva_portal_handoffs h
  where h.token_sha256=pg_temp.sha('tok-b')), 'a revogada perde nome e telefone');

-- Vencida.
update private.eva_portal_handoffs set created_at=clock_timestamp()-interval '40 minutes',
  expires_at=clock_timestamp()-interval '11 minutes' where token_sha256=pg_temp.sha('tok-c');
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('tok-c'),pg_temp.sha('ip-1')), '{}'::jsonb,
  'passagem vencida: resposta vazia');

-- Cinco tentativas por token.
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000001',
  pg_temp.sha('tok-d'),'Maria da Silva','5541977006001');
update private.eva_portal_handoffs set redeem_attempts=5 where token_sha256=pg_temp.sha('tok-d');
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('tok-d'),pg_temp.sha('ip-1')), '{}'::jsonb,
  'depois de 5 tentativas o token não vale mais');
select extensions.throws_ok($$update private.eva_portal_handoffs set redeem_attempts=6 where token_sha256=pg_temp.sha('tok-d')$$,
  '23514',null,'o contador nunca passa de 5');

-- Minimização: vencida há mais de 1 hora perde nome e telefone na próxima emissão.
select extensions.ok((select h.scrubbed_at is null from private.eva_portal_handoffs h where h.token_sha256=pg_temp.sha('tok-d')),
  'a passagem viva ainda tem os dados');

-- Limite por IP: 30 trocas em 10 minutos; a 31ª volta vazia mesmo com token certo.
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000001',
  pg_temp.sha('tok-e'),'Maria da Silva','5541977006001');
select public.eva_portal_handoff_redeem(pg_temp.sha('miss-'||g),pg_temp.sha('ip-2')) from generate_series(1,30) g;
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('tok-e'),pg_temp.sha('ip-2')), '{}'::jsonb,
  'IP acima do limite: resposta vazia, sem gastar o token');
select extensions.ok((select h.redeemed_at is null and h.redeem_attempts=0 from private.eva_portal_handoffs h
  where h.token_sha256=pg_temp.sha('tok-e')), 'o token barrado pelo limite segue intacto');
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('tok-e'),pg_temp.sha('ip-3')),
  '{"fullName":"Maria da Silva","phone":"5541977006001"}'::jsonb, 'outro IP troca o mesmo token');
update private.eva_portal_handoff_redeem_budgets set window_started_at=clock_timestamp()-interval '11 minutes'
 where ip_hash=pg_temp.sha('ip-2');
select public.eva_portal_handoff_redeem(pg_temp.sha('miss-reset'),pg_temp.sha('ip-2'));
select extensions.is((select request_count from private.eva_portal_handoff_redeem_budgets where ip_hash=pg_temp.sha('ip-2')), 1,
  'a janela de 10 minutos recomeça');

-- Limpeza LGPD também na troca (limitada): vencida há mais de 1 hora perde nome e telefone,
-- linha de mais de 30 dias sai inteira e limite de IP parado há mais de 1 dia sai.
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000001',
  pg_temp.sha('tok-f'),'Maria da Silva','5541977006001');
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000003',
  pg_temp.sha('tok-g'),'Joana Souza','5541977006002');
update private.eva_portal_handoffs set created_at=clock_timestamp()-interval '2 hours',
  expires_at=clock_timestamp()-interval '100 minutes' where token_sha256=pg_temp.sha('tok-f');
update private.eva_portal_handoffs set created_at=clock_timestamp()-interval '31 days',
  expires_at=clock_timestamp()-interval '31 days'+interval '10 minutes' where token_sha256=pg_temp.sha('tok-g');
insert into private.eva_portal_handoff_redeem_budgets(ip_hash,window_started_at,request_count,updated_at)
 values(pg_temp.sha('ip-old'),clock_timestamp()-interval '2 days',3,clock_timestamp()-interval '2 days');
select extensions.ok((select h.scrubbed_at is null and h.phone is not null from private.eva_portal_handoffs h
  where h.token_sha256=pg_temp.sha('tok-f')), 'antes da troca, a vencida ainda tem os dados');
select public.eva_portal_handoff_redeem(pg_temp.sha('miss-purge'),pg_temp.sha('ip-4'));
select extensions.ok((select h.scrubbed_at is not null and h.display_name is null and h.phone is null
  from private.eva_portal_handoffs h where h.token_sha256=pg_temp.sha('tok-f')),
  'a troca apaga nome e telefone da passagem vencida há mais de 1 hora');
select extensions.ok(not exists(select 1 from private.eva_portal_handoffs where token_sha256=pg_temp.sha('tok-g')),
  'passagem de mais de 30 dias sai inteira');
select extensions.ok(not exists(select 1 from private.eva_portal_handoff_redeem_budgets where ip_hash=pg_temp.sha('ip-old')),
  'limite de IP parado há mais de 1 dia sai');
select extensions.ok(exists(select 1 from private.eva_portal_handoff_redeem_budgets where ip_hash=pg_temp.sha('ip-4')),
  'o limite do IP atual fica');
select extensions.ok(not has_function_privilege('service_role','private.eva_portal_handoff_purge()','execute')
  and not has_function_privilege('authenticated','private.eva_portal_handoff_purge()','execute'),
  'a limpeza não é chamável pela API');

-- ── 4. registration.completed uma vez por conta do autocadastro ───────────────────────────
select pg_temp.as_nobody();
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('ef020000-0000-4000-8000-000000000001','eva.ads_conversions',true),
       -- Google só entra na fila com a flag própria (20261101110000).
       ('ef020000-0000-4000-8000-000000000001','eva.ads_conversions_google',true)
 on conflict do nothing;
-- Origem do lead do site (crm_lead_origins): entra no payload, sem o cnpj que também está no attribution.
insert into public.crm_lead_origins(empresa_id,lead_id,source,attribution) values
 ('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000001','site',
  '{"channel":"SITE","utm_source":"google","utm_medium":"cpc","utm_campaign":"campanha-teste","cnpj":"12345678000195"}');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
 values('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000001',
  'ef010000-0000-4000-8000-000000000002','ACTIVE','ef010000-0000-4000-8000-000000000002');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='registration.completed'
  and empresa_id='ef020000-0000-4000-8000-000000000001'), 1, 'vínculo da conta do autocadastro: um registration.completed');
select extensions.ok((select e.payload->>'origin_source'='site' and e.payload->>'origin_channel'='SITE'
  and e.payload->>'origin_utm_source'='google' and e.payload->>'origin_utm_medium'='cpc'
  and e.payload->>'origin_utm_campaign'='campanha-teste' and not (e.payload ? 'cnpj')
  from public.eva_event_ledger e where e.event_type='registration.completed'
   and e.empresa_id='ef020000-0000-4000-8000-000000000001'),
  'o payload leva a origem do lead (source e utm/canal), sem cnpj');
select extensions.ok((select e.aggregate_type='client' and e.aggregate_id='ef060000-0000-4000-8000-000000000001'
  and e.payload->>'client_id'='ef060000-0000-4000-8000-000000000001'
  and e.payload->>'lead_id'='ef060000-0000-4000-8000-000000000001'
  and e.product_id=current_setting('test.product')::uuid
  and e.actor_user_id='ef010000-0000-4000-8000-000000000002'
  and not (e.payload ?| array['cpf','phone','name','fullName'])
  from public.eva_event_ledger e where e.event_type='registration.completed'
   and e.empresa_id='ef020000-0000-4000-8000-000000000001'),
  'o evento leva o lead como client_id, sem dado pessoal');
select extensions.is((select (private.eva_ads_conversion_resolve(e,'CompleteRegistration')->>'leadId')::uuid
  from public.eva_event_ledger e where e.event_type='registration.completed' and e.empresa_id='ef020000-0000-4000-8000-000000000001'),
  'ef060000-0000-4000-8000-000000000001'::uuid, 'as conversões acham o mesmo lead');
select extensions.is((select conversion from private.eva_ads_conversion_event_map where event_type='registration.completed' and enabled),
  'CompleteRegistration', 'registration.completed vira CompleteRegistration');
select extensions.is((select count(*)::integer from private.eva_ads_conversion_jobs
  where lead_id='ef060000-0000-4000-8000-000000000001' and conversion='CompleteRegistration'), 2,
  'com eva.ads_conversions ligada nesta empresa, entra na fila (Meta e Google)');
select extensions.is(private.eva_flow_lead_of_event(e.aggregate_type,e.aggregate_id,e.payload),
  'ef060000-0000-4000-8000-000000000001'::uuid, 'os Fluxos acham o mesmo lead')
 from public.eva_event_ledger e where e.event_type='registration.completed' and e.empresa_id='ef020000-0000-4000-8000-000000000001';

update public.eva_client_auth_links set status='SUSPENDED' where user_id='ef010000-0000-4000-8000-000000000002';
update public.eva_client_auth_links set status='ACTIVE' where user_id='ef010000-0000-4000-8000-000000000002';
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='registration.completed'
  and actor_user_id='ef010000-0000-4000-8000-000000000002'), 1, 'reativar o vínculo não repete o evento');

insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
 values('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000003',
  'ef010000-0000-4000-8000-000000000003','ACTIVE','ef010000-0000-4000-8000-000000000003');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='registration.completed'
  and actor_user_id='ef010000-0000-4000-8000-000000000003'), 0, 'conta que não veio do autocadastro: nenhum evento');

-- Autocadastro de 8 dias atrás ligado só agora: não vira "cadastro concluído" de hoje.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('ef010000-0000-4000-8000-000000000004','authenticated','authenticated','old.handoff@example.invalid',now(),now());
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source,created_at) values
 ('ef010000-0000-4000-8000-000000000004','Synthetic old',null,'5541977006004','15350946056','client','active',
  'portal_self_registration',now()-interval '8 days');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('ef060000-0000-4000-8000-000000000004','ef020000-0000-4000-8000-000000000001','ef040000-0000-4000-8000-000000000001',
  'ef050000-0000-4000-8000-000000000001','Synthetic Old Lead','5541977006004');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
 values('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000004',
  'ef010000-0000-4000-8000-000000000004','ACTIVE','ef010000-0000-4000-8000-000000000004');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='registration.completed'
  and actor_user_id='ef010000-0000-4000-8000-000000000004'), 0, 'cadastro de mais de 7 dias ligado agora: nenhum evento');

-- Falha do gatilho: conta com empresa sem produto ligado não gera nada aqui; força-se a falha do
-- insert no ledger com um gatilho de teste (some no rollback). O vínculo fica; a falha é contada
-- e a marca de uma vez por conta não sobra.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('ef010000-0000-4000-8000-000000000005','authenticated','authenticated','fail.handoff@example.invalid',now(),now());
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('ef010000-0000-4000-8000-000000000005','Synthetic fail',null,'5541977006005','98765432100','client','active','portal_self_registration');
create function private.eva_test_boom() returns trigger language plpgsql as $$
begin raise exception 'synthetic ledger failure' using errcode = '22023'; end; $$;
create trigger zz_test_boom before insert on public.eva_event_ledger for each row
  when (new.event_type = 'registration.completed' and new.empresa_id = 'ef020000-0000-4000-8000-000000000002')
  execute function private.eva_test_boom();
select extensions.is((select count(*)::integer from private.eva_portal_conversion_failures), 0, 'sem falhas contadas antes do teste');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
 values('ef020000-0000-4000-8000-000000000002','ef060000-0000-4000-8000-000000000002',
  'ef010000-0000-4000-8000-000000000005','ACTIVE','ef010000-0000-4000-8000-000000000005');
select extensions.is((select count(*)::integer from public.eva_client_auth_links
  where user_id='ef010000-0000-4000-8000-000000000005'), 1, 'a falha no evento não derruba o vínculo');
select extensions.is((select count(*)::integer from private.eva_portal_conversion_failures where sqlstate='22023'), 1,
  'a falha fica contada com o sqlstate, sem dado pessoal');
select extensions.is((select count(*)::integer from private.eva_portal_registration_conversions
  where user_id='ef010000-0000-4000-8000-000000000005'), 0, 'a marca de uma vez não sobra quando o evento falha');
drop trigger zz_test_boom on public.eva_event_ledger;
drop function private.eva_test_boom();
select extensions.ok(not has_table_privilege('service_role','private.eva_portal_conversion_failures','select')
  and not has_table_privilege('authenticated','private.eva_portal_conversion_failures','insert')
  and (select c.relrowsecurity from pg_class c where c.oid='private.eva_portal_conversion_failures'::regclass),
  'tabela de falhas: RLS ligada e sem GRANT');

-- ── 5. Fluxos ───────────────────────────────────────────────────────────────────────────────
select extensions.is((select array_agg(t.event||':'||t.disponivel::text order by t.event) from private.eva_flow_trigger_catalog() t
  where t.event in ('cadastro_portal_concluido','consulta_gratis_liberada','consulta_solicitada')),
  array['cadastro_portal_concluido:true','consulta_gratis_liberada:true','consulta_solicitada:true'],
  'os três gatilhos novos estão no catálogo, disponíveis');
select extensions.is((select provolatile::text from pg_proc where oid='private.eva_flow_lead_of_event(text,uuid,jsonb)'::regprocedure),
  's', 'a leitura do lead do evento passa a stable');

insert into private.eva_clinic_emergency_sessions(id,empresa_id,product_id,beneficiary_client_id,actor_user_id,idempotency_key,status,access_kind)
 values('ef070000-0000-4000-8000-000000000001','ef020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'ef060000-0000-4000-8000-000000000001','ef010000-0000-4000-8000-000000000002',gen_random_uuid(),'COMMIT_PENDING','TRIAL');
select extensions.is(private.eva_flow_lead_of_event('clinic.emergency_session','ef070000-0000-4000-8000-000000000001','{"accessKind":"TRIAL"}'),
  'ef060000-0000-4000-8000-000000000001'::uuid, 'pedido de consulta: o lead é quem é atendido (para dependente, o lead do dependente)');
select extensions.is(private.eva_flow_lead_of_event('clinic.emergency_session',gen_random_uuid(),'{}'), null,
  'sessão desconhecida: sem lead');

-- Três fluxos publicados, um por gatilho novo (sem mensagem, só o gatilho e o fim).
create function pg_temp.graph(p_event text) returns jsonb language sql as $$
  select jsonb_build_object('settings','{}'::jsonb,
    'nodes', jsonb_build_array(
      jsonb_build_object('id','g','type','gatilho','label','Início','position',jsonb_build_object('x',0,'y',0),'config',jsonb_build_object('event',p_event)),
      jsonb_build_object('id','f','type','fim','label','Fim','position',jsonb_build_object('x',0,'y',100),'config',jsonb_build_object('resultado','concluido'))),
    'edges', jsonb_build_array(jsonb_build_object('id','e1','source','g','target','f')))
$$;
create temp table flows(ev text primary key, id uuid);
select pg_temp.as_user('ef010000-0000-4000-8000-000000000001');
insert into flows select ev, (public.eva_flow_create('ef020000-0000-4000-8000-000000000001','Fluxo '||ev,'MOBIMEDICAL','CUSTOM',null,
  pg_temp.graph(ev))->>'id')::uuid
 from unnest(array['cadastro_portal_concluido','consulta_gratis_liberada','consulta_solicitada']) ev;
select extensions.lives_ok(format($$select public.eva_flow_publish(%L,(select id from public.eva_flow_versions where flow_id=%L))$$, id, id),
  'publica o fluxo de '||ev) from flows;

select pg_temp.as_nobody();
-- Primeira leitura: abre os cursores (começa agora, sem histórico); depois volta o cursor do ledger.
select private.eva_flow_enroll_company('ef020000-0000-4000-8000-000000000001');
update private.eva_flow_cursors set last_at=now()-interval '1 hour' where empresa_id='ef020000-0000-4000-8000-000000000001';
insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,occurred_at) values
 ('ef020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'client','ef060000-0000-4000-8000-000000000001',
  'registration.completed','CLINIC_OPERATION',jsonb_build_object('client_id','ef060000-0000-4000-8000-000000000001'),now()-interval '10 minutes'),
 ('ef020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'client','ef060000-0000-4000-8000-000000000001',
  'trial.started','WORKFLOW_AUTOMATION',jsonb_build_object('client_id','ef060000-0000-4000-8000-000000000001'),now()-interval '9 minutes'),
 ('ef020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'clinic.emergency_session','ef070000-0000-4000-8000-000000000001',
  'clinic.emergency_session.claimed','CLINIC_OPERATION','{"accessKind":"TRIAL"}',now()-interval '8 minutes');
select extensions.ok(private.eva_flow_enroll_company('ef020000-0000-4000-8000-000000000001') >= 3, 'a matrícula lê os três eventos');
select extensions.is((select array_agg(r.trigger_event order by r.trigger_event) from public.eva_flow_runs r
  where r.lead_id='ef060000-0000-4000-8000-000000000001' and r.empresa_id='ef020000-0000-4000-8000-000000000001'),
  array['cadastro_portal_concluido','consulta_gratis_liberada','consulta_solicitada'],
  'cada evento põe o lead no fluxo do seu gatilho');
select extensions.ok((select bool_and(r.flow_id=f.id) from public.eva_flow_runs r join flows f on f.ev=r.trigger_event
  where r.lead_id='ef060000-0000-4000-8000-000000000001'), 'e só no fluxo daquele gatilho');

-- Nova tentativa do mesmo pedido (outro claimed) logo depois: não matricula de novo em 1 hora,
-- mesmo com a execução anterior já encerrada.
update public.eva_flow_runs set status='CONCLUIDO' where lead_id='ef060000-0000-4000-8000-000000000001'
  and trigger_event='consulta_solicitada';
-- A tentativa anterior foi encerrada (só uma sessão aberta por pessoa) e a pessoa pede de novo.
update private.eva_clinic_emergency_sessions set status='FINISHED'
 where id='ef070000-0000-4000-8000-000000000001';
insert into private.eva_clinic_emergency_sessions(id,empresa_id,product_id,beneficiary_client_id,actor_user_id,idempotency_key,status,access_kind)
 values('ef070000-0000-4000-8000-000000000002','ef020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'ef060000-0000-4000-8000-000000000001','ef010000-0000-4000-8000-000000000002',gen_random_uuid(),'COMMIT_PENDING','PAID');
insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,occurred_at) values
 ('ef020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'clinic.emergency_session','ef070000-0000-4000-8000-000000000002',
  'clinic.emergency_session.claimed','CLINIC_OPERATION','{"accessKind":"PAID"}',now()-interval '5 minutes');
update private.eva_flow_cursors set last_at=now()-interval '6 minutes' where empresa_id='ef020000-0000-4000-8000-000000000001' and source='ledger';
select private.eva_flow_enroll_company('ef020000-0000-4000-8000-000000000001');
select extensions.is((select count(*)::integer from public.eva_flow_runs where lead_id='ef060000-0000-4000-8000-000000000001'
  and trigger_event='consulta_solicitada'), 1, 'repetir o pedido de consulta em 1 hora não matricula de novo');
-- Passada 1 hora, um novo pedido conta de novo.
update public.eva_flow_runs set started_at=now()-interval '2 hours' where lead_id='ef060000-0000-4000-8000-000000000001'
  and trigger_event='consulta_solicitada';
update private.eva_flow_cursors set last_at=now()-interval '6 minutes' where empresa_id='ef020000-0000-4000-8000-000000000001' and source='ledger';
select private.eva_flow_enroll_company('ef020000-0000-4000-8000-000000000001');
select extensions.is((select count(*)::integer from public.eva_flow_runs where lead_id='ef060000-0000-4000-8000-000000000001'
  and trigger_event='consulta_solicitada'), 2, 'depois de 1 hora, um novo pedido matricula de novo');
select extensions.is((select label from private.eva_flow_trigger_catalog() where event='consulta_solicitada'), 'Pedido de consulta',
  'o gatilho se chama Pedido de consulta');
select extensions.ok(not exists(select 1 from private.eva_flow_trigger_catalog() where event='consulta_iniciada'),
  'não existe gatilho de consulta iniciada');

select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.fluxos_execucao'), false,
  'eva.fluxos_execucao continua desligada por padrão');
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.portal_handoff_whatsapp'), false,
  'eva.portal_handoff_whatsapp nasce desligada');

-- ── 5. Clique duplo (60 s) e abandono ────────────────────────────────────────────────────────
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('ef060000-0000-4000-8000-000000000009','ef020000-0000-4000-8000-000000000001','ef040000-0000-4000-8000-000000000001',
  'ef050000-0000-4000-8000-000000000001','Synthetic Double Click','5541977006009'),
 ('ef060000-0000-4000-8000-000000000008','ef020000-0000-4000-8000-000000000001','ef040000-0000-4000-8000-000000000001',
  'ef050000-0000-4000-8000-000000000001','Synthetic Abandon Two','5541977006008');
select pg_temp.as_service();
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000009',
  pg_temp.sha('dc-1'),'Ana Souza','5541977006009');
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000009',
  pg_temp.sha('dc-2'),'Ana Souza','5541977006009');
select extensions.is((select count(*)::integer from private.eva_portal_handoffs
  where lead_id='ef060000-0000-4000-8000-000000000009' and scrubbed_at is null), 2,
  'clique duplo: a emitida há menos de 60 s segue viva e a nova também');
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('dc-1'),pg_temp.sha('ip-dc')),
  '{"fullName":"Ana Souza","phone":"5541977006009"}'::jsonb, 'a primeira aba troca normalmente');
select extensions.ok((select h.revoked_at is not null and h.display_name is null and h.phone is null
  from private.eva_portal_handoffs h where h.token_sha256=pg_temp.sha('dc-2')),
  'ao usar uma, a outra viva do lead é revogada (e perde nome e telefone)');
select extensions.is(public.eva_portal_handoff_redeem(pg_temp.sha('dc-2'),pg_temp.sha('ip-dc')), '{}'::jsonb,
  'a revogada pelo uso da outra não troca');
-- Passagem de 60 s ou mais é revogada pela nova.
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000008',
  pg_temp.sha('ab-1'),'Bia Lima','5541977006008');
update private.eva_portal_handoffs set created_at=created_at-interval '61 seconds',
  expires_at=expires_at-interval '61 seconds' where token_sha256=pg_temp.sha('ab-1');
select public.eva_portal_handoff_issue('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000008',
  pg_temp.sha('ab-2'),'Bia Lima','5541977006008');
select extensions.ok((select h.revoked_at is not null from private.eva_portal_handoffs h where h.token_sha256=pg_temp.sha('ab-1')),
  'com 60 s ou mais, a nova revoga a anterior');

-- Abandono.
select extensions.ok(
  has_function_privilege('service_role','public.eva_portal_handoff_abandono_tick(integer)','execute')
  and not has_function_privilege('authenticated','public.eva_portal_handoff_abandono_tick(integer)','execute')
  and not has_function_privilege('anon','public.eva_portal_handoff_abandono_tick(integer)','execute')
  and not has_function_privilege('public','public.eva_portal_handoff_abandono_tick(integer)','execute'),
  'o tick do abandono: só o service role executa');
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.portal_handoff_abandono'), false,
  'eva.portal_handoff_abandono nasce desligada');
update private.eva_portal_handoffs set created_at=created_at-interval '50 minutes',
  expires_at=expires_at-interval '50 minutes' where token_sha256=pg_temp.sha('ab-2');
select pg_temp.as_nobody();
select extensions.throws_ok($$select public.eva_portal_handoff_abandono_tick(10)$$,'42501',null,'sem service role: negado');
select pg_temp.as_service();
select public.eva_portal_handoff_abandono_tick(100);
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='registration.handoff_expired'), 0,
  'flag desligada: nenhum evento');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('ef020000-0000-4000-8000-000000000001','eva.portal_handoff_abandono',true) on conflict do nothing;
select extensions.is((select (public.eva_portal_handoff_abandono_tick(100)->>'emitted')::integer), 1,
  'flag ligada: um evento (a passagem vencida do lead sem cadastro)');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='registration.handoff_expired'
  and aggregate_id='ef060000-0000-4000-8000-000000000008' and aggregate_type='client'), 1,
  'o evento aponta o lead (aggregate client)');
select extensions.is((select (public.eva_portal_handoff_abandono_tick(100)->>'emitted')::integer), 0,
  'idempotente: rodar de novo não repete');
select extensions.ok((select e.payload ?& array['empresa_id','client_id','lead_id','handoff_id']
  and not (e.payload ?| array['name','phone','display_name','full_name','token'])
  and e.payload::text !~ '5541977006008|Bia' from public.eva_event_ledger e
  where e.event_type='registration.handoff_expired' and e.aggregate_id='ef060000-0000-4000-8000-000000000008'),
  'payload só com ids, sem nome nem telefone');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='registration.handoff_expired'
  and aggregate_id='ef060000-0000-4000-8000-000000000009'), 0, 'passagem usada não vira abandono');
-- Duas vencidas do mesmo lead: um evento só (24 h).
insert into private.eva_portal_handoffs(token_sha256,empresa_id,lead_id,display_name,phone,created_at,expires_at)
values (pg_temp.sha('ab-3'),'ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000008',
  'Bia Lima','5541977006008',clock_timestamp()-interval '50 minutes',clock_timestamp()-interval '25 minutes');
select extensions.is((select (public.eva_portal_handoff_abandono_tick(100)->>'emitted')::integer), 0,
  'segunda vencida do mesmo lead dentro de 24 h: marcada, sem novo evento');
select extensions.ok((select h.abandonment_checked_at is not null and h.abandonment_event_id is null
  from private.eva_portal_handoffs h where h.token_sha256=pg_temp.sha('ab-3')), 'a segunda fica marcada sem evento');
-- Conta já ligada ao lead: não é abandono.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('ef060000-0000-4000-8000-000000000007','ef020000-0000-4000-8000-000000000001','ef040000-0000-4000-8000-000000000001',
  'ef050000-0000-4000-8000-000000000001','Synthetic Done','5541977006007');
insert into private.eva_portal_handoffs(token_sha256,empresa_id,lead_id,display_name,phone,created_at,expires_at)
values (pg_temp.sha('done-1'),'ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000007',
  'Caio Reis','5541977006007',clock_timestamp()-interval '50 minutes',clock_timestamp()-interval '25 minutes');
-- Usuário próprio: (empresa_id, user_id) é único em eva_client_auth_links.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('ef010000-0000-4000-8000-000000000009','authenticated','authenticated','done.handoff@example.invalid',now(),now());
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
values ('ef020000-0000-4000-8000-000000000001','ef060000-0000-4000-8000-000000000007','ef010000-0000-4000-8000-000000000009','ACTIVE',
  'ef010000-0000-4000-8000-000000000001');
select extensions.is((select (public.eva_portal_handoff_abandono_tick(100)->>'emitted')::integer), 0,
  'lead com conta ligada: não é abandono');
select extensions.ok(not exists(select 1 from private.eva_flow_trigger_catalog() where event='registration.handoff_expired'),
  'nenhum gatilho de Fluxo novo: o evento só fica disponível');

select * from extensions.finish();
rollback;
