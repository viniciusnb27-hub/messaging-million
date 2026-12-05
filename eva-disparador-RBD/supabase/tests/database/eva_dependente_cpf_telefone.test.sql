-- Dependente exige CPF válido e celular (20261028520000). Dados sintéticos, tudo volta no rollback.
-- A compra do plano, a vaga de dependente e as vidas do plano empresa têm os casos de recusa e de
-- celular gravado nos testes de cada fluxo (checkout_dependents, monthly_subscription_lifecycle,
-- finance_postpaid_lives_clinical_access). Aqui ficam a regra única do celular, a validação
-- entregue ao chat do WhatsApp e a relação de dependente da Eva/CRM.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- 1. Regra única do celular (a mesma do portal: com ou sem +55, com ou sem o 9).
select extensions.is(private.eva_dependente_celular('(41) 99234-5678'),'5541992345678','máscara é ignorada');
select extensions.is(private.eva_dependente_celular('+55 41 99234-5678'),'5541992345678','aceita +55');
select extensions.is(private.eva_dependente_celular('5541992345678'),'5541992345678','aceita 55 sem o +');
select extensions.is(private.eva_dependente_celular('041 99234-5678'),'5541992345678','zero de tronco é ignorado');
select extensions.is(private.eva_dependente_celular('41 9234-5678'),'5541992345678','celular sem o 9 ganha o 9');
select extensions.is(private.eva_dependente_celular('55 99999-9999'),'5555999999999','DDD 55 não é confundido com o código do país');
select extensions.is(private.eva_dependente_celular('(41) 3234-5678'),null,'telefone fixo não é celular');
select extensions.is(private.eva_dependente_celular('9234-5678'),null,'sem DDD não vale');
select extensions.is(private.eva_dependente_celular(''),null,'vazio não vale');
select extensions.is(private.eva_dependente_celular(null),null,'nulo não vale');

-- 2. Validação pronta para o chat: nunca levanta erro, devolve código e mensagem em português.
select extensions.is(public.eva_dependente_validar_cadastro('529.982.247-25','(41) 99234-5678'),
  '{"ok":true,"cpf":"52998224725","telefone":"5541992345678"}'::jsonb,'CPF e celular válidos');
select extensions.is(public.eva_dependente_validar_cadastro('11111111111','41992345678')->>'codigo','patient_dependent_cpf_invalid','CPF repetido é recusado');
select extensions.is(public.eva_dependente_validar_cadastro(null,'41992345678')->>'codigo','patient_dependent_cpf_invalid','sem CPF é recusado');
select extensions.is(public.eva_dependente_validar_cadastro('52998224725',null)->>'codigo','patient_dependent_phone_required','sem celular é recusado');
select extensions.is(public.eva_dependente_validar_cadastro('52998224725','   ')->>'codigo','patient_dependent_phone_required','celular em branco é recusado');
select extensions.is(public.eva_dependente_validar_cadastro('52998224725','4132345678')->>'codigo','patient_dependent_phone_invalid','fixo é recusado');
select extensions.alike(public.eva_dependente_validar_cadastro('52998224725','4132345678')->>'mensagem','%celular%','a mensagem está em português');
-- O celular do titular vale para o dependente: a validação não compara com ninguém.
select extensions.is(public.eva_dependente_validar_cadastro('39053344705','41992345678')->>'ok','true','o mesmo celular de outra pessoa é aceito');
select extensions.ok(has_function_privilege('service_role','public.eva_dependente_validar_cadastro(text,text)','EXECUTE'),'o chat (service_role) executa a validação');
select extensions.ok(not has_function_privilege('anon','public.eva_dependente_validar_cadastro(text,text)','EXECUTE'),'anon não executa a validação');
select extensions.ok(not has_function_privilege('authenticated','public.eva_dependente_validar_cadastro(text,text)','EXECUTE'),'authenticated não executa a validação');
select extensions.ok(not has_function_privilege('authenticated','private.eva_dependente_exigir_contato(text,text)','EXECUTE'),'o ajudante privado não é chamável de fora');
select extensions.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc
  where oid='public.eva_dependente_validar_cadastro(text,text)'::regprocedure),'definer com search_path vazio');

-- 3. As assinaturas antigas, sem celular, não existem mais.
select extensions.hasnt_function('public','eva_patient_plan_dependent_slot_assign',array['uuid','integer','text','text'],'vaga sem celular não tem caminho');
select extensions.hasnt_function('public','eva_patient_postpaid_life_add',array['uuid','text'],'vida sem celular não tem caminho');
select extensions.hasnt_function('public','eva_clinic_relationship_upsert',array['uuid','uuid','uuid','uuid','text','text','timestamptz','jsonb','uuid'],'relação sem CPF e celular não tem caminho');
select extensions.ok(has_function_privilege('authenticated','public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text,text)','EXECUTE'),'portal: vaga com celular');
select extensions.ok(has_function_privilege('authenticated','public.eva_patient_postpaid_life_add(uuid,text,text)','EXECUTE'),'portal: vida com celular');
select extensions.ok(not has_function_privilege('anon','public.eva_clinic_relationship_upsert(uuid,uuid,uuid,uuid,text,text,timestamptz,jsonb,uuid,text,text)','EXECUTE'),'anon não grava relação');

-- 4. Eva/CRM: relação DEPENDENT ativa exige CPF válido e celular.
insert into auth.users(id,email) values ('d0000000-0000-4000-8000-000000000001','dependente-fixture@example.invalid');
insert into public.profiles(id,active) values ('d0000000-0000-4000-8000-000000000001',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('d1000000-0000-4000-8000-000000000001','Dependente fixture','dependente-cpf-telefone-fixture',true);
insert into public.eva_products(id,code,name,status) values ('d2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
 values ('d2100000-0000-4000-8000-000000000001','Dependente pipeline','d0000000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('d2200000-0000-4000-8000-000000000001','d2100000-0000-4000-8000-000000000001','Pacientes','d1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('d3000000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000001','d2100000-0000-4000-8000-000000000001','d2200000-0000-4000-8000-000000000001','Titular'),
 ('d3000000-0000-4000-8000-000000000002','d1000000-0000-4000-8000-000000000001','d2100000-0000-4000-8000-000000000001','d2200000-0000-4000-8000-000000000001','Dependente');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);

select extensions.throws_ok($q$select public.eva_clinic_relationship_upsert('d1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'd3000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE')$q$,
  '22023','patient_dependent_cpf_invalid','dependente ativo sem CPF é recusado');
select extensions.throws_ok($q$select public.eva_clinic_relationship_upsert('d1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'd3000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE',null,'{}'::jsonb,null,'11111111111','11987654321')$q$,
  '22023','patient_dependent_cpf_invalid','CPF inválido é recusado');
select extensions.throws_ok($q$select public.eva_clinic_relationship_upsert('d1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'd3000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE',null,'{}'::jsonb,null,'52998224725','')$q$,
  '22023','patient_dependent_phone_required','dependente ativo sem celular é recusado');
select extensions.throws_ok($q$select public.eva_clinic_relationship_upsert('d1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'd3000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE',null,'{}'::jsonb,null,'52998224725','(41) 3234-5678')$q$,
  '22023','patient_dependent_phone_invalid','telefone fixo é recusado');
select extensions.is((select count(*)::integer from public.eva_client_relationships where empresa_id='d1000000-0000-4000-8000-000000000001'),0,'as recusas não gravaram relação');

select set_config('test.relationship',public.eva_clinic_relationship_upsert('d1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'd3000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE',null,'{}'::jsonb,null,'529.982.247-25','(11) 98765-4321')::text,true);
select extensions.is(current_setting('test.relationship')::jsonb#>>'{relationship,status}','ACTIVE','CPF e celular válidos: relação ativa');
select extensions.is(current_setting('test.relationship')::jsonb#>>'{relationship,metadata,dependentPhone}','5511987654321','o celular vai normalizado');
select extensions.is(current_setting('test.relationship')::jsonb#>>'{relationship,metadata,dependentCpfHint}','25','só os 2 últimos dígitos do CPF ficam à vista');
select extensions.is(current_setting('test.relationship')::jsonb#>>'{relationship,metadata,dependentCpfSha256}',encode(extensions.digest('52998224725','sha256'),'hex'),'o CPF vai só como hash');
select extensions.ok(current_setting('test.relationship')::jsonb::text not like '%52998224725%','o CPF não aparece em claro no retorno');

-- Editar uma relação que já tem CPF e celular não exige mandar de novo; encerrar nunca exige.
select extensions.is(public.eva_clinic_relationship_upsert('d1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'd3000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE',now()+interval '30 days','{}'::jsonb,
  (current_setting('test.relationship')::jsonb#>>'{relationship,id}')::uuid)#>>'{relationship,metadata,dependentPhone}','5511987654321','editar a validade mantém o contato');
select extensions.is(public.eva_clinic_relationship_upsert('d1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'd3000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000002','DEPENDENT','ENDED',null,'{}'::jsonb,
  (current_setting('test.relationship')::jsonb#>>'{relationship,id}')::uuid)#>>'{relationship,status}','ENDED','encerrar não exige celular');
-- Outros tipos de relação não mudam.
select extensions.is(public.eva_clinic_relationship_upsert('d1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'd3000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000002','BENEFICIARY','ACTIVE')#>>'{relationship,status}','ACTIVE','relação que não é de dependente segue como era');

-- 5. Dependentes antigos não foram invalidados: as colunas novas aceitam nulo.
select extensions.is((select is_nullable from information_schema.columns where table_schema='private' and table_name='eva_patient_plan_slots' and column_name='phone_e164'),'YES','vaga antiga continua válida sem celular');
select extensions.is((select is_nullable from information_schema.columns where table_schema='private' and table_name='eva_finance_postpaid_lives' and column_name='phone_e164'),'YES','vida antiga continua válida sem celular');

select * from extensions.finish();
rollback;
