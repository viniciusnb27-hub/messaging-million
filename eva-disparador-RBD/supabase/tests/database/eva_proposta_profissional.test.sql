-- Synthetic database contract only: no patient, provider, or production data.
-- F50-P (20261031241400): link /proposta/:token, valor recalculado no servidor, aceite com prova.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Grants ──────────────────────────────────────────────────────────────────────────────
select ok(has_function_privilege('authenticated','public.eva_sales_proposal_send(uuid,jsonb)','execute')
  and has_function_privilege('service_role','public.eva_sales_proposal_send(uuid,jsonb)','execute')
  and not has_function_privilege('anon','public.eva_sales_proposal_send(uuid,jsonb)','execute'),
  'envio: vendedora (authenticated) e Eva (service_role), nunca anon');
select ok(has_function_privilege('service_role','public.eva_sales_proposal_link_view(text)','execute')
  and not has_function_privilege('anon','public.eva_sales_proposal_link_view(text)','execute')
  and not has_function_privilege('authenticated','public.eva_sales_proposal_link_view(text)','execute'),
  'a página pública só é lida pelo servidor do portal (service_role)');
select ok(has_function_privilege('authenticated','public.eva_patient_proposal_link_accept(text,text,text,text,text)','execute')
  and not has_function_privilege('anon','public.eva_patient_proposal_link_accept(text,text,text,text,text)','execute')
  and not has_function_privilege('service_role','public.eva_patient_proposal_link_accept(text,text,text,text,text)','execute'),
  'só o paciente logado aceita');
select ok(not has_table_privilege('authenticated','private.eva_sales_proposal_links','select')
  and not has_table_privilege('service_role','private.eva_sales_proposal_acceptances','select')
  and (select relrowsecurity from pg_class where oid='private.eva_sales_proposal_links'::regclass)
  and (select relrowsecurity from pg_class where oid='private.eva_sales_proposal_acceptances'::regclass),
  'tabelas novas privadas, com RLS e sem grant');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.proposta_profissional'),false,
  'a flag nasce desligada');

-- ── Fixture (igual a eva_sales_proposal_contract_conversion) ─────────────────────────────
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0910000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000091',now(),now(),now()),
 ('a0910000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000092',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('a0910000-0000-4000-8000-000000000001','Synthetic contract patient',true),
 ('a0910000-0000-4000-8000-000000000002','Carla Vendedora',true)
 on conflict(id) do update set active=true, name=excluded.name;
insert into public.user_roles(user_id,role) values
 ('a0910000-0000-4000-8000-000000000001','client'),('a0910000-0000-4000-8000-000000000002','admin') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
 values ('a0910000-0000-4000-8000-000000000001','Synthetic contract patient',null,'5511999000091','52998224725','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values
 ('a0920000-0000-4000-8000-000000000001','Proposal Test','proposal-test',true),
 ('a0920000-0000-4000-8000-000000000002','Other Company','other-company',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0920000-0000-4000-8000-000000000001', 'a0910000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values ('a0930000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001','Synthetic contract agent','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','a0930000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a0970000-0000-4000-8000-000000000001','Synthetic Contract','a0910000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a0980000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001','Synthetic','a0920000-0000-4000-8000-000000000001');
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url,phone_number)
 values ('a0940000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000002','Synthetic device','synthetic-proposta','uazapi','connected','https://provider.invalid','5511988887777');
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
 ('a09c0000-0000-4000-8000-000000000001','a0930000-0000-4000-8000-000000000001','a0940000-0000-4000-8000-000000000001',
  'a0920000-0000-4000-8000-000000000001','5511999000091','active'),
 ('a09c0000-0000-4000-8000-000000000002','a0930000-0000-4000-8000-000000000001','a0940000-0000-4000-8000-000000000001',
  'a0920000-0000-4000-8000-000000000001','5511999000095','active');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,conversation_id) values
 ('a0990000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001','a0980000-0000-4000-8000-000000000001','Maria Synthetic Silva','5511999000091','a09c0000-0000-4000-8000-000000000001'),
 ('a0990000-0000-4000-8000-000000000005','a0920000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001','a0980000-0000-4000-8000-000000000001','Joana Chat','5511999000095','a09c0000-0000-4000-8000-000000000002');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values ('a0920000-0000-4000-8000-000000000001','a0990000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000001','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('a0950000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000001','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('a0910000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('8',64),'a0910000-0000-4000-8000-000000000001','a0950000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));
insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
 select 'a0910000-0000-4000-8000-000000000001',version_id,content_sha256 from private.eva_patient_terms_versions
  where version_id=(private.eva_patient_terms_current()).version_id;
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name)
 values ('a0920000-0000-4000-8000-000000000001','11222333000181','SYNTHETIC MEDICAL LTDA');
set local session_replication_role = replica;
insert into private.eva_postpaid_billing_authorizations(empresa_id,company_cnpj_digits,company_legal_name,status,contract_reference,
  max_lives,due_business_day,valid_from,valid_until,requested_by,request_reason,decided_by,decided_at,decision_reason)
 values('a0920000-0000-4000-8000-000000000001','11444777000161','Synthetic Proposal Ltda','APPROVED','CT-fixture',10,5,current_date-1,current_date+365,
  gen_random_uuid(),'Synthetic request',gen_random_uuid(),now(),'Synthetic C-Level approval');
set local session_replication_role = origin;
insert into private.eva_sales_proposals(id,empresa_id,lead_id,seller_user_id,customer_kind,plan_code,lives,unit_amount_cents,
  monthly_amount_cents,price_tier,billing_mode,holder_cpf_digits,company_cnpj_digits,company_legal_name,status,valid_until,sent_at)
 values('a09f0000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','a0990000-0000-4000-8000-000000000001',
  'a0910000-0000-4000-8000-000000000002','COMPANY','COMPANY_LIVES',10,2490,24900,'{"source":"fixture"}','POSTPAID','52998224725',
  '11444777000161','Synthetic Proposal Ltda','SENT',private.eva_sales_proposal_today()+7,now());

-- ── Flag desligada: nada muda ────────────────────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000001',
  '{"conversationId":"a09c0000-0000-4000-8000-000000000002","planCode":"INDIVIDUAL","holderCpf":"11144477735"}')->>'enabled',
  'false','flag desligada: a Eva segue com o link de hoje');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values ('a0920000-0000-4000-8000-000000000001','eva.proposta_profissional',true);

-- ── Valor recalculado no servidor ────────────────────────────────────────────────────────
select throws_ok($$select private.eva_sales_proposal_publish('a09f0000-0000-4000-8000-000000000001','SELLER',
  'a0910000-0000-4000-8000-000000000002',null,'PENDING')$$,'22023','sales_proposal_price_mismatch',
  'sem tabela de preço vigente o servidor não publica valor algum');
insert into private.eva_sales_proposal_price_tiers(empresa_id,customer_kind,plan_code,min_lives,max_lives,unit_amount_cents,source,effective_from)
 values ('a0920000-0000-4000-8000-000000000001','COMPANY','COMPANY_LIVES',5,25,2490,'fixture',date '2026-10-01'),
        ('a0920000-0000-4000-8000-000000000001','PERSON','INDIVIDUAL',1,1,3990,'fixture',date '2026-10-01');
select set_config('test.link',private.eva_sales_proposal_publish('a09f0000-0000-4000-8000-000000000001','SELLER',
  'a0910000-0000-4000-8000-000000000002','a09c0000-0000-4000-8000-000000000001','PENDING')::text,true);
select ok(current_setting('test.link')::jsonb->>'token' ~ '^[A-Za-z0-9_-]{43}$','token opaco de 43 caracteres');
select ok(position('{{link}}' in current_setting('test.link')::jsonb->>'messageTemplate')>0
  and position('R$ 249,00' in current_setting('test.link')::jsonb->>'messageTemplate')>0
  and position('SAIR' in current_setting('test.link')::jsonb->>'messageTemplate')>0,
  'mensagem com resumo, valor em reais, link e SAIR');

set local role service_role;
select set_config('test.view',public.eva_sales_proposal_link_view(current_setting('test.link')::jsonb->>'token')::text,true);
reset role;
select is(current_setting('test.view')::jsonb->>'state','OPEN','link aberto');
select is((current_setting('test.view')::jsonb#>>'{content,monthlyAmountCents}')::bigint,24900::bigint,'10 vidas × R$ 24,90 calculado no servidor');
select is(current_setting('test.view')::jsonb#>>'{content,firstName}','Maria','só o primeiro nome');
select is(current_setting('test.view')::jsonb#>>'{content,holderCpfMasked}','***.982.***-25','CPF mascarado');
select ok(position('52998224725' in current_setting('test.view'))=0,'o CPF completo nunca sai');
select is(current_setting('test.view')::jsonb#>>'{content,billingAccount,cnpj}','11.222.333/0001-81','CNPJ da conta que cobra');
select is(current_setting('test.view')::jsonb#>>'{content,attendedBy,firstName}','Carla','quem atendeu');
select is(current_setting('test.view')::jsonb->>'supportWhatsapp','5511988887777','Tenho dúvidas = WhatsApp do chip da conversa');
select ok((select first_viewed_at is not null and view_count=1 from private.eva_sales_proposal_links
  where token=current_setting('test.link')::jsonb->>'token'),'visualização registrada');

-- Tabela nova mais barata vigente: o valor exibido muda e o aceite recusa.
insert into private.eva_sales_proposal_price_tiers(empresa_id,customer_kind,plan_code,min_lives,max_lives,unit_amount_cents,source,effective_from)
 values ('a0920000-0000-4000-8000-000000000001','COMPANY','COMPANY_LIVES',5,25,2190,'fixture-new',date '2026-10-02');
set local role service_role;
select is((public.eva_sales_proposal_link_view(current_setting('test.link')::jsonb->>'token')#>>'{content,monthlyAmountCents}')::bigint,
  21900::bigint,'o valor vem da tabela de preço, não do valor gravado nem do navegador');
reset role;

-- ── Aceite ───────────────────────────────────────────────────────────────────────────────
set local role service_role;
select set_config('test.sha_cheap',public.eva_sales_proposal_link_view(current_setting('test.link')::jsonb->>'token')->>'contentSha256',true);
reset role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001","session_id":"a0950000-0000-4000-8000-000000000001"}',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64))::text,true);
select set_config('test.terms',(private.eva_patient_terms_current()).version_id,true);
set local role authenticated;
select throws_ok(format($$select public.eva_patient_proposal_link_accept(%L,%L,%L,'ua',null)$$,
  current_setting('test.link')::jsonb->>'token',current_setting('test.sha_cheap'),
  current_setting('test.terms')),'22023','sales_proposal_price_mismatch','valor diferente do ofertado: não aceita');
reset role;
delete from private.eva_sales_proposal_price_tiers where source='fixture-new';
select set_config('test.sha',(select private.eva_sales_proposal_content_sha256(private.eva_sales_proposal_content(p))
  from private.eva_sales_proposals p where id='a09f0000-0000-4000-8000-000000000001'),true);
set local role authenticated;
select throws_ok(format($$select public.eva_patient_proposal_link_accept(%L,%L,%L,'ua',null)$$,
  current_setting('test.link')::jsonb->>'token',repeat('0',64),current_setting('test.terms')),
  '22023','sales_proposal_content_changed','o aceite vale só para o conteúdo exibido');
select set_config('test.accepted',public.eva_patient_proposal_link_accept(current_setting('test.link')::jsonb->>'token',
  current_setting('test.sha'),current_setting('test.terms'),'Synthetic UA/1.0',repeat('a',64))::text,true);
reset role;
select is(current_setting('test.accepted')::jsonb->>'next','ACCEPT_BILLING','segue pelo fluxo de cobrança existente');
select ok((select a.content_sha256=current_setting('test.sha') and a.ip_hash=repeat('a',64) and a.user_agent='Synthetic UA/1.0'
  and a.channel='PROPOSAL_LINK' and a.origin_channel='SELLER' and a.monthly_amount_cents=24900
  and a.terms_version_id=current_setting('test.terms') and a.accepted_at is not null
  and a.patient_user_id='a0910000-0000-4000-8000-000000000001'
  and a.contract_id=(current_setting('test.accepted')::jsonb->>'contractId')::uuid
  and a.content#>>'{rules,fidelityMonths}'='12'
  from private.eva_sales_proposal_acceptances a where a.proposal_id='a09f0000-0000-4000-8000-000000000001'),
  'a prova grava proposta, hash, conteúdo, data/hora, IP (digest), user-agent, canal e contrato');
select throws_ok($$update private.eva_sales_proposal_acceptances set user_agent='x'$$,'42501',
  'sales_proposal_acceptance_immutable','a prova não se altera');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
set local role service_role;
select is(public.eva_sales_proposal_link_view(current_setting('test.link')::jsonb->>'token')->>'state','ACCEPTED',
  'proposta aceita: a página mostra o estado, sem botão');
reset role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001","session_id":"a0950000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_patient_proposal_link_accept(current_setting('test.link')::jsonb->>'token',
  current_setting('test.sha'),current_setting('test.terms'),'ua',null)->>'replayed','true','aceitar de novo repete o mesmo contrato');
reset role;

-- ── Vencido, revogado, atualizado ────────────────────────────────────────────────────────
insert into private.eva_sales_proposals(id,empresa_id,lead_id,seller_user_id,customer_kind,plan_code,lives,unit_amount_cents,
  monthly_amount_cents,price_tier,billing_mode,holder_cpf_digits,status,valid_until,sent_at)
 values('a09f0000-0000-4000-8000-000000000006','a0920000-0000-4000-8000-000000000001','a0990000-0000-4000-8000-000000000005',
  'a0910000-0000-4000-8000-000000000002','PERSON','INDIVIDUAL',1,3990,3990,'{"source":"fixture"}','PREPAID','11144477735',
  'SENT',private.eva_sales_proposal_today()+7,now());
select set_config('test.l2',private.eva_sales_proposal_publish('a09f0000-0000-4000-8000-000000000006','SELLER',
  'a0910000-0000-4000-8000-000000000002',null,'PENDING')->>'token',true);
select set_config('test.l3',private.eva_sales_proposal_publish('a09f0000-0000-4000-8000-000000000006','SELLER',
  'a0910000-0000-4000-8000-000000000002',null,'PENDING')->>'token',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
set local role service_role;
select ok((select v->>'state'='SUPERSEDED' and v->>'nextToken'=current_setting('test.l3')
  from (select public.eva_sales_proposal_link_view(current_setting('test.l2')) v) x),
  'link antigo: "proposta atualizada" e aponta para o novo');
reset role;
update private.eva_sales_proposal_links set expires_at=now()-interval '1 minute' where token=current_setting('test.l3');
set local role service_role;
select is(public.eva_sales_proposal_link_view(current_setting('test.l3'))->>'state','EXPIRED','link vencido');
reset role;
update private.eva_sales_proposal_links set expires_at=now()+interval '1 day' where token=current_setting('test.l3');
update private.eva_sales_proposal_links set revoked_at=now(), revoked_reason='MANUAL' where token=current_setting('test.l3');
set local role service_role;
select is(public.eva_sales_proposal_link_view(current_setting('test.l3'))->>'state','REVOKED','link revogado');
select is(public.eva_sales_proposal_link_view(repeat('x',43))->>'state','NOT_FOUND','token desconhecido não revela nada');
reset role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001","session_id":"a0950000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select throws_ok(format($$select public.eva_patient_proposal_link_accept(%L,%L,%L,'ua',null)$$,
  current_setting('test.l3'),repeat('0',64),current_setting('test.terms')),'55000','sales_proposal_link_revoked',
  'link revogado não aceita');
reset role;

-- ── Outra empresa ────────────────────────────────────────────────────────────────────────
select set_config('request.jwt.claims','{"role":"service_role"}',true);
set local role service_role;
select throws_ok($$select public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000002',
  '{"conversationId":"a09c0000-0000-4000-8000-000000000002","planCode":"INDIVIDUAL","holderCpf":"11144477735"}')$$,
  '42501','sales_proposal_lead_not_found','a Eva não envia proposta de conversa de outra empresa');
reset role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select throws_ok($$select public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000002',
  '{"proposalId":"a09f0000-0000-4000-8000-000000000006"}')$$,'42501','sales_proposal_not_found',
  'id de proposta de outra empresa é recusado');
select throws_ok($$select public.eva_sales_proposal_link_status('a0920000-0000-4000-8000-000000000001',
  'a0990000-0000-4000-8000-000000000005')$$,'42501',null,'quem não é da equipe não vê o status');
reset role;

-- ── Eva fecha no chat: mesma RPC, mesmo link ─────────────────────────────────────────────
-- Proposta da vendedora (rascunho ou enviada) nunca é sobrescrita pela Eva.
select set_config('test.rev6',(select revision::text from private.eva_sales_proposals
  where id='a09f0000-0000-4000-8000-000000000006'),true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
set local role service_role;
select is(public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000001',
  '{"conversationId":"a09c0000-0000-4000-8000-000000000002","planCode":"DUAL","holderCpf":"11144477735"}'),
  '{"enabled":true,"ready":false,"code":"seller_proposal_open"}'::jsonb,
  'proposta enviada da vendedora: a Eva não sobrescreve e devolve ready:false');
reset role;
select is((select origin_channel||':'||status||':'||plan_code||':'||monthly_amount_cents||':'||revision
  from private.eva_sales_proposals where id='a09f0000-0000-4000-8000-000000000006'),
  'SELLER:SENT:INDIVIDUAL:3990:'||current_setting('test.rev6'),'a proposta da vendedora fica intacta');
update private.eva_sales_proposals set status='DRAFT', sent_at=null where id='a09f0000-0000-4000-8000-000000000006';
set local role service_role;
select is(public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000001',
  '{"conversationId":"a09c0000-0000-4000-8000-000000000002","planCode":"INDIVIDUAL","holderCpf":"11144477735"}')->>'code',
  'seller_proposal_open','rascunho da vendedora também não é sobrescrito');
reset role;

-- Lead sem vendedor e sem proposta: a Eva cria a dela, com o vendedor vazio.
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
 ('a09c0000-0000-4000-8000-000000000003','a0930000-0000-4000-8000-000000000001','a0940000-0000-4000-8000-000000000001',
  'a0920000-0000-4000-8000-000000000001','5511999000096','active');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,conversation_id) values
 ('a0990000-0000-4000-8000-000000000006','a0920000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001',
  'a0980000-0000-4000-8000-000000000001','Rita Chat','5511999000096','a09c0000-0000-4000-8000-000000000003');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
set local role service_role;
select set_config('test.eva',public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000001',
  '{"conversationId":"a09c0000-0000-4000-8000-000000000003","planCode":"INDIVIDUAL","holderCpf":"11144477735"}')::text,true);
reset role;
select ok(current_setting('test.eva')::jsonb->>'ready'='true' and current_setting('test.eva')::jsonb->>'deliveryStatus'='IN_CHAT'
  and position('{{link}}' in current_setting('test.eva')::jsonb->>'messageTemplate')>0,
  'a Eva recebe o mesmo link e a mesma mensagem, para mandar na resposta do chat');
select is((select origin_channel||':'||status||':'||monthly_amount_cents||':'||coalesce(seller_user_id::text,'sem-vendedor')
  from private.eva_sales_proposals where id=(current_setting('test.eva')::jsonb->>'proposalId')::uuid),
  'EVA:SENT:3990:sem-vendedor','proposta da Eva sem vendedor, com o preço da tabela');
-- Sem vendedor: o conteúdo mostra "Eva" (a página e a prova de aceite não quebram com nulo).
select is((select private.eva_sales_proposal_content(p)#>>'{attendedBy,firstName}' from private.eva_sales_proposals p
  where p.id=(current_setting('test.eva')::jsonb->>'proposalId')::uuid),'Eva',
  'conteúdo da proposta sem vendedor mostra a Eva');
set local role service_role;
select is(public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000001',
  '{"conversationId":"a09c0000-0000-4000-8000-000000000003","planCode":"INDIVIDUAL","holderCpf":"11144477735"}')->>'token',
  current_setting('test.eva')::jsonb->>'token','repetir não cria outro link');
select is(public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000001',
  '{"conversationId":"a09c0000-0000-4000-8000-000000000003","planCode":"INDIVIDUAL"}')->>'code',
  'holder_cpf_missing','sem CPF válido a Eva não monta proposta');
-- A empresa do teste só tem preço do Individual: plano sem preço na cotação oficial não derruba o chat.
select is(public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000001',
  '{"conversationId":"a09c0000-0000-4000-8000-000000000003","planCode":"DUAL","holderCpf":"11144477735"}')->>'code',
  'price_unavailable','plano sem preço na cotação oficial: ready:false, sem proposta nova');
reset role;
-- A vendedora edita a proposta da Eva: vira dela e a Eva não a sobrescreve mais.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000002"}',true);
update private.eva_sales_proposals set seller_user_id='a0910000-0000-4000-8000-000000000002', updated_at=now()
 where id=(current_setting('test.eva')::jsonb->>'proposalId')::uuid;
select is((select origin_channel from private.eva_sales_proposals
  where id=(current_setting('test.eva')::jsonb->>'proposalId')::uuid),'SELLER',
  'proposta da Eva editada pela vendedora passa a ser da vendedora');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
set local role service_role;
select is(public.eva_sales_proposal_send('a0920000-0000-4000-8000-000000000001',
  '{"conversationId":"a09c0000-0000-4000-8000-000000000003","planCode":"DUAL","holderCpf":"11144477735"}')->>'code',
  'seller_proposal_open','depois da edição da vendedora a Eva não sobrescreve');
reset role;

-- ── Entrega pela faixa (só links da vendedora, só com a faixa ligada) ────────────────────
select is(private.eva_sales_proposal_deliveries_claim_at(10,'2026-10-29 15:00:00+00'),'[]'::jsonb,
  'faixa transacional desligada: nada é pego');

select * from finish();
rollback;
