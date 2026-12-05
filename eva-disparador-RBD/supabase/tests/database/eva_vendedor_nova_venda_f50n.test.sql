-- Trem 50 / F50-N: o vendedor cria a própria venda (lead próprio). Cobre: o lead nasce atribuído a
-- quem criou e na etapa Em contato (por chave); duplicado não vaza o dono; número bloqueado é
-- recusado; quem não é da empresa não cria. Tudo sintético e revertido no fim.
begin;

create extension if not exists pgtap with schema extensions;
select plan(32);

-- 01 Diretoria (dono) · 02 supervisora A · 03 vendedor A · 04 supervisor B · 05 vendedor B
-- 06 vendedor de fora (sem vínculo com a empresa)
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('f50b0000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'f50b-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 6) n
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
select ('f50b0000-0000-0000-0000-00000000000' || n)::uuid,
  (array['Diretoria','Sup A','Vend A','Sup B','Vend B','Vend fora'])[n],
  'f50b-user-' || n || '@example.test', true
from generate_series(1, 6) n
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('f50b0000-0000-0000-0000-000000000010', 'F50B Franquias', 'f50b-franquias', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'f50b0000-0000-0000-0000-000000000010', ('f50b0000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 5) n
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('f50b0000-0000-0000-0000-000000000001', 'c_level'),
  ('f50b0000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('f50b0000-0000-0000-0000-000000000003', 'seller'),
  ('f50b0000-0000-0000-0000-000000000004', 'franchise_manager'),
  ('f50b0000-0000-0000-0000-000000000005', 'seller'),
  ('f50b0000-0000-0000-0000-000000000006', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f50b0000-0000-0000-0000-000000000001', true, 'f50b0000-0000-0000-0000-000000000001', 'f50b pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

-- Funil Comercial MobiMedical sintético: a etapa Em contato (EM_CONTATO) tem o nome trocado de
-- propósito para provar que ela é achada pela chave.
insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('f50b0000-0000-0000-0000-000000000301', 'F50B funil', 'f50b0000-0000-0000-0000-000000000001', 0,
  'f50b0000-0000-0000-0000-000000000010');
select set_config('eva.funil_sync', 'on', true);
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id, funnel_key, funnel_block, funnel_mode) values
  ('f50b0000-0000-0000-0000-000000000302', 'f50b0000-0000-0000-0000-000000000301', 'Novo lead', 0, 'slate',
   'f50b0000-0000-0000-0000-000000000010', 'NOVO_LEAD', 'VENDA', 'LIVRE'),
  ('f50b0000-0000-0000-0000-000000000303', 'f50b0000-0000-0000-0000-000000000301', 'Contato inicial', 1, 'slate',
   'f50b0000-0000-0000-0000-000000000010', 'EM_CONTATO', 'VENDA', 'LIVRE'),
  ('f50b0000-0000-0000-0000-000000000304', 'f50b0000-0000-0000-0000-000000000301', 'Degustação realizada', 2, 'slate',
   'f50b0000-0000-0000-0000-000000000010', 'DEGUSTACAO_REALIZADA', 'VENDA', 'LIVRE');
select set_config('eva.funil_sync', '', true);
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id)
select 'f50b0000-0000-0000-0000-000000000301', ('f50b0000-0000-0000-0000-00000000000' || n)::uuid, n,
  'f50b0000-0000-0000-0000-000000000010'
from unnest(array[3, 5]) n;

-- Duas franquias, cada uma com seu vendedor.
select set_config('request.jwt.claims', '{"sub":"f50b0000-0000-0000-0000-000000000001","role":"authenticated"}', true);
select set_config('f50b.a', (public.eva_revenda_create('f50b0000-0000-0000-0000-000000000010', 'Franquia A', 'F50B-A',
  'f50b0000-0000-0000-0000-000000000002', 'f50b franquia A', 'f50b-create-a-01')->>'businessUnitId'), true);
select set_config('f50b.b', (public.eva_revenda_create('f50b0000-0000-0000-0000-000000000010', 'Franquia B', 'F50B-B',
  'f50b0000-0000-0000-0000-000000000004', 'f50b franquia B', 'f50b-create-b-01')->>'businessUnitId'), true);
select public.eva_revenda_team_member_set('f50b0000-0000-0000-0000-000000000010', current_setting('f50b.a')::uuid,
  'f50b0000-0000-0000-0000-000000000003', true, 'CLT', 'vendedor A entra', 'f50b-team-a-03');
select public.eva_revenda_team_member_set('f50b0000-0000-0000-0000-000000000010', current_setting('f50b.b')::uuid,
  'f50b0000-0000-0000-0000-000000000005', true, 'CLT', 'vendedor B entra', 'f50b-team-b-05');
select set_config('f50b.qa', (select q.id::text from public.crm_lead_intake_queues q
  join private.eva_business_units u on u.source_commercial_team_id = q.commercial_team_id
  where u.id = current_setting('f50b.a')::uuid and q.active), true);
select set_config('f50b.qb', (select q.id::text from public.crm_lead_intake_queues q
  join private.eva_business_units u on u.source_commercial_team_id = q.commercial_team_id
  where u.id = current_setting('f50b.b')::uuid and q.active), true);

-- 1. Flag nasce desligada e as RPCs só abrem para quem entrou.
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.vendedor_nova_venda'),
  false, 'a flag eva.vendedor_nova_venda nasce desligada');
select ok(not has_function_privilege('anon', 'public.eva_vendedor_venda_checar(uuid,text,text,text)', 'execute')
    and not has_function_privilege('anon', 'public.eva_vendedor_venda_criar(uuid,text,text,text,text)', 'execute'),
  'anon não executa a checagem nem a criação');
select ok(has_function_privilege('authenticated', 'public.eva_vendedor_venda_criar(uuid,text,text,text,text)', 'execute'),
  'quem entrou executa a criação');
select ok((select prosecdef and proconfig::text like '%search_path%' from pg_proc
    where oid = 'public.eva_vendedor_venda_criar(uuid,text,text,text,text)'::regprocedure),
  'a criação é DEFINER com search_path fixo e as checagens da policy no corpo (prova de origem, 20261113000000)');

-- 2. Com a flag desligada a criação recusa.
select set_config('request.jwt.claims', '{"sub":"f50b0000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Cliente Um', '(41) 98888-0001')$$,
  '0A000', null, 'flag desligada recusa a criação');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f50b0000-0000-0000-0000-000000000010', 'eva.vendedor_nova_venda', true);

-- 3. Vendedor A cria: o lead nasce dele, na etapa Em contato (pela chave) e como lead próprio da fila A.
set local role authenticated;
select set_config('f50b.r1', public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Cliente Um',
  '(41) 98888-0001', null, 'indicação do João')::text, true);
reset role;
select is(current_setting('f50b.r1')::jsonb->>'status', 'criado', 'vendedor A cria a venda');
select is((select assigned_seller_id from public.crm_leads where id = (current_setting('f50b.r1')::jsonb->>'leadId')::uuid),
  'f50b0000-0000-0000-0000-000000000003'::uuid, 'o lead nasce atribuído a quem criou');
select is((select stage_id from public.crm_leads where id = (current_setting('f50b.r1')::jsonb->>'leadId')::uuid),
  'f50b0000-0000-0000-0000-000000000303'::uuid, 'a etapa é a Em contato, achada pela chave e não pelo nome');
select is((select claimed_from_queue_id from public.crm_leads where id = (current_setting('f50b.r1')::jsonb->>'leadId')::uuid),
  current_setting('f50b.qa')::uuid, 'o gatilho carimba o lead próprio na fila da franquia A');
select is((select contact_number from public.crm_leads where id = (current_setting('f50b.r1')::jsonb->>'leadId')::uuid),
  '5541988880001', 'o telefone é gravado no formato canônico');
select is(current_setting('f50b.r1')::jsonb->>'whatsappValidado', 'false',
  'cliente que nunca escreveu para a empresa volta como não validado no WhatsApp');

-- 4. Duplicado: o mesmo vendedor reabre o lead; outro vendedor não descobre o dono.
set local role authenticated;
select set_config('f50b.r2', public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Cliente Um de novo',
  '5541988880001')::text, true);
reset role;
select is(current_setting('f50b.r2')::jsonb->>'status', 'meu', 'o mesmo telefone do próprio vendedor volta como "meu"');
select is(current_setting('f50b.r2')::jsonb->>'leadId', current_setting('f50b.r1')::jsonb->>'leadId',
  'e devolve o id do lead dele para abrir');
select is((select count(*)::integer from public.crm_leads where empresa_id = 'f50b0000-0000-0000-0000-000000000010'
    and contact_number = '5541988880001'), 1, 'o duplicado não cria um segundo lead');

select set_config('request.jwt.claims', '{"sub":"f50b0000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select set_config('f50b.r3', public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Cliente Um do B',
  '+55 41 98888-0001')::text, true);
reset role;
select is(current_setting('f50b.r3')::jsonb->>'status', 'outro', 'vendedor B vê "outro" para o cliente do vendedor A');
select ok(not (current_setting('f50b.r3')::jsonb ? 'leadId')
    and current_setting('f50b.r3')::text !~* 'f50b0000-0000-0000-0000-000000000003|Vend A|assigned',
  'a resposta não revela o lead nem o dono');

-- CPF informado na venda vira identidade do lead (eva_customer_documents), e a próxima venda com o
-- mesmo CPF e outro telefone é achada como duplicada.
set local role authenticated;
select set_config('f50b.r5', public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Cliente com CPF',
  '(41) 97777-0099', '111.444.777-35')::text, true);
reset role;
select is((select d.kind || ':' || d.document from private.eva_customer_documents d
    where d.lead_id = (current_setting('f50b.r5')::jsonb->>'leadId')::uuid),
  'cpf:11144477735', 'o CPF da venda fica gravado como identidade do lead');
select set_config('request.jwt.claims', '{"sub":"f50b0000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Mesmo CPF',
  '(41) 97777-0098', '11144477735')->>'status', 'outro',
  'outra venda com o mesmo CPF e outro telefone é duplicada (sem revelar o dono)');
reset role;
select ok((select position('pg_advisory_xact_lock' in prosrc) > 0
      and position('pg_advisory_xact_lock' in prosrc) < position('insert into public.crm_leads' in prosrc)
    from pg_proc where oid = 'public.eva_vendedor_venda_criar(uuid,text,text,text,text)'::regprocedure),
  'a criação trava empresa + telefone canônico entre a checagem e o insert');
select set_config('request.jwt.claims', '{"sub":"f50b0000-0000-0000-0000-000000000005","role":"authenticated"}', true);

-- CPF repetido com telefone diferente também é duplicado (documento do lead de A).
insert into private.eva_customer_documents(empresa_id, lead_id, kind, document, source)
values ('f50b0000-0000-0000-0000-000000000010', (current_setting('f50b.r1')::jsonb->>'leadId')::uuid, 'cpf',
  '52998224725', 'sales_proposal');
set local role authenticated;
select is(public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Outro nome',
  '(41) 97777-0002', '529.982.247-25')->>'status', 'outro', 'o mesmo CPF com outro telefone também é duplicado');
reset role;

-- 5. Número bloqueado (SAIR / lista negra) não cria.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, lifecycle_status)
values ('f50b0000-0000-0000-0000-000000000401', 'f50b0000-0000-0000-0000-000000000010',
  'f50b0000-0000-0000-0000-000000000301', 'f50b0000-0000-0000-0000-000000000302', 'Pediu para sair',
  '5541966660003', 'active');
insert into public.crm_contact_suppressions(empresa_id, lead_id, channel, reason, source, active)
values ('f50b0000-0000-0000-0000-000000000010', 'f50b0000-0000-0000-0000-000000000401', 'whatsapp', 'SAIR', 'pgtap', true);
insert into public.blacklist(user_id, phone, label)
values ('f50b0000-0000-0000-0000-000000000003', '5541955550004', 'lista negra');
select set_config('request.jwt.claims', '{"sub":"f50b0000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Quem saiu', '(41) 96666-0003')->>'status',
  'bloqueado', 'número que pediu SAIR é recusado');
select is(public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Lista negra', '(41) 95555-0004')->>'status',
  'bloqueado', 'número da lista negra é recusado');
reset role;
select is((select count(*)::integer from public.crm_leads where contact_number = '5541955550004'), 0,
  'o número da lista negra não virou lead');

-- 6. Isolamento: quem não é da empresa não cria; vendedor B cria na fila da franquia B, nunca na A.
select set_config('request.jwt.claims', '{"sub":"f50b0000-0000-0000-0000-000000000006","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Invasor', '(41) 94444-0005')$$,
  '42501', null, 'vendedor sem vínculo com a empresa não cria lead nela');
reset role;
select set_config('request.jwt.claims', '{"sub":"f50b0000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select set_config('f50b.r4', public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Cliente do B',
  '(41) 93333-0006')::text, true);
reset role;
select is((select claimed_from_queue_id from public.crm_leads where id = (current_setting('f50b.r4')::jsonb->>'leadId')::uuid),
  current_setting('f50b.qb')::uuid, 'o vendedor da franquia B cria na fila da B, não na da A');
select is((select assigned_seller_id from public.crm_leads where id = (current_setting('f50b.r4')::jsonb->>'leadId')::uuid),
  'f50b0000-0000-0000-0000-000000000005'::uuid, 'e o lead é dele');

-- 7. F52-S (20261031260200): CPF/CNPJ com dígito verificador errado é recusado e a venda não nasce
-- (antes o attach devolvia "invalid" e o documento era ignorado em silêncio).
select ok(has_function_privilege('authenticated', 'public.eva_vendedor_venda_documento(uuid,uuid,text,text)', 'execute')
    and not has_function_privilege('anon', 'public.eva_vendedor_venda_documento(uuid,uuid,text,text)', 'execute')
    and not has_function_privilege('service_role', 'public.eva_vendedor_venda_documento(uuid,uuid,text,text)', 'execute'),
  'documento: EXECUTE só do authenticated');
set local role authenticated;
select throws_ok($$select public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'CPF errado',
    '(41) 92222-0007', '111.444.777-36')$$,
  '22023', 'CPF ou CNPJ inválido.', 'CPF com dígito verificador errado é recusado');
select throws_ok($$select public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'CNPJ errado',
    '(41) 92222-0008', '11.222.333/0001-82')$$,
  '22023', 'CPF ou CNPJ inválido.', 'CNPJ com dígito verificador errado é recusado');
select throws_ok(format($$select public.eva_vendedor_venda_documento('f50b0000-0000-0000-0000-000000000010', %L,
    '00000000000', null)$$, current_setting('f50b.r4')::jsonb->>'leadId'),
  '22023', 'CPF ou CNPJ inválido.', 'documento direto: CPF repetido (000...) é recusado');
select set_config('f50b.r6', public.eva_vendedor_venda_criar('f50b0000-0000-0000-0000-000000000010', 'Empresa certa',
  '(41) 92222-0009', '11.222.333/0001-81')::text, true);
reset role;
select is((select count(*)::integer from public.crm_leads where empresa_id = 'f50b0000-0000-0000-0000-000000000010'
    and contact_number in ('5541922220007', '5541922220008')), 0,
  'documento inválido: o lead não fica gravado (a transação volta inteira)');
select is((select d.kind || ':' || d.document from private.eva_customer_documents d
    where d.lead_id = (current_setting('f50b.r6')::jsonb->>'leadId')::uuid),
  'cnpj:11222333000181', 'CNPJ válido continua gravado como identidade do lead');

select * from finish();
rollback;
