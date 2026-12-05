-- Seed da homologação EVA, parte 20: funil, leads e conversas de WhatsApp.
--
-- O aparelho de WhatsApp é fictício: status "disconnected", circuito aberto
-- por 100 anos e sem linha em private.device_credentials (sem credencial,
-- toda tentativa de envio falha). O agente nasce "inactive" e as conversas
-- nascem pausadas por humano. Mensagens são só histórico: nenhuma linha entra
-- na fila de envio. No fim, os leads ficam com WhatsApp/e-mail "opted_out".

do $crm$
declare
  v_matriz uuid;
  v_mm uuid;
  v_clevel uuid := pg_temp.hid(2, 1);
  v_sellers uuid[] := array[pg_temp.hid(2, 3), pg_temp.hid(2, 4)];
  v_vend_revenda uuid := pg_temp.hid(2, 7);
  v_pipe uuid := pg_temp.hid(10, 1);
  v_stages uuid[] := array[
    pg_temp.hid(11, 1), pg_temp.hid(11, 2), pg_temp.hid(11, 3), pg_temp.hid(11, 4), pg_temp.hid(11, 5)
  ];
  v_device uuid := pg_temp.hid(40, 1);
  v_agent uuid := pg_temp.hid(41, 1);
  v_fila_revenda uuid;
  v_nomes text[] := array[
    'Ana Teste Ribeiro', 'Bruno Exemplo Lima', 'Cecília Fictícia Rocha', 'Diego Modelo Alves',
    'Elisa Amostra Costa', 'Fernando Simulado Dias', 'Gabriela Demo Nunes', 'Heitor Protótipo Melo',
    'Isabela Ensaio Pires', 'João Piloto Barros', 'Karina Rascunho Teixeira', 'Lucas Sandbox Moura',
    'Marina Homolog Freitas', 'Nelson Fixture Cardoso', 'Olívia Mock Araújo', 'Paulo Stub Correia',
    'Quésia Dummy Ramos', 'Rafael Placeholder Gomes', 'Sabrina Ficha Martins', 'Tiago Cobaia Lopes',
    'Úrsula Teste Batista', 'Vitor Exemplo Campos', 'Wagner Fictício Reis', 'Yara Modelo Fonseca'
  ];
  v_lifecycle text[] := array['active', 'active', 'qualified', 'converted', 'lost'];
  v_lead uuid;
  v_conv uuid;
  i integer;
begin
  v_matriz := pg_temp.empresa_mm();
  select id into strict v_mm from public.eva_products where code = 'MOBIMEDICAL';

  insert into public.pipelines (id, name, owner_id, position, empresa_id, product_key)
  values (v_pipe, 'MobiMedical (homologação)', v_clevel, 0, v_matriz, 'MOBIMEDICAL')
  on conflict (id) do nothing;

  insert into public.pipeline_stages (id, pipeline_id, name, position, empresa_id) values
    (v_stages[1], v_pipe, 'Novo contato', 0, v_matriz),
    (v_stages[2], v_pipe, 'Qualificado', 1, v_matriz),
    (v_stages[3], v_pipe, 'Proposta enviada', 2, v_matriz),
    (v_stages[4], v_pipe, 'Fechado', 3, v_matriz),
    (v_stages[5], v_pipe, 'Perdido', 4, v_matriz)
  on conflict (id) do nothing;

  insert into public.pipeline_sellers (pipeline_id, seller_id, position, empresa_id) values
    (v_pipe, v_sellers[1], 0, v_matriz),
    (v_pipe, v_sellers[2], 1, v_matriz),
    (v_pipe, v_vend_revenda, 2, v_matriz)
  on conflict do nothing;

  -- Aparelho e agente fictícios: nunca conectam nem respondem.
  insert into public.devices (id, user_id, name, instance_name, phone_number, status, provider, provider_state, circuit_open_until)
  values (v_device, v_clevel, 'WhatsApp fictício (homologação)', 'eva-homolog-fake-1', pg_temp.fone(9000),
          'disconnected', 'uazapi', 'homolog_fake', now() + interval '100 years')
  on conflict (id) do nothing;

  insert into public.device_empresa_assignments (id, device_id, empresa_id, assigned_by, product_key)
  values (pg_temp.hid(40, 101), v_device, v_matriz, v_clevel, 'MOBIMEDICAL')
  on conflict (id) do nothing;

  insert into public.agents (id, user_id, empresa_id, name, type, status, crm_enabled, crm_pipeline_id, crm_default_stage_id)
  values (v_agent, v_clevel, v_matriz, 'Eva atendimento (homologação)', 'receptive', 'inactive', true, v_pipe, v_stages[1])
  on conflict (id) do nothing;

  -- 24 leads diretos da matriz, espalhados pelo funil.
  for i in 1..array_length(v_nomes, 1) loop
    v_lead := pg_temp.hid(20, i);
    insert into public.crm_leads (
      id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, primary_email,
      assigned_seller_id, lifecycle_status, routed_product_id, value, notes, created_at
    ) values (
      v_lead, v_matriz, v_pipe, v_stages[1 + (i - 1) % 5], v_nomes[i], pg_temp.fone(i),
      format('lead%s@eva-homolog.test', i),
      case when i % 3 = 0 then null else v_sellers[1 + i % 2] end,
      v_lifecycle[1 + (i - 1) % 5], v_mm, (array[39.90, 59.90, 89.90])[1 + i % 3],
      'Lead fictício do seed de homologação',
      now() - make_interval(days => 40 - i)
    ) on conflict (id) do nothing;
  end loop;

  -- 3 leads da revenda, na fila criada pelo gatilho da unidade.
  select q.id into v_fila_revenda
  from public.crm_lead_intake_queues q
  where q.commercial_team_id = pg_temp.hid(3, 2)
  order by q.created_at
  limit 1;

  for i in 1..3 loop
    insert into public.crm_leads (
      id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, lifecycle_status,
      lead_queue_id, assigned_seller_id, routed_product_id, notes
    ) values (
      pg_temp.hid(20, 100 + i), v_matriz, v_pipe, v_stages[2], format('Cliente Revenda %s (teste)', i),
      pg_temp.fone(100 + i), 'active', v_fila_revenda, v_vend_revenda, v_mm, 'Lead fictício da revenda'
    ) on conflict (id) do nothing;
  end loop;

  -- Conversas de WhatsApp (histórico) para os 12 primeiros leads.
  for i in 1..12 loop
    v_lead := pg_temp.hid(20, i);
    v_conv := pg_temp.hid(30, i);
    insert into public.conversations (
      id, agent_id, device_id, instance_name, contact_number, contact_name, status, agent_paused, paused_by,
      is_waiting_reply, last_message_at, empresa_id, created_at
    ) values (
      v_conv, v_agent, v_device, 'eva-homolog-fake-1', pg_temp.fone(i), v_nomes[i],
      (array['active', 'paused', 'transferred', 'closed']::public.conversation_status[])[1 + (i - 1) % 4],
      true, 'human', false, now() - make_interval(hours => i), v_matriz, now() - make_interval(days => 12 - i)
    ) on conflict (id) do nothing;

    update public.crm_leads set conversation_id = v_conv where id = v_lead and conversation_id is null;

    insert into public.messages (id, conversation_id, role, content, created_at) values
      (pg_temp.hid(31, i * 10 + 1), v_conv, 'user',
       'Oi, vi o anúncio da telemedicina. Como funciona?', now() - make_interval(hours => i, mins => 30)),
      (pg_temp.hid(31, i * 10 + 2), v_conv, 'assistant',
       'Olá! A MobiMedical tem consulta online 24h. Temos planos Individual, Duplo e Familiar. Posso te mostrar?',
       now() - make_interval(hours => i, mins => 29)),
      (pg_temp.hid(31, i * 10 + 3), v_conv, 'user',
       (array['Quanto custa o familiar?', 'Quero o individual.', 'Vou pensar, obrigado.', 'Tem para empresa?'])[1 + i % 4],
       now() - make_interval(hours => i, mins => 20)),
      (pg_temp.hid(31, i * 10 + 4), v_conv, 'assistant',
       'Mensagem fictícia de homologação: um vendedor vai continuar o atendimento.',
       now() - make_interval(hours => i, mins => 19))
    on conflict (id) do nothing;
  end loop;

  -- O gatilho de lead marca WhatsApp/e-mail como "opted_in". Na homologação
  -- ninguém recebe campanha: todos ficam "opted_out".
  update public.crm_contact_preferences
     set preference = 'opted_out'
   where empresa_id = v_matriz
     and preference is distinct from 'opted_out';
end
$crm$;
