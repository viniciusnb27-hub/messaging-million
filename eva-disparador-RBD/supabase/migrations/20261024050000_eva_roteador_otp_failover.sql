-- eva_roteador_otp_failover_20261024: correções da revisão do roteador de chips
-- (20261023130300) antes de ligar a flag 'eva.chips_roteador' na produção.
--
-- Achados da revisão (com a flag ligada):
--   1. O OTP do portal que a produção usa (login e cadastro nativos, aviso de CPF em uso e PIN)
--      escolhe a rota exigindo que o chip da rota seja o chip configurado
--      (cfg.metadata->>'patientRegistrationDeviceId' = r.device_id::text). Quando o roteador
--      troca o chip do OTP porque o configurado caiu, essas funções não acham rota e o OTP não
--      sai. Só o cadastro antigo (eva_patient_self_registration_*, sem uso desde 05/10) trocava.
--   2. Com o grupo de chips ligado, a rota do OTP só usava chip dentro da cota de OTP (20% do
--      limite diário). Com um chip só, o OTP parava no 41º código do dia (ou à noite, depois
--      que a reserva passa para respostas): a rota ficava vazia.
--   3. A mensagem de continuidade padrão diz "MobiMedical" para qualquer empresa.
--   4. Chip sem etapa registrada conta como 'ativo'. O chip novo do plano de chips (Salvy +
--      uazapi) fica atribuído à empresa e conectado durante o aquecimento (Automind), então
--      receberia OTP, respostas trocadas e mensagens do roteador antes de aquecer.
--
-- Correções:
--   1. private.eva_chip_router_otp_route_pinned substitui essa comparação nas cinco funções do
--      fluxo nativo. Flag desligada: a mesma comparação de texto de antes. Flag ligada: o chip
--      da rota tem de ser o chip que o roteador escolheu para o OTP da empresa configurada.
--      A reserva de verificação depois de entrega incerta (pre_separate_principal) aceita o
--      chip que mandou o código enquanto ele for do mesmo grupo.
--   2. private.eva_chip_router_otp_device nunca devolve vazio: (a) chip do grupo dentro da
--      cota de OTP, o configurado primeiro; (b) se a cota acabou em todos, chip saudável do
--      grupo (conectado, sem circuito aberto, em rampa ou ativo), o configurado primeiro;
--      (c) sem nenhum, o configurado, como com a flag desligada. A cota continua valendo para
--      respostas e disparo; o OTP só passa da reserva quando não há outro jeito.
--   3. Sem mensagem configurada, a continuidade usa o nome da empresa.
--   4. private.eva_chip_pool_effective_stage: sem etapa registrada pelo dono, chip com execução
--      do plano de chips ainda não concluída (instance_created, pairing, connected, warming) ou
--      inscrito no Automind (enrolling, enrolled, removing) conta como 'aquecimento' (cota
--      zero, fora do roteador). A etapa registrada pelo dono sempre vale. Sem nenhum dos dois,
--      'ativo' como antes (o chip01 de hoje não tem nenhum).
--
-- Com a flag desligada nada muda. As funções do fluxo nativo são alteradas a partir da
-- definição do banco (pg_get_functiondef), trocando só a comparação do chip; se o trecho
-- esperado não existir, a migration para com erro. Não toca provedor, segredo nem Edge Function.

begin;

create or replace function pg_temp.eva_chips_patch(
  p_function regprocedure, p_pattern text, p_replacement text, p_expected integer)
returns void
language plpgsql
as $$
declare
  v_definition text := pg_get_functiondef(p_function);
  v_count integer := regexp_count(v_definition, p_pattern);
begin
  if v_count <> p_expected then
    raise exception 'eva_roteador_otp_failover: % expected % match(es) of %, found %',
      p_function, p_expected, p_pattern, v_count;
  end if;
  execute regexp_replace(v_definition, p_pattern, p_replacement, 'g');
end;
$$;

-- ── 0. Chip aquecendo não trabalha no grupo ──────────────────────────────────────────────
create or replace function private.eva_chip_pool_effective_stage(p_device_id uuid, p_empresa_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select m.stage from private.eva_chip_pool_members m
      where m.device_id = p_device_id and m.empresa_id = p_empresa_id),
    case when exists (
           select 1 from private.eva_chip_pipeline_runs run
            where run.device_id = p_device_id
              and run.status in ('instance_created', 'pairing', 'connected', 'warming'))
         or exists (
           select 1 from private.eva_automind_enrollments enrollment
            where enrollment.device_id = p_device_id
              and enrollment.status in ('enrolling', 'enrolled', 'removing'))
      then 'aquecimento'
      else 'ativo' end);
$$;
revoke all on function private.eva_chip_pool_effective_stage(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_pool_effective_stage(uuid, uuid) to service_role;

select pg_temp.eva_chips_patch(
  'private.eva_chip_pool_capacity(uuid,timestamp with time zone)'::regprocedure,
  'v_stage\s*:=\s*coalesce\(v_member\.stage,\s*''ativo''\);',
  'v_stage := private.eva_chip_pool_effective_stage(p_device_id, v_empresa_id);', 1);

create or replace function private.eva_chip_router_device_ok(p_empresa_id uuid, p_device_id uuid, p_kind text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.devices d
      join public.device_empresa_assignments a
        on a.device_id = d.id and a.empresa_id = p_empresa_id and a.released_at is null
     where d.id = p_device_id
       and d.status = 'connected'
       and (d.circuit_open_until is null or d.circuit_open_until <= now())
       and private.eva_chip_pool_effective_stage(d.id, p_empresa_id) in ('rampa', 'ativo')
       and private.eva_chip_pool_allows(d.id, p_kind));
$$;
revoke all on function private.eva_chip_router_device_ok(uuid, uuid, text) from public, anon, authenticated;
grant execute on function private.eva_chip_router_device_ok(uuid, uuid, text) to service_role;

create or replace function private.eva_chip_router_candidates(
  p_empresa_id uuid, p_kind text, p_preferred uuid default null, p_exclude uuid default null,
  p_provider text default null)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select d.id
    from public.devices d
    join public.device_empresa_assignments a
      on a.device_id = d.id and a.empresa_id = p_empresa_id and a.released_at is null
   where (p_exclude is null or d.id <> p_exclude)
     and (p_provider is null or d.provider = p_provider)
     and private.eva_chip_router_device_ok(p_empresa_id, d.id, p_kind)
   order by (d.id = p_preferred) desc nulls last,
            coalesce(d.failure_streak, 0),
            (private.eva_chip_pool_effective_stage(d.id, p_empresa_id) = 'ativo') desc,
            d.health_score desc nulls last,
            d.id;
$$;
revoke all on function private.eva_chip_router_candidates(uuid, text, uuid, uuid, text) from public, anon, authenticated;
grant execute on function private.eva_chip_router_candidates(uuid, text, uuid, uuid, text) to service_role;

-- ── 1. OTP nunca fica sem chip ───────────────────────────────────────────────────────────
create or replace function private.eva_chip_router_otp_device(p_empresa_id uuid, p_configured uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_device uuid;
begin
  if p_empresa_id is null or not private.eva_chips_flag(p_empresa_id, 'eva.chips_roteador') then
    return p_configured;
  end if;
  -- (a) Dentro da cota de OTP do grupo; o chip configurado primeiro.
  select candidate into v_device
    from private.eva_chip_router_candidates(p_empresa_id, 'otp', p_configured, null, 'uazapi') candidate
   limit 1;
  if v_device is not null then
    return v_device;
  end if;
  -- (b) Cota de OTP esgotada em todos: o código sai mesmo assim por um chip saudável.
  select d.id into v_device
    from public.devices d
    join public.device_empresa_assignments a
      on a.device_id = d.id and a.empresa_id = p_empresa_id and a.released_at is null
   where d.provider = 'uazapi'
     and d.status = 'connected'
     and (d.circuit_open_until is null or d.circuit_open_until <= now())
     and private.eva_chip_pool_effective_stage(d.id, p_empresa_id) in ('rampa', 'ativo')
   order by (d.id = p_configured) desc nulls last,
            coalesce(d.failure_streak, 0),
            (private.eva_chip_pool_effective_stage(d.id, p_empresa_id) = 'ativo') desc,
            d.health_score desc nulls last,
            d.id
   limit 1;
  -- (c) Nenhum chip saudável: o configurado, exatamente como com a flag desligada.
  return coalesce(v_device, p_configured);
end;
$$;
revoke all on function private.eva_chip_router_otp_device(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_router_otp_device(uuid, uuid) to service_role;

-- ── 2. Fluxo nativo do portal segue o chip escolhido pelo roteador ───────────────────────
create or replace function private.eva_chip_router_otp_route_pinned(
  p_empresa_id uuid, p_configured text, p_device_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_empresa_id is null or not private.eva_chips_flag(p_empresa_id, 'eva.chips_roteador') then
    return coalesce(p_configured = p_device_id::text, false);
  end if;
  if p_device_id is null or p_configured is null
     or p_configured !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return false;
  end if;
  return p_device_id = private.eva_chip_router_otp_device(p_empresa_id, p_configured::uuid);
end;
$$;
revoke all on function private.eva_chip_router_otp_route_pinned(uuid, text, uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_router_otp_route_pinned(uuid, text, uuid) to service_role;

do $$
declare
  v_target record;
begin
  for v_target in
    select * from (values
      ('private.eva_patient_auth_command_pre_registration(text,jsonb)'::regprocedure, 1),
      ('private.eva_patient_auth_command_pre_verified_identity(text,jsonb)'::regprocedure, 4),
      ('private.eva_patient_auth_command_pre_ambiguous_delivery(text,jsonb)'::regprocedure, 2),
      ('private.eva_patient_auth_command_pre_account_pin(text,jsonb)'::regprocedure, 2),
      ('private.eva_patient_auth_command_pre_cpf_in_use(text,jsonb)'::regprocedure, 1)
    ) as target(fn, expected)
  loop
    perform pg_temp.eva_chips_patch(v_target.fn,
      '(cfg|c)\.metadata->>''patientRegistrationDeviceId''\s*=\s*(r|route)\.device_id::text',
      'private.eva_chip_router_otp_route_pinned(\1.empresa_id,\1.metadata->>''patientRegistrationDeviceId'',\2.device_id)',
      v_target.expected);
  end loop;
end $$;

-- Verificação depois de entrega incerta: o chip que mandou o código pode não ser mais o da
-- rota; vale enquanto for do mesmo grupo da empresa (flag desligada: o mesmo chip).
select pg_temp.eva_chips_patch(
  'private.eva_patient_auth_command_pre_separate_principal(text,jsonb)'::regprocedure,
  'and\s+r\.device_id\s*=\s*c\.device_id',
  'and private.eva_chip_router_same_pool(n.empresa_id, r.device_id, c.device_id)', 1);

drop function pg_temp.eva_chips_patch(regprocedure, text, text, integer);

-- ── 3. Continuidade com o nome da empresa ────────────────────────────────────────────────
alter table private.eva_chip_router_settings
  alter column continuity_message drop default,
  alter column continuity_message drop not null;

create or replace function private.eva_chip_router_continuity_message(p_empresa_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select nullif(btrim(s.continuity_message), '')
       from private.eva_chip_router_settings s where s.empresa_id = p_empresa_id),
    'Oi, aqui é a Eva'
      || coalesce(' da ' || nullif(btrim((select e.name from public.crm_empresas e where e.id = p_empresa_id)), ''), '')
      || ', continuando seu atendimento por este número.');
$$;
revoke all on function private.eva_chip_router_continuity_message(uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_router_continuity_message(uuid) to service_role;

commit;
