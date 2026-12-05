begin;

create extension if not exists pgtap with schema extensions;

select plan(15);

-- 20261026600000: só um trigger de jornada em blast_contacts.
select hasnt_trigger(
  'public', 'blast_contacts', 'blast_contacts_track_journey',
  'o trigger antigo da fase Lovable (jornada em dobro) não existe'
);
select has_trigger(
  'public', 'blast_contacts', 'crm_track_blast_contact_journey',
  'o trigger do repositório continua gravando a jornada'
);
select has_index('public', 'blacklist', 'blacklist_user_phone_idx', 'blacklist consultada por (dono, telefone)');
select has_index(
  'public', 'blast_contacts', 'blast_contacts_campaign_phone_idx',
  'repetição consultada por (campanha, telefone)'
);

-- 20261026600100: objetos que existiam só em produção.
select has_function(
  'private', 'materialize_blast_campaign_queue', array['uuid', 'jsonb', 'jsonb'],
  'a montagem da fila de campanha está no repositório'
);
select has_function(
  'public', 'materialize_blast_campaign_queue_from_cofre', array['uuid', 'jsonb', 'jsonb'],
  'o wrapper exposto da montagem da fila está no repositório'
);
select ok(
  not has_function_privilege('authenticated', 'public.materialize_blast_campaign_queue_from_cofre(uuid,jsonb,jsonb)', 'EXECUTE'),
  'usuário logado não monta fila de campanha'
);
select ok(
  not has_function_privilege('anon', 'public.materialize_blast_campaign_queue_from_cofre(uuid,jsonb,jsonb)', 'EXECUTE'),
  'anônimo não monta fila de campanha'
);
select has_view('public', 'campaign_operational_metrics', 'painel operacional da campanha');
select has_view('public', 'campaign_operational_alerts', 'alertas operacionais da campanha');

-- Fixture: dono, empresa, agente, campanha e um contato.
select set_config(
  'request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-0000000060a1","role":"authenticated"}',
  true
);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '10000000-0000-0000-0000-0000000060a1',
  '00000000-0000-0000-0000-000000000000',
  'authenticated',
  'authenticated',
  'jornada-unica@example.test',
  'not-used-in-tests',
  now(),
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  now(),
  now()
) on conflict (id) do nothing;

insert into public.profiles (id, name, active)
values ('10000000-0000-0000-0000-0000000060a1', 'Dono da jornada', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role)
select id, '10000000-0000-0000-0000-0000000060a1', 'admin'
from public.crm_empresas
where slug = 'yatta-comercial'
on conflict (empresa_id, user_id) do nothing;

insert into public.agents (id, user_id, name, status)
values (
  '30000000-0000-0000-0000-0000000060a1',
  '10000000-0000-0000-0000-0000000060a1',
  'Agente da jornada',
  'active'
);

insert into public.blast_campaigns (
  id, agent_id, user_id, name, status, total_contacts, interval_seconds, approval_status,
  send_window_start, send_window_end, send_weekdays, send_timezone, empresa_id
)
select
  '50000000-0000-0000-0000-0000000060a1',
  '30000000-0000-0000-0000-0000000060a1',
  '10000000-0000-0000-0000-0000000060a1',
  'Campanha da jornada',
  'pending',
  1,
  5,
  'approved',
  time '00:00:00',
  time '23:59:59.999999',
  array[1,2,3,4,5,6,7]::smallint[],
  'UTC',
  id
from public.crm_empresas
where slug = 'yatta-comercial';

insert into public.blast_contacts (id, campaign_id, phone, status, next_attempt_at)
values ('60000000-0000-0000-0000-0000000060a1', '50000000-0000-0000-0000-0000000060a1', '5541988880001', 'pending', now());

select is(
  (select count(*)::integer from public.crm_campaign_lead_journey
    where contact_id = '60000000-0000-0000-0000-0000000060a1' and event_type = 'reserved'),
  1,
  'inserir o contato gera UMA jornada reserved'
);

update public.blast_contacts
   set status = 'sent', sent_at = now()
 where id = '60000000-0000-0000-0000-0000000060a1';

select is(
  (select count(*)::integer from public.crm_campaign_lead_journey
    where contact_id = '60000000-0000-0000-0000-0000000060a1' and event_type = 'sent'),
  1,
  'enviar o contato gera UMA jornada sent'
);
select is(
  (select count(*)::integer from public.crm_campaign_lead_journey
    where contact_id = '60000000-0000-0000-0000-0000000060a1'),
  2,
  'o contato tem exatamente duas jornadas (reserved e sent)'
);
select is(
  (select count(*)::integer from private.crm_campaign_lead_sync_outbox outbox
    join public.crm_campaign_lead_journey journey on journey.id = outbox.journey_id
   where journey.contact_id = '60000000-0000-0000-0000-0000000060a1'),
  2,
  'o ERP recebe cada evento uma vez só'
);

-- O painel operacional enxerga a campanha com o contato enviado.
select is(
  (select sent from public.campaign_operational_metrics where campaign_id = '50000000-0000-0000-0000-0000000060a1'),
  1,
  'campaign_operational_metrics conta o envio'
);

select * from finish();

rollback;
