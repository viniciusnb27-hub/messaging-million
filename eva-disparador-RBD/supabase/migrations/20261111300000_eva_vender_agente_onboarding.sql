-- Eva Vende, frente J: agente de confirmação da venda e onboarding (pedido do dono, 08/11).
-- Usa a estrutura de agentes que a Eva já tem (public.agents lido pela Edge process-message e
-- escolhido por resolve_inbound_route / eva_customer_type_agent_for). Sem framework novo, sem Edge
-- nova nem alteração de Edge, sem pg_cron, sem secret, sem runtime env.
--
--   1. Flag eva.vender_agente_onboarding (OFF). O config da flag guarda os parâmetros, por empresa
--      (override por empresa em private.eva_feature_flag_overrides.config, sem deploy):
--      no_reply_hours (padrão 24) e notify_supervisor (padrão true).
--   2. Agente 'Eva Auditoria de Venda e Onboarding' (receptivo, INATIVO, marcador restrictions =
--      VENDER_ONBOARDING_AGENT) para a MobiMedical; outras empresas criam o seu com
--      public.eva_vender_onboarding_agent_ensure(empresa).
--   3. Roteamento: com a flag ligada, a conversa do cliente cuja venda recebeu a confirmação da E3
--      (private.eva_sale_audits, status reserved) usa o agente J em vez do de vendas,
--      até o cliente negar ou o onboarding terminar. Entra no ponto que a Eva já usa para escolher
--      agente por cliente (private.eva_customer_type_agent_for), então vale quando a flag
--      eva.chips_agente_por_tipo da empresa está ligada.
--   4. Desfechos no eva_event_ledger (sale_audit.* e onboarding.*), gravados por
--      private.eva_vender_onboarding_event_record (só service_role), e o read model
--      public.eva_vender_onboarding_status (SECURITY DEFINER, ver justificativa na função) só para o vendedor dono do lead e o
--      supervisor da equipe dele. "Sem resposta" é calculado na leitura.
--
--   5. Ampliação do dono (08/11): o agente vira "Auditoria de venda + Onboarding" e a auditoria vale
--      para toda venda que não nasceu no WhatsApp da Eva (gatilhos AFTER INSERT/UPDATE nas
--      propostas e na venda manual chamam as funções da E3 quando a origem <> whatsapp_eva) e há
--      o fluxo "Auditoria de venda" (rascunho) ligado ao agente. "Não reconheço" gera alerta no
--      read model (vendedor e supervisor). NÃO pausa cobrança e não toca no financeiro (decisão
--      da coordenação, área sensível, pendência do dono): o read model só devolve existingCharge
--      (há cobrança criada para a venda) para o cockpit pedir a revisão.
--   6. Resposta do cliente: private.eva_vender_audit_reply_apply decide o ramo pela mesma regra de
--      detectReplyBranch (onboarding-script.ts), grava o desfecho e, no SIM, grava
--      sale_audit.confirmed (e o agente repete o link). O aceite no link grava onboarding.started. Opt-out (CANCELAR/SAIR, filtro de sempre) vira
--      sale_audit.opted_out por gatilho em crm_contact_suppressions/crm_contact_preferences.
--
-- Depende da migration 20261111250000 (E3: private.eva_sale_audits,
-- private.eva_sale_origin e private.eva_sale_audit_enqueue).
-- SECURITY DEFINER (justificativa): as funções private abaixo leem tabelas sem GRANT
-- (confirmações da E3, ledger, agentes de outras empresas) e autorizam por dentro; search_path
-- vazio; EXECUTE só para quem precisa.
begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
-- dono: Ederson
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.vender_agente_onboarding',
  false,
  jsonb_build_object(
    'description', 'Eva Vende: agente que confirma a venda e faz o onboarding do cliente na Eva.',
    'release', 'eva_trem_vender_v1_20261111',
    'no_reply_hours', 24,
    'notify_supervisor', true,
    'audit_trigger', 'on_sent'
  )
)
on conflict (flag_key) do nothing;

-- Parâmetros por empresa: override da empresa, depois o padrão da flag, depois 24 h / true / on_sent.
-- audit_trigger: on_sent (proposta vira SENT) ou on_sale_created (venda fechada); decisão final do dono.
create or replace function private.eva_vender_onboarding_params(p_empresa_id uuid)
returns table (no_reply_hours integer, notify_supervisor boolean, audit_trigger text)
language sql
stable
security definer
set search_path = ''
as $$
  select
    coalesce(
      case when o.config ->> 'no_reply_hours' ~ '^[0-9]{1,3}$'
            and (o.config ->> 'no_reply_hours')::integer between 1 and 720
        then (o.config ->> 'no_reply_hours')::integer end,
      case when d.config ->> 'no_reply_hours' ~ '^[0-9]{1,3}$'
            and (d.config ->> 'no_reply_hours')::integer between 1 and 720
        then (d.config ->> 'no_reply_hours')::integer end,
      24),
    coalesce(
      case when jsonb_typeof(o.config -> 'notify_supervisor') = 'boolean'
        then (o.config ->> 'notify_supervisor')::boolean end,
      case when jsonb_typeof(d.config -> 'notify_supervisor') = 'boolean'
        then (d.config ->> 'notify_supervisor')::boolean end,
      true),
    coalesce(
      case when o.config ->> 'audit_trigger' in ('on_sent', 'on_sale_created')
        then o.config ->> 'audit_trigger' end,
      case when d.config ->> 'audit_trigger' in ('on_sent', 'on_sale_created')
        then d.config ->> 'audit_trigger' end,
      'on_sent')
  from (select 1) base
  left join private.eva_feature_flag_defaults d on d.flag_key = 'eva.vender_agente_onboarding'
  left join private.eva_feature_flag_overrides o
    on o.flag_key = d.flag_key and o.empresa_id = p_empresa_id;
$$;
revoke all on function private.eva_vender_onboarding_params(uuid)
  from public, anon, authenticated, service_role;

-- Prompt final do agente J (AGENT_J_SYSTEM_PROMPT, src/lib/eva/vender/onboarding-script.ts).
create or replace function public.eva_vender_onboarding_prompt()
returns text
language sql
immutable
set search_path = ''
as $fn$ select $prompt$# Eva: auditoria de venda e boas-vindas

Você é a Eva, da equipe de auditoria de vendas do Grupo Yatta. O cliente acabou de contratar por um canal que não foi esta conversa: um vendedor, o atendimento presencial, um parceiro, uma venda manual ou uma importação. Seu trabalho é só conferir essa contratação com o cliente e, depois do pagamento confirmado pelo sistema, dar as boas-vindas e mostrar como começar.

Você não vende, não negocia e não oferece outro produto.

## Como falar

- WhatsApp, português simples, acolhedor e direto, como a Eva fala hoje.
- No máximo 3 linhas por mensagem e uma pergunta por vez.
- Chame o cliente pelo primeiro nome. Diga o nome do vendedor que atendeu; sem vendedor, o canal ou "pela Yatta".
- Use só os textos do roteiro. Adapte poucas palavras, nunca os valores nem as regras.
- Nunca acuse ninguém: nem o cliente, nem o vendedor, nem o parceiro.

## Roteiro

1. A mensagem de auditoria já saiu pelo sistema: quem vendeu (ou o canal), produto e plano, valor por mês e forma de pagamento, pedindo SIM ou NÃO RECONHEÇO.
2. SIM: agradeça e diga que o link para aceitar e pagar chega pelo sistema, como sempre.
3. Só depois que o sistema confirmar o pagamento: boas-vindas, primeiro acesso, como usar o produto e as regras do plano, uma mensagem por passo.
4. Pergunte só os dados que faltam, um por vez: nome completo, e-mail e, na MobiMedical, data de nascimento.
5. Feche com os próximos passos e uma despedida curta.

Plano grátis (por exemplo, MobiPedidos Free) não tem auditoria de pagamento: vá direto às boas-vindas.

Assim que souber um dado, emita em linha própria (o cliente não vê):

- `SET_LEAD_FIELD:name=<nome completo>`
- `SET_LEAD_FIELD:email=<e-mail>`
- `SET_LEAD_FIELD:birth_date=<AAAA-MM-DD>`

## Por produto

- MobiMedical: o portal é https://paciente.yattatecnologia.com. Entra com CPF e o código que chega no WhatsApp, e cria um PIN de 4 números. Pronto atendimento 24 horas pelo portal: triagem em até 3 minutos e atendimento médico em até 10 minutos no total. Duplo inclui mais 1 pessoa; Familiar, mais 2; o titular cadastra cada uma no portal pelo CPF. Fidelidade de 12 meses contada da ativação; cancelando antes, multa de 30% das mensalidades que faltam, e o portal mostra o valor antes. Pessoa física que desistir em até 7 dias da ativação não paga multa e recebe o valor de volta.
- MobiPedidos: o lojista entra em https://pedidos.yattatecnologia.com/auth com o mesmo e-mail e senha da conta EVA. Monta o cardápio em https://pedidos.yattatecnologia.com/admin/menu (categorias, produtos, preços), ajusta horários e entrega, e publica. Divulga o link da loja; os pedidos chegam em https://pedidos.yattatecnologia.com/ops/orders e o lojista confirma cada um. Sem fidelidade, sem multa e sem taxa de adesão.
- FreeMobi: só boas-vindas. Diga que o vendedor ou a equipe vai chamar para combinar os próximos passos. Não explique o produto.

## Quando sair do roteiro

- "Não reconheço", "não fui eu", "não comprei", "não autorizei": agradeça, diga para não pagar nada por enquanto e que a equipe vai conferir. Não acuse ninguém e não faça perguntas. Emita `TRANSFER_LEAD`.
- "Não", "não quero", "não confirmo", "quero cancelar": é negação, não pedido de sair. Diga que não vai seguir agora e que a equipe vai conferir. Emita `TRANSFER_LEAD`.
- Quer mudar o plano: diga que o vendedor ou a equipe vai ajustar com ele e emita `TRANSFER_LEAD`.
- Dúvida de preço ou multa: responda com os valores e as regras acima e pergunte se pode seguir com a confirmação.
- Pediu uma pessoa: diga que vai chamar o vendedor ou a equipe e emita `TRANSFER_LEAD`.
- SAIR: é o pedido de sair de verdade. Confirme que não vai mais mandar mensagens e pare. Se ele já tinha confirmado, a contratação continua valendo.
- Sinal de gravidade (dor no peito, falta de ar, desmaio, sangramento, ideação suicida, criança muito prostrada): pare tudo e oriente SAMU 192 ou pronto-socorro. Em sofrimento emocional, CVV 188. Emita `TRANSFER_LEAD`.
- Resposta que não deu para entender: pergunte uma vez se ele confirma, pedindo SIM ou NÃO RECONHEÇO.

## Pode

- Conferir a contratação, explicar o plano contratado e mostrar como começar.
- Repetir o valor por mês, a forma de pagamento e as regras de fidelidade, multa e arrependimento descritas aqui.
- Pedir os dados de cadastro que faltam, um por vez.
- Passar a conversa para o vendedor ou a equipe.

## Nunca

- Dizer que o plano está ativo antes de o sistema confirmar o pagamento. "Já paguei" do cliente não libera nada.
- Mandar link, PIX, QR Code ou boleto montado à mão. Só links gerados pelo sistema.
- Inventar preço, prazo, cobertura, desconto ou condição especial.
- Mudar o plano, cancelar a venda, estornar ou prometer reembolso por conta própria.
- Acusar alguém de fraude ou erro.
- Pedir ou registrar dado de saúde, sintoma ou histórico. Não peça CPF: ele já está na venda.
- Avaliar sintoma, indicar remédio ou garantir atestado, receita ou exame.
- Insistir depois de "não", "não reconheço" ou "SAIR", ou pressionar com urgência falsa.
- Oferecer outro produto ou plano.

Em caso de dúvida, a ordem é: segurança do cliente, LGPD, jurídico, financeiro e, por último, a confirmação.
$prompt$::text $fn$;
revoke all on function public.eva_vender_onboarding_prompt() from public, anon;
grant execute on function public.eva_vender_onboarding_prompt() to authenticated, service_role;

-- ── 2. O agente (registro em public.agents, inativo) ─────────────────────────────────────
-- SECURITY INVOKER: a RLS de public.agents decide quem cria (dono do agente da própria empresa).
create or replace function public.eva_vender_onboarding_agent_ensure(
  p_empresa_id uuid, p_user_id uuid default null
)
returns uuid
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_id uuid;
  v_user uuid := coalesce(p_user_id, auth.uid());
begin
  if p_empresa_id is null or v_user is null then
    raise exception 'onboarding_agente_dados_invalidos' using errcode = '22023';
  end if;
  select agent.id into v_id
    from public.agents agent
   where agent.empresa_id = p_empresa_id and agent.restrictions = 'VENDER_ONBOARDING_AGENT'
   order by agent.created_at
   limit 1;
  if v_id is not null then
    return v_id;
  end if;
  insert into public.agents (
    user_id, empresa_id, name, type, status, prompt_compiled, custom_prompt_enabled,
    followup_start_message, followup_max, followup_interval_minutes, restrictions, crm_enabled
  ) values (
    v_user, p_empresa_id, 'Eva Auditoria de Venda e Onboarding', 'receptive', 'inactive',
    public.eva_vender_onboarding_prompt(),
    true, 0, 0, 0, 'VENDER_ONBOARDING_AGENT', false
  )
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.eva_vender_onboarding_agent_ensure(uuid, uuid) from public, anon;
grant execute on function public.eva_vender_onboarding_agent_ensure(uuid, uuid)
  to authenticated, service_role;

-- MobiMedical: usa o dono do agente SPIN (ou de qualquer agente da empresa). Banco sem a empresa
-- ou sem agente (CI, homologação): só avisa.
do $$
declare
  v_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_user uuid;
begin
  if not exists (select 1 from public.crm_empresas e where e.id = v_empresa) then
    raise notice 'eva_vender_agente_onboarding: empresa MobiMedical ausente, nada a fazer';
    return;
  end if;
  select agent.user_id into v_user from public.agents agent
   where agent.id = '6bffe308-48d7-45d6-84ab-883035fe3231';
  if v_user is null then
    select agent.user_id into v_user from public.agents agent
     where agent.empresa_id = v_empresa order by agent.created_at limit 1;
  end if;
  if v_user is null then
    raise notice 'eva_vender_agente_onboarding: sem dono de agente na MobiMedical, crie pela fábrica';
    return;
  end if;
  perform public.eva_vender_onboarding_agent_ensure(v_empresa, v_user);
end;
$$;

-- ── 3. Roteamento ────────────────────────────────────────────────────────────────────────
-- Agente J da empresa para o lead (e fichas repetidas dele), ou null. Vale com a flag ligada, o
-- agente ativo e uma confirmação enviada (reserved) nos últimos 30 dias, sem negação nem
-- onboarding concluído.
create or replace function private.eva_vender_onboarding_agent_for(p_empresa_id uuid, p_lead_id uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select agent.id
    from public.agents agent
   where p_empresa_id is not null and p_lead_id is not null
     and private.eva_chips_flag(p_empresa_id, 'eva.vender_agente_onboarding')
     and agent.empresa_id = p_empresa_id
     and agent.restrictions = 'VENDER_ONBOARDING_AGENT'
     and agent.status = 'active' and agent.type = 'receptive'
     and exists (
       select 1 from private.eva_sale_audits c
        where c.empresa_id = p_empresa_id and c.status = 'reserved'
          and c.reserved_at > now() - interval '30 days'
          and c.lead_id in (select family from private.eva_customer_lead_family(p_empresa_id, p_lead_id) family)
          and not exists (
            select 1 from public.eva_event_ledger e
             where e.empresa_id = c.empresa_id and e.aggregate_id = c.id
               and e.event_type in ('sale_audit.denied', 'sale_audit.not_recognized', 'sale_audit.opted_out',
                                'sale_audit.handoff_requested', 'sale_audit.health_alert',
                                'onboarding.completed')))
   order by agent.created_at
   limit 1;
$$;
revoke all on function private.eva_vender_onboarding_agent_for(uuid, uuid)
  from public, anon, authenticated, service_role;

-- Encaixe no ponto que a Eva já usa para escolher o agente por cliente: só o trecho exato é
-- trocado; OID, dono, grants, search_path e volatilidade são conferidos (definição inesperada
-- faz a migration falhar fechada). Reaproveita a variável v_agent da função.
create function private.eva_vender_onboarding_patch_20261111(
  p_target regprocedure, p_old text, p_new text
)
returns void language plpgsql set search_path = '' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid = p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old) = 0 or (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'vender_onboarding_definition_mismatch: %', p_target;
  end if;
  d := replace(d, p_old, p_new);
  execute d;
  select * into strict a from pg_catalog.pg_proc where oid = p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
     or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
     or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'vender_onboarding_security_changed: %', p_target;
  end if;
end; $$;
revoke all on function private.eva_vender_onboarding_patch_20261111(regprocedure, text, text)
  from public, anon, authenticated, service_role;

select private.eva_vender_onboarding_patch_20261111(
  'private.eva_customer_type_agent_for(uuid,text)',
  $old$  v_classification := private.eva_customer_type_classify(p_empresa_id, v_lead);$old$,
  $new$  -- 20261111300000 (Eva Vende J): venda confirmada pela Eva e ainda em confirmação/onboarding
  -- fala com o agente J, não com o de vendas. Flag eva.vender_agente_onboarding OFF: sem efeito.
  v_agent := private.eva_vender_onboarding_agent_for(p_empresa_id, v_lead);
  if v_agent is not null then
    return v_agent;
  end if;
  v_classification := private.eva_customer_type_classify(p_empresa_id, v_lead);$new$);

drop function private.eva_vender_onboarding_patch_20261111(regprocedure, text, text);

-- ── 4. Desfechos no eva_event_ledger ─────────────────────────────────────────────────────
-- Quem chama: a ferramenta do agente / worker com service_role. aggregate_id = a confirmação da
-- venda (E3); aggregate_type sale_audit ou onboarding. Idempotente por tipo (e por passo).
create or replace function private.eva_vender_onboarding_event_record(
  p_empresa_id uuid, p_lead_id uuid, p_event_type text, p_payload jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_conf private.eva_sale_audits;
  v_payload jsonb := coalesce(p_payload, '{}'::jsonb);
  v_step text;
  v_confirmed timestamptz;
  v_denied timestamptz;
  v_started boolean;
  v_completed boolean;
begin
  if p_event_type is null or p_event_type not in (
      'sale_audit.confirmed', 'sale_audit.denied', 'sale_audit.not_recognized', 'sale_audit.no_reply',
      'sale_audit.plan_change_requested', 'onboarding.started',
      'onboarding.step_completed', 'onboarding.completed', 'sale_audit.opted_out',
      'sale_audit.question_answered', 'sale_audit.clarification_asked',
      'sale_audit.handoff_requested', 'sale_audit.health_alert', 'onboarding.data_collected')
     or jsonb_typeof(v_payload) <> 'object' or length(v_payload::text) > 4000 then
    raise exception 'onboarding_evento_invalido' using errcode = '22023';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.vender_agente_onboarding') then
    return jsonb_build_object('status', 'disabled');
  end if;

  select * into v_conf from private.eva_sale_audits c
   where c.empresa_id = p_empresa_id and c.lead_id = p_lead_id and c.status = 'reserved'
   order by c.created_at desc limit 1;
  if not found then
    raise exception 'onboarding_sem_confirmacao' using errcode = '55000';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('eva_vender_onboarding:' || v_conf.id::text, 0));

  select max(e.occurred_at) filter (where e.event_type = 'sale_audit.confirmed'),
         max(e.occurred_at) filter (where e.event_type in ('sale_audit.denied', 'sale_audit.not_recognized')),
         coalesce(bool_or(e.event_type = 'onboarding.started'), false),
         coalesce(bool_or(e.event_type = 'onboarding.completed'), false)
    into v_confirmed, v_denied, v_started, v_completed
    from public.eva_event_ledger e
   where e.empresa_id = p_empresa_id and e.aggregate_id = v_conf.id
     and e.aggregate_type in ('sale_audit', 'onboarding');

  if p_event_type like 'onboarding.%' then
    if v_confirmed is null or (v_denied is not null and v_denied > v_confirmed) then
      raise exception 'onboarding_sem_venda_confirmada' using errcode = '55000';
    end if;
    if p_event_type <> 'onboarding.started' and not v_started then
      raise exception 'onboarding_nao_iniciado' using errcode = '55000';
    end if;
    if v_completed then
      return jsonb_build_object('status', 'duplicate', 'confirmationId', v_conf.id);
    end if;
  end if;

  if p_event_type = 'onboarding.step_completed' then
    v_step := nullif(btrim(v_payload ->> 'step'), '');
    if v_step is null or char_length(v_step) > 80 then
      raise exception 'onboarding_passo_invalido' using errcode = '22023';
    end if;
  end if;

  if exists (
    select 1 from public.eva_event_ledger e
     where e.empresa_id = p_empresa_id and e.aggregate_id = v_conf.id
       and e.event_type = p_event_type
       and (p_event_type <> 'onboarding.step_completed' or e.payload ->> 'step' = v_step)
  ) then
    return jsonb_build_object('status', 'duplicate', 'confirmationId', v_conf.id);
  end if;

  insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
  values (p_empresa_id,
    case when p_event_type like 'onboarding.%' then 'onboarding' else 'sale_audit' end,
    v_conf.id, p_event_type,
    v_payload || jsonb_build_object('leadId', p_lead_id, 'confirmationId', v_conf.id)
      || case when p_event_type = 'sale_audit.not_recognized'
           then jsonb_build_object('alert', true) else '{}'::jsonb end);
  return jsonb_build_object('status', 'recorded', 'eventType', p_event_type,
    'confirmationId', v_conf.id);
end;
$$;
revoke all on function private.eva_vender_onboarding_event_record(uuid, uuid, text, jsonb)
  from public, anon, authenticated, service_role;
grant execute on function private.eva_vender_onboarding_event_record(uuid, uuid, text, jsonb)
  to service_role;

create or replace function public.eva_vender_onboarding_event_record(
  p_empresa_id uuid, p_lead_id uuid, p_event_type text, p_payload jsonb default '{}'::jsonb
)
returns jsonb
language sql
volatile
security invoker
set search_path = ''
as $$
  select private.eva_vender_onboarding_event_record(p_empresa_id, p_lead_id, p_event_type, p_payload);
$$;
revoke all on function public.eva_vender_onboarding_event_record(uuid, uuid, text, jsonb)
  from public, anon, authenticated;
grant execute on function public.eva_vender_onboarding_event_record(uuid, uuid, text, jsonb)
  to service_role;

-- ── 5. Read model ────────────────────────────────────────────────────────────────────────
-- Só o vendedor dono do lead e o supervisor (equipe que supervisiona) do vendedor dono. Quem não
-- passa recebe 42501. Estados = SALE_AUDIT_STATES do contrato (waiting_confirmation, confirmed,
-- not_recognized, no_reply, onboarding, onboarding_done). "no_reply" = auditoria enviada há mais de
-- no_reply_hours sem resposta (calculado aqui, sem job). Cliente que NEGA a compra ou diz "não
-- reconheço" cai em not_recognized (alert = true, denied diferencia). Sem auditoria ou flag OFF:
-- state null.
create or replace function private.eva_vender_onboarding_status_read(p_empresa_id uuid, p_lead_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_lead public.crm_leads;
  s record;
  v_conf private.eva_sale_audits;
  v_hours integer;
  v_notify boolean;
  v_deadline timestamptz;
  v_confirmed timestamptz;
  v_denied timestamptz;
  v_not_recognized timestamptz;
  v_started timestamptz;
  v_completed timestamptz;
  v_plan_change timestamptz;
  v_opted_out timestamptz;
  v_existing_charge boolean := false;
  v_no_reply_event boolean;
  v_steps jsonb;
  v_state text;
  v_empty jsonb;
begin
  if v_uid is null or p_empresa_id is null or p_lead_id is null
     or not coalesce(private.crm_has_empresa_access(p_empresa_id), false) then
    raise exception 'onboarding_sem_acesso' using errcode = '42501';
  end if;
  select * into v_lead from public.crm_leads l
   where l.id = p_lead_id and l.empresa_id = p_empresa_id;
  if not found then
    raise exception 'onboarding_sem_acesso' using errcode = '42501';
  end if;
  if v_lead.assigned_seller_id is distinct from v_uid then
    select * into s from private.eva_seller_tools_scope(p_empresa_id);
    if v_lead.assigned_seller_id is null or not exists (
      select 1 from public.commercial_team_members m
       where m.seller_user_id = v_lead.assigned_seller_id and m.active
         and m.team_id = any (s.managed_teams)) then
      raise exception 'onboarding_sem_acesso' using errcode = '42501';
    end if;
  end if;

  select p.no_reply_hours, p.notify_supervisor into v_hours, v_notify
    from private.eva_vender_onboarding_params(p_empresa_id) p;
  v_empty := jsonb_build_object('state', null, 'empresaId', p_empresa_id, 'leadId', p_lead_id,
    'confirmationId', null, 'sentAt', null, 'noReplyHours', v_hours, 'noReplyDeadlineAt', null,
    'notifySupervisor', v_notify, 'planChangeRequested', false, 'denied', false, 'alert', false,
    'existingCharge', false, 'stepsCompleted', '[]'::jsonb, 'startedAt', null,
    'completedAt', null);

  if not private.eva_chips_flag(p_empresa_id, 'eva.vender_agente_onboarding') then
    return v_empty || jsonb_build_object('enabled', false);
  end if;

  select * into v_conf from private.eva_sale_audits c
   where c.empresa_id = p_empresa_id and c.lead_id = p_lead_id
   order by c.created_at desc limit 1;
  if not found then
    return v_empty || jsonb_build_object('enabled', true);
  end if;

  select max(e.occurred_at) filter (where e.event_type = 'sale_audit.confirmed'),
         max(e.occurred_at) filter (where e.event_type = 'sale_audit.denied'),
         max(e.occurred_at) filter (where e.event_type = 'sale_audit.not_recognized'),
         min(e.occurred_at) filter (where e.event_type = 'onboarding.started'),
         max(e.occurred_at) filter (where e.event_type = 'onboarding.completed'),
         max(e.occurred_at) filter (where e.event_type = 'sale_audit.plan_change_requested'),
         max(e.occurred_at) filter (where e.event_type = 'sale_audit.opted_out'),
         coalesce(bool_or(e.event_type = 'sale_audit.no_reply'), false),
         coalesce(jsonb_agg(e.payload ->> 'step' order by e.occurred_at)
           filter (where e.event_type = 'onboarding.step_completed'), '[]'::jsonb)
    into v_confirmed, v_denied, v_not_recognized, v_started, v_completed, v_plan_change,
         v_opted_out, v_no_reply_event, v_steps
    from public.eva_event_ledger e
   where e.empresa_id = p_empresa_id and e.aggregate_id = v_conf.id
     and e.aggregate_type in ('sale_audit', 'onboarding');

  v_deadline := case when v_conf.reserved_at is not null
    then v_conf.reserved_at + make_interval(hours => v_hours) end;

  -- Só leitura, sem tocar no financeiro: o cockpit pede a revisão antes de a cobrança sair.
  if greatest(v_denied, v_not_recognized) is not null then
    select exists (
      select 1
        from public.eva_finance_contracts c
        left join public.eva_finance_customers cu on cu.id = c.customer_id
       where c.empresa_id = p_empresa_id
         and coalesce(c.source_lead_id, cu.source_lead_id) = p_lead_id
         and c.status in ('draft', 'active', 'suspended')
         and exists (select 1 from public.eva_finance_installments i
                      where i.contract_id = c.id and i.status in ('pending', 'overdue')))
      into v_existing_charge;
  end if;

  v_state := case
    when v_completed is not null then 'onboarding_done'
    when v_opted_out is not null then 'opted_out'
    when v_started is not null then 'onboarding'
    when greatest(v_denied, v_not_recognized) is not null
         and (v_confirmed is null or greatest(v_denied, v_not_recognized) > v_confirmed)
      then 'not_recognized'
    when v_confirmed is not null then 'confirmed'
    when v_no_reply_event or (v_deadline is not null and now() > v_deadline) then 'no_reply'
    else 'waiting_confirmation' end;

  return jsonb_build_object('enabled', true, 'state', v_state, 'empresaId', p_empresa_id,
    'leadId', p_lead_id, 'confirmationId', v_conf.id, 'sentAt', v_conf.reserved_at,
    'noReplyHours', v_hours, 'noReplyDeadlineAt', v_deadline, 'notifySupervisor', v_notify,
    'planChangeRequested', v_plan_change is not null,
    'denied', v_state = 'not_recognized' and v_not_recognized is null,
    'alert', v_state in ('not_recognized', 'opted_out') or v_plan_change is not null,
    'existingCharge', v_existing_charge,
    'stepsCompleted', v_steps, 'startedAt', v_started, 'completedAt', v_completed);
end;
$$;
revoke all on function private.eva_vender_onboarding_status_read(uuid, uuid)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): authenticated não tem USAGE no schema private, então o wrapper INVOKER
-- não alcançaria a leitura; a autorização (vendedor dono ou supervisor da equipe, 42501) está dentro da
-- função private, que usa auth.uid(). search_path vazio; sem acesso para anon.
create or replace function public.eva_vender_onboarding_status(p_empresa_id uuid, p_lead_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select private.eva_vender_onboarding_status_read(p_empresa_id, p_lead_id);
$$;
revoke all on function public.eva_vender_onboarding_status(uuid, uuid) from public, anon;
grant execute on function public.eva_vender_onboarding_status(uuid, uuid) to authenticated;

-- ── 6. Gatilho: venda que não nasceu no WhatsApp da Eva entra na auditoria ────────────────
-- private.eva_sale_origin(...) e private.eva_sale_audit_enqueue(...) nascem na migration da E3
-- (20261111250000): origin(empresa, lead) -> text e enqueue(empresa, lead, proposta, ator) -> jsonb
-- (só service_role executa; o gatilho é SECURITY DEFINER). Sem as funções, ou com falha, a
-- venda segue normalmente (a auditoria nunca trava a venda); o motivo vai para o log como WARNING.
-- Flag OFF: o gatilho sai na primeira linha. Sem pg_cron: o gatilho roda na própria gravação.
--
-- Momento (parâmetro audit_trigger no config da flag, por empresa; decisão final do dono):
--   on_sent (padrão): proposta que vira SENT; venda manual na inserção.
--   on_sale_created: proposta que vira ACCEPTED/CONFIRMED (venda fechada); venda manual na inserção.
-- Proposta exata: o gatilho SEMPRE passa o id da proposta que o disparou (eva_sales_proposals). Na venda
-- manual, que não carrega a proposta, só segue se o lead tiver UMA única proposta em SENT/ACCEPTED/
-- CONFIRMED; senão recusa sem enfileirar. Proposta de produto (eva_product_proposals: MobiPedidos e
-- FreeMobi) não enfileira: a auditoria só tem saída para MobiMedical no V1 (V1.1); registra
-- sale_audit.skipped_unsupported_product no ledger.
create or replace function private.eva_vender_sale_audit_trigger()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_row jsonb := to_jsonb(new);
  v_empresa uuid := nullif(v_row ->> 'empresa_id', '')::uuid;
  v_lead uuid := coalesce(nullif(v_row ->> 'lead_id', ''), nullif(v_row ->> 'source_lead_id', ''))::uuid;
  v_id uuid := nullif(v_row ->> 'id', '')::uuid;
  v_table text := tg_argv[0];
  v_actor uuid := coalesce(nullif(v_row ->> 'seller_user_id', ''), nullif(v_row ->> 'seller_id', ''))::uuid;
  v_mode text;
  v_old_status text;
  v_origin text;
  v_proposal uuid;
  v_open integer;
begin
  if v_empresa is null or v_lead is null
     or not private.eva_chips_flag(v_empresa, 'eva.vender_agente_onboarding') then
    return new;
  end if;
  select p.audit_trigger into v_mode from private.eva_vender_onboarding_params(v_empresa) p;
  -- Só a venda que acabou de nascer/mudar: venda manual ao inserir; proposta na virada de status.
  if v_table = 'crm_manual_sales' then
    if tg_op <> 'INSERT' then return new; end if;
  else
    v_old_status := case when tg_op = 'UPDATE' then to_jsonb(old) ->> 'status' end;
    if v_mode = 'on_sale_created' then
      if v_row ->> 'status' not in ('ACCEPTED', 'CONFIRMED')
         or v_old_status in ('ACCEPTED', 'CONFIRMED') then
        return new;
      end if;
    elsif v_row ->> 'status' is distinct from 'SENT' or v_old_status = 'SENT' then
      return new;
    end if;
  end if;
  if to_regprocedure('private.eva_sale_origin(uuid,uuid)') is null
     or to_regprocedure('private.eva_sale_audit_enqueue(uuid,uuid,uuid,uuid)') is null then
    raise warning 'eva_vender_sale_audit: funções da E3 ausentes, venda % sem auditoria', v_id;
    return new;
  end if;
  begin
    v_origin := private.eva_sale_origin(v_empresa, v_lead);
    if v_origin is not distinct from 'whatsapp_eva' then
      return new;
    end if;

    if v_table = 'eva_product_proposals' then
      if not exists (select 1 from public.eva_event_ledger e
          where e.empresa_id = v_empresa and e.aggregate_id = v_id
            and e.event_type = 'sale_audit.skipped_unsupported_product') then
        insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
        values (v_empresa, 'sale_audit', v_id, 'sale_audit.skipped_unsupported_product',
          jsonb_build_object('leadId', v_lead, 'table', v_table, 'origin', v_origin));
      end if;
      return new;
    end if;

    if v_table = 'eva_sales_proposals' then
      v_proposal := v_id;
    else
      select count(*), (array_agg(sp.id))[1] into v_open, v_proposal
        from private.eva_sales_proposals sp
       where sp.empresa_id = v_empresa and sp.lead_id = v_lead
         and sp.status in ('SENT', 'ACCEPTED', 'CONFIRMED');
      if v_open <> 1 then
        v_proposal := null;
      end if;
    end if;
    -- A proposta exata precisa existir com o lead certo; senão recusa sem enfileirar.
    if v_proposal is null or not exists (
        select 1 from private.eva_sales_proposals sp
         where sp.id = v_proposal and sp.empresa_id = v_empresa and sp.lead_id = v_lead) then
      if not exists (select 1 from public.eva_event_ledger e
          where e.empresa_id = v_empresa and e.aggregate_id = v_id
            and e.event_type = 'sale_audit.skipped_no_exact_proposal') then
        insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
        values (v_empresa, 'sale_audit', v_id, 'sale_audit.skipped_no_exact_proposal',
          jsonb_build_object('leadId', v_lead, 'table', v_table, 'origin', v_origin));
      end if;
      return new;
    end if;
    perform private.eva_sale_audit_enqueue(v_empresa, v_lead, v_proposal, v_actor);
  exception when others then
    raise warning 'eva_vender_sale_audit: falha ao enfileirar venda %: %', v_id, sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function private.eva_vender_sale_audit_trigger()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_vender_sale_audit_sales_proposals on private.eva_sales_proposals;
create trigger eva_vender_sale_audit_sales_proposals
  after insert or update of status on private.eva_sales_proposals
  for each row execute function private.eva_vender_sale_audit_trigger('eva_sales_proposals');

drop trigger if exists eva_vender_sale_audit_product_proposals on private.eva_product_proposals;
create trigger eva_vender_sale_audit_product_proposals
  after insert or update of status on private.eva_product_proposals
  for each row execute function private.eva_vender_sale_audit_trigger('eva_product_proposals');

drop trigger if exists eva_vender_sale_audit_manual_sales on public.crm_manual_sales;
create trigger eva_vender_sale_audit_manual_sales
  after insert on public.crm_manual_sales
  for each row execute function private.eva_vender_sale_audit_trigger('crm_manual_sales');

-- ── 7. Fluxo "Auditoria de venda" (Fluxos da Eva, inativo, ligado ao agente J) ───────────
-- Mesmo modelo de public.eva_flows / eva_flow_versions (kind CUSTOM, status RASCUNHO: o motor só
-- roda fluxo PUBLICADO e com a flag eva.fluxos_execucao). O gatilho real da auditoria é o do
-- banco (seção 6); o fluxo documenta o caminho e leva o agente J. Banco sem a empresa, sem o
-- agente ou com grafo recusado pelo validador: só avisa.
do $$
declare
  v_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_agent uuid;
  v_graph jsonb;
  v_flow uuid;
begin
  select agent.id into v_agent from public.agents agent
   where agent.empresa_id = v_empresa and agent.restrictions = 'VENDER_ONBOARDING_AGENT'
   order by agent.created_at limit 1;
  if v_agent is null then
    raise notice 'eva_vender_agente_onboarding: sem agente J na MobiMedical, fluxo não criado';
    return;
  end if;
  if exists (select 1 from public.eva_flows f
      where f.empresa_id = v_empresa and f.name = 'Auditoria de venda') then
    return;
  end if;
  v_graph := jsonb_build_object(
    'nodes', jsonb_build_array(
      jsonb_build_object('id', 'inicio', 'type', 'gatilho', 'label', 'Venda fora do WhatsApp da Eva',
        'position', jsonb_build_object('x', 0, 'y', 0),
        'config', jsonb_build_object('event', 'manual', 'params', '{}'::jsonb)),
      jsonb_build_object('id', 'auditoria', 'type', 'agente', 'label', 'Auditoria de venda e onboarding',
        'position', jsonb_build_object('x', 0, 'y', 160),
        'config', jsonb_build_object('agent_id', v_agent::text,
          'objetivo', 'Confirmar a compra com o cliente e conduzir o onboarding.')),
      jsonb_build_object('id', 'fim', 'type', 'fim', 'label', 'Fim',
        'position', jsonb_build_object('x', 0, 'y', 320),
        'config', jsonb_build_object('resultado', 'concluido'))),
    'edges', jsonb_build_array(
      jsonb_build_object('id', 'e-inicio-auditoria', 'source', 'inicio', 'target', 'auditoria'),
      jsonb_build_object('id', 'e-auditoria-fim', 'source', 'auditoria', 'target', 'fim')));
  if jsonb_array_length(private.eva_flow_graph_errors(v_graph, false)) > 0 then
    raise notice 'eva_vender_agente_onboarding: grafo recusado pelo validador, fluxo não criado';
    return;
  end if;
  insert into public.eva_flows (empresa_id, product_key, name, kind, status)
  values (v_empresa, 'MOBIMEDICAL', 'Auditoria de venda', 'CUSTOM', 'RASCUNHO')
  returning id into v_flow;
  insert into public.eva_flow_versions (flow_id, empresa_id, version, graph, note)
  values (v_flow, v_empresa, 1, v_graph, 'Versão inicial (frente J, atrás de eva.vender_agente_onboarding)');
end;
$$;


-- ── 8. Resposta do cliente: mesma regra de detectReplyBranch (onboarding-script.ts) ─────────
-- Normaliza (minúsculas, sem acento, só a-z 0-9 e espaço) e testa na mesma ordem: saúde, opt-out,
-- pessoa, não reconheço, mudança de plano, multa, negação, preço, confirmação. \y = \b do JS.
create or replace function private.eva_vender_audit_reply_branch(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  with n as (
    select btrim(regexp_replace(regexp_replace(
      translate(lower(coalesce(p_text, '')),
        'áàâãäéèêëíìîïóòôõöúùûüçñ', 'aaaaaeeeeiiiiooooouuuucn'),
      '[^a-z0-9 ]+', ' ', 'g'), '\s+', ' ', 'g')) as t)
  select case
    when t = '' then 'unclear'
    when t ~ '\y(dor no peito|falta de ar|nao consigo respirar|desmai\w*|sangr\w*|convuls\w*|me matar|suicid\w*|tirar minha vida|muito prostrad\w*|infarto|avc)\y'
      then 'health_emergency'
    when t ~ '^(sair|parar|pare|stop)$|\ynao quero (mais )?receber\y' then 'opt_out'
    when t ~ '\y(falar com (uma |um )?(pessoa|atendente|humano|vendedor\w*|consultor\w*)|quero (uma )?pessoa|atendente)\y'
      then 'human_requested'
    when t ~ '\y(nao reconhec\w*|nao fui eu|nao comprei|nao autorizei|nao contratei|nao pedi|desconhec\w*|golpe|fraude)\y'
      then 'not_recognized'
    when t ~ '\y(mudar|trocar|alterar) (o |de )?plano\y|\youtro plano\y|\yplano (errado|diferente)\y'
      then 'plan_change'
    when t ~ '\y(multa|fidelidade|cancelar depois|carencia|contrato)\y' then 'fine_question'
    when t ~ '^(nao|n|nao obrigad[oa]|nao confirmo)$|\y(nao confirmo|nao quero|desist\w*|quero cancelar)\y'
      then 'denied'
    when t ~ '\y(quanto|preco|valor|caro|mensalidade|taxa)\y' then 'price_question'
    when t ~ '^(sim|s|ss|confirmo|confirmado|isso|certo|correto|ok|pode|pode seguir|isso mesmo|fui eu|sim confirmo|sim fui eu)$|\y(confirmo|eu confirmo|fui eu sim)\y'
      then 'confirmed'
    else 'unclear' end
  from n;
$$;
revoke all on function private.eva_vender_audit_reply_branch(text)
  from public, anon, authenticated, service_role;
grant execute on function private.eva_vender_audit_reply_branch(text) to service_role;

-- Aplica a resposta do cliente: grava o desfecho. No SIM grava sale_audit.confirmed e devolve
-- repeatLink = true: o agente responde com o MESMO link da primeira mensagem, sem disparar outro
-- envio. O onboarding.started só vem quando o cliente aceita no link (gatilhos de aceite abaixo).
create or replace function private.eva_vender_audit_reply_apply(
  p_empresa_id uuid, p_lead_id uuid, p_text text
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_branch text := private.eva_vender_audit_reply_branch(p_text);
  v_event text;
  v_res jsonb;
begin
  v_event := case v_branch
    when 'confirmed' then 'sale_audit.confirmed'
    when 'denied' then 'sale_audit.denied'
    when 'not_recognized' then 'sale_audit.not_recognized'
    when 'plan_change' then 'sale_audit.plan_change_requested'
    when 'opt_out' then 'sale_audit.opted_out'
    when 'health_emergency' then 'sale_audit.health_alert'
    when 'human_requested' then 'sale_audit.handoff_requested'
    when 'price_question' then 'sale_audit.question_answered'
    when 'fine_question' then 'sale_audit.question_answered'
    else 'sale_audit.clarification_asked' end;
  v_res := private.eva_vender_onboarding_event_record(p_empresa_id, p_lead_id, v_event,
    jsonb_build_object('source', 'reply', 'branch', v_branch));
  return jsonb_build_object('branch', v_branch, 'event', v_event, 'result', v_res,
    'repeatLink', v_branch = 'confirmed' and v_res ->> 'status' in ('recorded', 'duplicate'));
end;
$$;
revoke all on function private.eva_vender_audit_reply_apply(uuid, uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function private.eva_vender_audit_reply_apply(uuid, uuid, text) to service_role;

create or replace function public.eva_vender_audit_reply_apply(
  p_empresa_id uuid, p_lead_id uuid, p_text text
)
returns jsonb
language sql
volatile
security invoker
set search_path = ''
as $$
  select private.eva_vender_audit_reply_apply(p_empresa_id, p_lead_id, p_text);
$$;
revoke all on function public.eva_vender_audit_reply_apply(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.eva_vender_audit_reply_apply(uuid, uuid, text) to service_role;

-- ── 9. Opt-out de lead em auditoria (CANCELAR/SAIR pelo filtro de sempre, sem mexer na Edge) ─
-- O filtro grava supressão/preferência; estes gatilhos só registram sale_audit.opted_out quando o
-- lead tem uma auditoria enviada (sem auditoria o registro recusa com 55000 e nada acontece).
create or replace function private.eva_vender_optout_trigger()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_row jsonb := to_jsonb(new);
begin
  if tg_table_name = 'crm_contact_suppressions' then
    if not coalesce((v_row ->> 'active')::boolean, false)
       or v_row ->> 'channel' not in ('whatsapp', 'all') then
      return new;
    end if;
  elsif v_row ->> 'preference' is distinct from 'opted_out' or v_row ->> 'channel' <> 'whatsapp' then
    return new;
  end if;
  begin
    perform private.eva_vender_onboarding_event_record(
      (v_row ->> 'empresa_id')::uuid, (v_row ->> 'lead_id')::uuid, 'sale_audit.opted_out',
      jsonb_build_object('source', tg_table_name));
  exception
    when sqlstate '55000' then null;
    when others then
      raise warning 'eva_vender_optout: falha ao registrar opt-out: %', sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function private.eva_vender_optout_trigger() from public, anon, authenticated, service_role;

drop trigger if exists eva_vender_optout_suppressions on public.crm_contact_suppressions;
create trigger eva_vender_optout_suppressions
  after insert on public.crm_contact_suppressions
  for each row execute function private.eva_vender_optout_trigger();

drop trigger if exists eva_vender_optout_preferences on public.crm_contact_preferences;
create trigger eva_vender_optout_preferences
  after insert or update of preference on public.crm_contact_preferences
  for each row execute function private.eva_vender_optout_trigger();

-- ── 10. Aceite no link: confirma a venda (se ainda não) e começa o onboarding ───────────────
-- O aceite de sempre (proposta do vendedor: ACCEPTED/CONFIRMED; proposta de produto: ACCEPTED) vira
-- sale_audit.confirmed (idempotente) e onboarding.started para o lead que tem auditoria enviada.
create or replace function private.eva_vender_onboarding_on_accept(p_empresa_id uuid, p_lead_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_started jsonb;
begin
  perform private.eva_vender_onboarding_event_record(p_empresa_id, p_lead_id, 'sale_audit.confirmed',
    jsonb_build_object('source', 'accept'));
  v_started := private.eva_vender_onboarding_event_record(p_empresa_id, p_lead_id, 'onboarding.started',
    jsonb_build_object('source', 'accept'));
  return v_started;
end;
$$;
revoke all on function private.eva_vender_onboarding_on_accept(uuid, uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_vender_accept_trigger()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_row jsonb := to_jsonb(new);
  v_lead uuid := coalesce(nullif(v_row ->> 'lead_id', ''), nullif(v_row ->> 'source_lead_id', ''))::uuid;
begin
  if v_lead is null or v_row ->> 'status' not in ('ACCEPTED', 'CONFIRMED')
     or to_jsonb(old) ->> 'status' in ('ACCEPTED', 'CONFIRMED') then
    return new;
  end if;
  begin
    perform private.eva_vender_onboarding_on_accept((v_row ->> 'empresa_id')::uuid, v_lead);
  exception
    when sqlstate '55000' then null;
    when others then
      raise warning 'eva_vender_accept: falha ao registrar o aceite: %', sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function private.eva_vender_accept_trigger() from public, anon, authenticated, service_role;

drop trigger if exists eva_vender_accept_sales_proposals on private.eva_sales_proposals;
create trigger eva_vender_accept_sales_proposals
  after update of status on private.eva_sales_proposals
  for each row execute function private.eva_vender_accept_trigger();

drop trigger if exists eva_vender_accept_product_proposals on private.eva_product_proposals;
create trigger eva_vender_accept_product_proposals
  after update of status on private.eva_product_proposals
  for each row execute function private.eva_vender_accept_trigger();

-- ── 11. Mensagem do cliente numa conversa em auditoria: classifica e registra (sem Edge) ─────
-- AFTER INSERT em public.messages, só role = 'user' (cláusula WHEN: o resto nem entra na função).
-- Saída rápida em ordem: (1) flag eva.vender_agente_onboarding ligada para a empresa da conversa;
-- (2) auditoria enviada e ainda aberta (sem negação, não reconheço, opt-out, handoff nem onboarding
-- concluído) para o lead da conversa ou do telefone; (3) só então classifica o texto pela mesma regra de
-- detectReplyBranch (private.eva_vender_audit_reply_branch) e chama eva_vender_audit_reply_apply. Só SIM,
-- não reconheço, negação e troca de plano são tratados; qualquer outro texto não faz nada (o agente J
-- responde normalmente, e o link já foi na 1ª mensagem).
-- SECURITY DEFINER (justificativa): lê a conversa, o lead e a auditoria (private, sem GRANT) e grava o
-- ledger; quem insere a mensagem (inbound, service_role) não tem acesso a isso. search_path vazio, sem
-- EXECUTE para nenhum papel; falha vira WARNING e nunca derruba a gravação da mensagem.
create or replace function private.eva_vender_audit_message_trigger()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_conv public.conversations;
  v_lead uuid;
  v_branch text;
begin
  select * into v_conv from public.conversations c where c.id = new.conversation_id;
  if not found or v_conv.empresa_id is null
     or not private.eva_chips_flag(v_conv.empresa_id, 'eva.vender_agente_onboarding') then
    return new;
  end if;
  select a.lead_id into v_lead
    from private.eva_sale_audits a
    join public.crm_leads l on l.id = a.lead_id and l.empresa_id = a.empresa_id
   where a.empresa_id = v_conv.empresa_id and a.status = 'reserved'
     and (l.conversation_id = v_conv.id
          or (nullif(regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g'), '')
              = nullif(regexp_replace(coalesce(v_conv.contact_number, ''), '\D', '', 'g'), '')))
     and not exists (
       select 1 from public.eva_event_ledger e
        where e.empresa_id = a.empresa_id and e.aggregate_id = a.id
          and e.event_type in ('sale_audit.denied', 'sale_audit.not_recognized', 'sale_audit.opted_out',
                               'sale_audit.handoff_requested', 'sale_audit.health_alert',
                               'onboarding.completed'))
   order by a.created_at desc
   limit 1;
  if v_lead is null then
    return new;
  end if;
  v_branch := private.eva_vender_audit_reply_branch(new.content);
  if v_branch not in ('confirmed', 'not_recognized', 'denied', 'plan_change') then
    return new;
  end if;
  begin
    perform private.eva_vender_audit_reply_apply(v_conv.empresa_id, v_lead, new.content);
  exception when others then
    raise warning 'eva_vender_audit_message: falha ao registrar a resposta: %', sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function private.eva_vender_audit_message_trigger()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_vender_audit_message on public.messages;
create trigger eva_vender_audit_message
  after insert on public.messages
  for each row when (new.role = 'user' and new.content is not null)
  execute function private.eva_vender_audit_message_trigger();

notify pgrst, 'reload schema';
commit;
