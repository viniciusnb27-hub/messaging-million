-- Degustação MobiMedical (dono, 2026-10-26): teste grátis ao lado da cortesia.
--
-- * Padrão por produto, definido pela Diretoria (C-Level): 1 consulta grátis
--   (CONSULTA) ou 7 dias de acesso (DIAS). Sem configuração vale CONSULTA/1.
-- * Concedida pela venda (SPIN pelo service role, vendedor do lead, revenda ou
--   Diretoria), sempre com quem concedeu. Uma por cliente, uma por telefone e
--   uma por CPF no produto, para sempre: repetir é replay, outro cliente com o
--   mesmo telefone/CPF é DENIED. Quem já paga, deve, tem contrato vivo, já teve
--   plano, cortesia ou o trial 207 antigo não recebe.
-- * O prazo conta da ativação do portal (vínculo ACTIVE em eva_client_auth_links):
--   CONCEDIDA espera; na ativação vira ATIVA, com fim à meia-noite (SP) depois
--   de N dias contando o dia de hoje. CONSULTA também tem validade
--   (consulta_valid_days, padrão 30) para a LSX ter data de cobertura.
-- * Enquanto ATIVA, o estado financeiro é PAGANTE como LSX Individual (203),
--   billingMode TRIAL, lsxTag TRIAL (tag "Degustação" na LSX), plano
--   "Degustação: 1 consulta grátis" ou "Degustação até DD/MM". Nenhum contrato,
--   parcela, recebível ou cobrança Asaas é criado. O pronto atendimento abre
--   pelo caminho pago existente (direito PA da degustação).
-- * Consulta usada = recibo terminal FINISHED depois da ativação. Usada a
--   consulta ou passada a data, o estado é CANCELADO com billingMode TRIAL: a
--   conciliação LSX (agora aceita TRIAL) inativa o paciente e o portal oferece
--   os planos. O agendador (eva_clinic_degustacao_tick) grava o fim, expira o
--   direito e emite trial.ended para o CRM (nextAction OFFER_PLAN).
-- * Status do cliente: private.eva_clinic_trial_active(p_empresa) é o que a
--   função única public.eva_client_status (frente Cortesia, contrato da
--   coordenação) lê para DEGUSTACAO. Mesmo nome e retorno do contrato; create or
--   replace troca um eventual stub.
-- * Flag eva.clinic_trial (nome do contrato integrado, seção 8), OFF. Ela bloqueia concessão e configuração;
--   como na cortesia (20261025220000), desligar não inativa ninguém.
--
-- Tabelas privadas com RLS e policy deny-all, sem GRANT; RPCs SECURITY DEFINER
-- com search_path vazio e GRANT restrito. Nenhuma chamada a provedor, segredo ou
-- cobrança aqui.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_trial',false)
on conflict(flag_key) do nothing;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.clinic_degustacao.change','PATIENT','CLINIC_DEGUSTACAO','CUSTOM','org.manage','HIGH',false,false)
on conflict(command_type) do nothing;

create table private.eva_clinic_degustacao_settings (
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  kind text not null default 'CONSULTA' check (kind in ('CONSULTA','DIAS')),
  consultations integer not null default 1 check (consultations between 1 and 3),
  days integer not null default 7 check (days between 1 and 30),
  consulta_valid_days integer not null default 30 check (consulta_valid_days between 1 and 90),
  updated_by_user_id uuid references auth.users(id),
  command_id uuid not null references public.eva_commands(id),
  updated_at timestamptz not null default now(),
  primary key (empresa_id,product_id)
);
alter table private.eva_clinic_degustacao_settings enable row level security;
create policy eva_clinic_degustacao_settings_no_direct_access on private.eva_clinic_degustacao_settings
  for all using (false) with check (false);
revoke all on private.eva_clinic_degustacao_settings from public,anon,authenticated,service_role;

create table private.eva_clinic_degustacoes (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  client_id uuid not null references public.crm_leads(id) on delete restrict,
  status text not null default 'CONCEDIDA' check (status in ('CONCEDIDA','ATIVA','ENCERRADA','CANCELADA')),
  kind text not null check (kind in ('CONSULTA','DIAS')),
  consultations_granted integer not null check (consultations_granted between 1 and 3),
  days_granted integer not null check (days_granted between 1 and 90),
  consultations_used integer not null default 0 check (consultations_used>=0),
  phone_sha256 text not null check (phone_sha256 ~ '^[0-9a-f]{64}$'),
  cpf_sha256 text check (cpf_sha256 ~ '^[0-9a-f]{64}$'),
  granted_via text not null check (granted_via in ('SPIN','VENDEDOR','REVENDA','DIRETORIA')),
  granted_by_user_id uuid references auth.users(id),
  granted_by_ref text not null check (length(btrim(granted_by_ref)) between 3 and 120),
  reason text not null check (length(btrim(reason)) between 3 and 500),
  grant_command_id uuid not null references public.eva_commands(id),
  portal_activated_at timestamptz,
  ends_at timestamptz,
  closed_at timestamptz,
  close_reason text check (close_reason is null or length(btrim(close_reason)) between 3 and 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status in ('CONCEDIDA','ATIVA'))=(closed_at is null)),
  check (status<>'ATIVA' or (portal_activated_at is not null and ends_at is not null and cpf_sha256 is not null)),
  check (ends_at is null or (portal_activated_at is not null and ends_at>portal_activated_at))
);
create unique index eva_clinic_degustacoes_client_uq on private.eva_clinic_degustacoes(empresa_id,product_id,client_id);
create unique index eva_clinic_degustacoes_phone_uq on private.eva_clinic_degustacoes(empresa_id,product_id,phone_sha256);
create unique index eva_clinic_degustacoes_cpf_uq on private.eva_clinic_degustacoes(empresa_id,product_id,cpf_sha256)
  where cpf_sha256 is not null;
create index eva_clinic_degustacoes_open_idx on private.eva_clinic_degustacoes(status,ends_at) where status in ('CONCEDIDA','ATIVA');
alter table private.eva_clinic_degustacoes enable row level security;
create policy eva_clinic_degustacoes_no_direct_access on private.eva_clinic_degustacoes
  for all using (false) with check (false);
revoke all on private.eva_clinic_degustacoes from public,anon,authenticated,service_role;

create table private.eva_clinic_degustacao_ledger (
  id uuid primary key default gen_random_uuid(),
  degustacao_id uuid not null references private.eva_clinic_degustacoes(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  client_id uuid not null references public.crm_leads(id) on delete restrict,
  action text not null check (action in ('GRANT','ACTIVATE','CONSULTATION_USED','END','CANCEL')),
  status_before text,
  status_after text not null,
  reason text not null,
  actor_user_id uuid references auth.users(id),
  command_id uuid not null references public.eva_commands(id),
  occurred_at timestamptz not null default clock_timestamp()
);
create index eva_clinic_degustacao_ledger_idx on private.eva_clinic_degustacao_ledger(degustacao_id,occurred_at);
alter table private.eva_clinic_degustacao_ledger enable row level security;
create policy eva_clinic_degustacao_ledger_no_direct_access on private.eva_clinic_degustacao_ledger
  for all using (false) with check (false);
revoke all on private.eva_clinic_degustacao_ledger from public,anon,authenticated,service_role;

create index if not exists eva_clinic_terminal_receipts_client_idx
  on private.eva_clinic_consultation_terminal_receipts(empresa_id,product_id,client_id);
create unique index eva_clinic_entitlements_clinic_degustacao_uq
  on public.eva_clinic_entitlements(empresa_id,source_ref) where source_ref like 'clinic-degustacao:%';

-- Fatos da concessão nunca mudam; encerrada fica encerrada; nada é apagado.
create function private.eva_clinic_degustacoes_guard()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if tg_op<>'UPDATE'
    or (new.id,new.empresa_id,new.product_id,new.client_id,new.kind,new.consultations_granted,new.days_granted,new.phone_sha256,
        new.granted_via,new.granted_by_user_id,new.granted_by_ref,new.reason,new.grant_command_id,new.created_at)
      is distinct from (old.id,old.empresa_id,old.product_id,old.client_id,old.kind,old.consultations_granted,old.days_granted,old.phone_sha256,
        old.granted_via,old.granted_by_user_id,old.granted_by_ref,old.reason,old.grant_command_id,old.created_at)
    or (old.cpf_sha256 is not null and new.cpf_sha256 is distinct from old.cpf_sha256)
    or (old.portal_activated_at is not null and new.portal_activated_at is distinct from old.portal_activated_at)
    or old.status in ('ENCERRADA','CANCELADA') then
    raise exception 'clinic_degustacao_record_immutable' using errcode='42501';
  end if;
  new.updated_at:=now();
  return new;
end; $$;
revoke all on function private.eva_clinic_degustacoes_guard() from public,anon,authenticated,service_role;
create trigger eva_clinic_degustacoes_guard before update or delete on private.eva_clinic_degustacoes
  for each row execute function private.eva_clinic_degustacoes_guard();

create function private.eva_clinic_degustacao_append_only()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
  raise exception 'clinic_degustacao_record_immutable' using errcode='42501';
end; $$;
revoke all on function private.eva_clinic_degustacao_append_only() from public,anon,authenticated,service_role;
create trigger eva_clinic_degustacao_ledger_immutable before update or delete on private.eva_clinic_degustacao_ledger
  for each row execute function private.eva_clinic_degustacao_append_only();
create trigger eva_clinic_degustacao_ledger_no_truncate before truncate on private.eva_clinic_degustacao_ledger
  for each statement execute function private.eva_clinic_degustacao_append_only();
create trigger eva_clinic_degustacoes_no_truncate before truncate on private.eva_clinic_degustacoes
  for each statement execute function private.eva_clinic_degustacao_append_only();

-- Telefone brasileiro em dígitos sem o 55 (10 ou 11 dígitos), senão null.
create function private.eva_clinic_degustacao_phone_digits(p_phone text)
returns text language sql immutable set search_path='' as $$
  select case when length(d) in (10,11) then d end from (
    select case when length(x) in (12,13) and left(x,2)='55' then substr(x,3) else x end d
    from (select regexp_replace(coalesce(p_phone,''),'[^0-9]','','g') x) a) b;
$$;
revoke all on function private.eva_clinic_degustacao_phone_digits(text) from public,anon,authenticated,service_role;

-- CPF do cliente: identidade do portal vinculada, senão o cliente financeiro.
create function private.eva_clinic_degustacao_cpf(p_empresa uuid,p_client uuid,p_portal_only boolean default false)
returns text language sql stable security definer set search_path='' as $$
  select coalesce(
    (select ip.cpf_digits from public.eva_client_auth_links al
      join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
      where al.empresa_id=p_empresa and al.client_id=p_client and al.status='ACTIVE'
        and private.eva_clinic_valid_cpf(ip.cpf_digits)
      order by al.created_at desc limit 1),
    (select regexp_replace(f.document,'[^0-9]','','g') from public.eva_finance_customers f
      where not p_portal_only and f.empresa_id=p_empresa and f.source_lead_id=p_client and f.person_kind='person'
        and private.eva_clinic_valid_cpf(regexp_replace(coalesce(f.document,''),'[^0-9]','','g'))
      order by f.created_at desc limit 1));
$$;
revoke all on function private.eva_clinic_degustacao_cpf(uuid,uuid,boolean) from public,anon,authenticated,service_role;

create function private.eva_clinic_degustacao_sha(p_value text)
returns text language sql immutable set search_path='' as $$
  select case when p_value is null then null else encode(extensions.digest(p_value,'sha256'),'hex') end;
$$;
revoke all on function private.eva_clinic_degustacao_sha(text) from public,anon,authenticated,service_role;

create function private.eva_clinic_degustacao_reason(p_reason text)
returns void language plpgsql immutable set search_path='' as $$
begin
  if length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
    raise exception 'clinic_degustacao_reason_required' using errcode='22023';
  end if;
end; $$;
revoke all on function private.eva_clinic_degustacao_reason(text) from public,anon,authenticated,service_role;

-- O produto MobiMedical da empresa (um só), ou erro.
create function private.eva_clinic_degustacao_product(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
declare v_count integer; v_product uuid;
begin
  select count(*),(array_agg(cfg.product_id))[1] into v_count,v_product from public.eva_clinic_product_config cfg
    join public.eva_products p on p.id=cfg.product_id and p.code='MOBIMEDICAL'
    where cfg.empresa_id=p_empresa and cfg.provider_key='MOBIMEDICAL';
  if v_count<>1 then raise exception 'clinic_degustacao_scope_denied' using errcode='42501'; end if;
  return v_product;
end; $$;
revoke all on function private.eva_clinic_degustacao_product(uuid) from public,anon,authenticated,service_role;

-- Configuração em vigor (padrão: 1 consulta, validade de 30 dias).
create function private.eva_clinic_degustacao_config(p_empresa uuid,p_product uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(
    (select jsonb_build_object('kind',s.kind,'consultations',s.consultations,'days',s.days,
       'consultaValidDays',s.consulta_valid_days,'updatedAt',s.updated_at,'configured',true)
     from private.eva_clinic_degustacao_settings s where s.empresa_id=p_empresa and s.product_id=p_product),
    jsonb_build_object('kind','CONSULTA','consultations',1,'days',7,'consultaValidDays',30,'updatedAt',null,'configured',false));
$$;
revoke all on function private.eva_clinic_degustacao_config(uuid,uuid) from public,anon,authenticated,service_role;

-- Um comando auditado (e seu evento) por mudança.
create function private.eva_clinic_degustacao_command(p_empresa uuid,p_product uuid,p_aggregate uuid,p_action text,
  p_reason_code text,p_payload jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_command uuid:=gen_random_uuid(); v_receipt jsonb;
begin
  v_receipt:=p_payload||jsonb_build_object('action',p_action,'degustacaoId',p_aggregate,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
    required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
  values(v_command,p_empresa,p_product,'patient.clinic_degustacao.change','CLINIC_DEGUSTACAO',p_aggregate,
    'clinic-degustacao:'||p_action||':'||v_command::text,v_receipt,'EXECUTED','org.manage','HIGH',false,p_reason_code,auth.uid(),v_receipt);
  perform private.eva_emit_event_for_command(v_command,v_receipt);
  return v_command;
end; $$;
revoke all on function private.eva_clinic_degustacao_command(uuid,uuid,uuid,text,text,jsonb) from public,anon,authenticated,service_role;

-- Evento canônico (contrato da coordenação, item 3 e seção 8): aggregate_type
-- 'client', aggregate_id = crm_leads.id, sem dado pessoal.
create function private.eva_clinic_degustacao_event(d private.eva_clinic_degustacoes,p_type text,p_command uuid,p_actor text,p_payload jsonb)
returns void language sql security definer set search_path='' as $$
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(d.empresa_id,d.product_id,'client',d.client_id,p_type,'WORKFLOW_AUTOMATION',
    jsonb_build_object('empresa_id',d.empresa_id,'client_id',d.client_id,'actor',p_actor,'source','degustacao',
      'degustacao_id',d.id,'kind',d.kind)||coalesce(p_payload,'{}'::jsonb),p_command,auth.uid());
$$;
revoke all on function private.eva_clinic_degustacao_event(private.eva_clinic_degustacoes,text,uuid,text,jsonb) from public,anon,authenticated,service_role;

create function private.eva_clinic_degustacao_log(p_before private.eva_clinic_degustacoes,p_after private.eva_clinic_degustacoes,
  p_action text,p_reason text,p_command uuid)
returns void language sql security definer set search_path='' as $$
  insert into private.eva_clinic_degustacao_ledger(degustacao_id,empresa_id,client_id,action,status_before,status_after,reason,actor_user_id,command_id)
  values(p_after.id,p_after.empresa_id,p_after.client_id,p_action,p_before.status,p_after.status,btrim(p_reason),auth.uid(),p_command);
$$;
revoke all on function private.eva_clinic_degustacao_log(private.eva_clinic_degustacoes,private.eva_clinic_degustacoes,text,text,uuid) from public,anon,authenticated,service_role;

-- Consultas feitas desde a ativação: recibo terminal FINISHED (prova do médico).
create function private.eva_clinic_degustacao_used(d private.eva_clinic_degustacoes)
returns integer language sql stable security definer set search_path='' as $$
  select case when d.portal_activated_at is null then 0 else (
    select count(*)::integer from private.eva_clinic_consultation_terminal_receipts r
    where r.empresa_id=d.empresa_id and r.product_id=d.product_id and r.client_id=d.client_id
      and r.status='FINISHED' and r.ended_at>=d.portal_activated_at) end;
$$;
revoke all on function private.eva_clinic_degustacao_used(private.eva_clinic_degustacoes) from public,anon,authenticated,service_role;

-- Viva: ATIVA, dentro do prazo e (DIAS ou ainda há consulta).
create function private.eva_clinic_degustacao_live(d private.eva_clinic_degustacoes)
returns boolean language sql stable security definer set search_path='' as $$
  select coalesce(d.status='ATIVA' and d.ends_at>now()
    and (d.kind='DIAS' or private.eva_clinic_degustacao_used(d)<d.consultations_granted),false);
$$;
revoke all on function private.eva_clinic_degustacao_live(private.eva_clinic_degustacoes) from public,anon,authenticated,service_role;

create function private.eva_clinic_degustacao_label(d private.eva_clinic_degustacoes)
returns text language sql stable set search_path='' as $$
  select case when d.kind='CONSULTA' then 'Degustação: '||d.consultations_granted||
      case when d.consultations_granted=1 then ' consulta grátis' else ' consultas grátis' end
    else 'Degustação até '||to_char(((d.ends_at at time zone 'America/Sao_Paulo')-interval '1 microsecond')::date,'DD/MM') end;
$$;
revoke all on function private.eva_clinic_degustacao_label(private.eva_clinic_degustacoes) from public,anon,authenticated,service_role;

create function private.eva_clinic_degustacao_view(d private.eva_clinic_degustacoes)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('degustacaoId',d.id,'clientId',d.client_id,'status',d.status,
    'effectiveStatus',case when d.status='ATIVA' and not private.eva_clinic_degustacao_live(d) then 'ENCERRADA' else d.status end,
    'kind',d.kind,'consultations',d.consultations_granted,'days',d.days_granted,
    'consultationsUsed',private.eva_clinic_degustacao_used(d),'grantedVia',d.granted_via,'grantedByRef',d.granted_by_ref,
    'portalActivatedAt',d.portal_activated_at,'endsAt',d.ends_at,
    'lastDay',case when d.ends_at is not null then ((d.ends_at at time zone 'America/Sao_Paulo')-interval '1 microsecond')::date end,
    'label',case when d.ends_at is not null or d.kind='CONSULTA' then private.eva_clinic_degustacao_label(d) end,
    'reason',d.reason,'closedAt',d.closed_at,'closeReason',d.close_reason,'createdAt',d.created_at);
$$;
revoke all on function private.eva_clinic_degustacao_view(private.eva_clinic_degustacoes) from public,anon,authenticated,service_role;

-- Encerra (ENCERRADA ou CANCELADA): expira o direito PA, ledger, comando e trial.ended.
create function private.eva_clinic_degustacao_finish(d private.eva_clinic_degustacoes,p_status text,p_reason text,p_actor text)
returns private.eva_clinic_degustacoes language plpgsql security definer set search_path='' as $$
declare v_after private.eva_clinic_degustacoes; v_command uuid; v_used integer:=private.eva_clinic_degustacao_used(d);
begin
  v_command:=private.eva_clinic_degustacao_command(d.empresa_id,d.product_id,d.id,'end','WORKFLOW_AUTOMATION',
    jsonb_build_object('clientId',d.client_id,'statusAfter',p_status,'reason',p_reason));
  update private.eva_clinic_degustacoes set status=p_status,closed_at=now(),close_reason=p_reason,
    consultations_used=greatest(consultations_used,v_used)
    where id=d.id returning * into v_after;
  update public.eva_clinic_entitlements set status='EXPIRED',valid_until=greatest(valid_from,least(coalesce(valid_until,now()),now())),updated_at=now()
    where empresa_id=d.empresa_id and source_ref='clinic-degustacao:'||d.id::text and status='ACTIVE';
  perform private.eva_clinic_degustacao_log(d,v_after,case when p_status='CANCELADA' then 'CANCEL' else 'END' end,p_reason,v_command);
  -- Só quem chegou a ser ativado entra no fluxo de venda com oferta de plano.
  perform private.eva_clinic_degustacao_event(v_after,'trial.ended',v_command,p_actor,
    jsonb_build_object('end_reason',p_reason,'status',p_status,'consultations_used',v_used,
      'next_action',case when d.portal_activated_at is not null then 'OFFER_PLAN' end));
  return v_after;
end; $$;
revoke all on function private.eva_clinic_degustacao_finish(private.eva_clinic_degustacoes,text,text,text) from public,anon,authenticated,service_role;

-- Ativação do portal: o prazo começa agora. CPF já usado em outra degustação
-- (ou no trial 207 antigo de outro cliente) cancela esta, sem acesso.
create function private.eva_clinic_degustacao_activate(p_id uuid,p_actor text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d private.eva_clinic_degustacoes; v_after private.eva_clinic_degustacoes; v_cpf text; v_hash text;
  v_cfg_days integer; v_ends timestamptz; v_command uuid;
begin
  select * into d from private.eva_clinic_degustacoes where id=p_id for update;
  if d.id is null or d.status<>'CONCEDIDA' then return jsonb_build_object('outcome','NOOP'); end if;
  v_cpf:=private.eva_clinic_degustacao_cpf(d.empresa_id,d.client_id,true);
  if v_cpf is null then return jsonb_build_object('outcome','WAITING_PORTAL'); end if;
  v_hash:=private.eva_clinic_degustacao_sha(v_cpf);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao-cpf:'||v_hash,0));
  if (d.cpf_sha256 is not null and d.cpf_sha256<>v_hash)
    or exists(select 1 from private.eva_clinic_degustacoes o where o.empresa_id=d.empresa_id and o.product_id=d.product_id
      and o.cpf_sha256=v_hash and o.id<>d.id)
    or exists(select 1 from private.eva_clinic_trial_provisionings t where t.empresa_id=d.empresa_id and t.product_id=d.product_id
      and t.cpf_sha256=v_hash) then
    v_after:=private.eva_clinic_degustacao_finish(d,'CANCELADA','cpf_already_used',p_actor);
    return jsonb_build_object('outcome','CPF_ALREADY_USED','degustacaoId',d.id);
  end if;
  v_cfg_days:=case when d.kind='DIAS' then d.days_granted
    else (private.eva_clinic_degustacao_config(d.empresa_id,d.product_id)->>'consultaValidDays')::integer end;
  -- Meia-noite (SP) depois de N dias contando hoje: 7 dias ativados em 26/10 cobrem até 01/11.
  v_ends:=((((now() at time zone 'America/Sao_Paulo')::date+v_cfg_days)::timestamp) at time zone 'America/Sao_Paulo');
  v_command:=private.eva_clinic_degustacao_command(d.empresa_id,d.product_id,d.id,'activate','WORKFLOW_AUTOMATION',
    jsonb_build_object('clientId',d.client_id,'endsAt',v_ends));
  update private.eva_clinic_degustacoes set status='ATIVA',cpf_sha256=v_hash,portal_activated_at=now(),ends_at=v_ends
    where id=d.id returning * into v_after;
  insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,
    valid_from,valid_until,source_ref,metadata)
  values(d.empresa_id,d.product_id,d.client_id,'PA','ACTIVE',case when d.kind='CONSULTA' then d.consultations_granted end,
    v_after.portal_activated_at,v_ends,'clinic-degustacao:'||d.id::text,jsonb_build_object('degustacaoId',d.id,'kind',d.kind));
  perform private.eva_clinic_degustacao_log(d,v_after,'ACTIVATE','Ativação do portal do paciente',v_command);
  perform private.eva_clinic_degustacao_event(v_after,'trial.started',v_command,p_actor,
    jsonb_build_object('trial_until',v_ends,'consultations',case when d.kind='CONSULTA' then d.consultations_granted end));
  return jsonb_build_object('outcome','ACTIVATED','degustacaoId',d.id,'endsAt',v_ends);
end; $$;
revoke all on function private.eva_clinic_degustacao_activate(uuid,text) from public,anon,authenticated,service_role;

-- Vínculo do portal ACTIVE ativa a degustação concedida. Uma falha aqui nunca
-- derruba o cadastro do paciente: o agendador tenta de novo.
create function private.eva_clinic_degustacao_on_portal_link()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
  if new.status is distinct from 'ACTIVE' then return new; end if;
  for v_id in select d.id from private.eva_clinic_degustacoes d
    where d.empresa_id=new.empresa_id and d.client_id=new.client_id and d.status='CONCEDIDA'
  loop
    begin
      perform private.eva_clinic_degustacao_activate(v_id,'system:portal-activation');
    exception when others then
      raise warning 'clinic_degustacao_activation_deferred: %',sqlstate;
    end;
  end loop;
  return new;
end; $$;
revoke all on function private.eva_clinic_degustacao_on_portal_link() from public,anon,authenticated,service_role;
create trigger eva_clinic_degustacao_portal_link after insert or update of status on public.eva_client_auth_links
  for each row execute function private.eva_clinic_degustacao_on_portal_link();

-- Concessão pela venda. SPIN só pelo service role (p_granted_by_ref = o
-- agente); vendedor do lead, revenda ou Diretoria autenticados. Idempotente por
-- cliente; telefone ou CPF de outra degustação = DENIED.
create function public.eva_clinic_degustacao_grant(p_empresa uuid,p_client_id uuid,p_via text,p_granted_by_ref text,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare l public.crm_leads; v_product uuid; v_service boolean:=auth.role() is not distinct from 'service_role';
  d private.eva_clinic_degustacoes; v_id uuid:=gen_random_uuid(); v_phone text; v_phone_hash text; v_cpf_hash text;
  v_state jsonb; v_cfg jsonb; v_ref text; v_command uuid; v_activation jsonb;
begin
  if p_empresa is null or p_client_id is null or coalesce(p_via,'') not in ('SPIN','VENDEDOR','REVENDA','DIRETORIA') then
    raise exception 'clinic_degustacao_input_invalid' using errcode='22023'; end if;
  perform private.eva_clinic_degustacao_reason(p_reason);
  if v_service then
    if p_via not in ('SPIN','REVENDA') or length(btrim(coalesce(p_granted_by_ref,''))) not between 3 and 120 then
      raise exception 'clinic_degustacao_grantor_required' using errcode='22023'; end if;
    v_ref:=btrim(p_granted_by_ref);
  else
    if auth.uid() is null or p_via='SPIN' then raise exception 'clinic_degustacao_grantor_denied' using errcode='42501'; end if;
    if p_via='DIRETORIA' then perform private.eva_patient_principal_assert(p_empresa); end if;
    v_ref:='user:'||auth.uid()::text;
  end if;
  -- Vendedor dono do lead, C-Level ou service role (como o resto do comercial).
  perform private.eva_assert_commercial_lead_scope(p_empresa,p_client_id);
  v_product:=private.eva_clinic_degustacao_product(p_empresa);
  if not private.eva_patient_plan_flag(p_empresa,'eva.clinic_trial') then
    raise exception 'clinic_degustacao_disabled' using errcode='42501'; end if;
  select * into l from public.crm_leads where id=p_client_id and empresa_id=p_empresa;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao:'||p_client_id::text,0));
  select * into d from private.eva_clinic_degustacoes where empresa_id=p_empresa and product_id=v_product and client_id=p_client_id;
  if d.id is not null then
    return private.eva_clinic_degustacao_view(d)||jsonb_build_object('outcome','EXISTING','replayed',true,'externalEffects',false);
  end if;
  v_state:=private.eva_patient_plan_financial_state(p_empresa,v_product,p_client_id);
  if v_state->>'financialStatus' in ('PAGANTE','ATRASADO')
    or (v_state->>'contractId' is not null and v_state->>'financialStatus' is distinct from 'CANCELADO') then
    return jsonb_build_object('clientId',p_client_id,'outcome','SKIPPED','skipReason','ALREADY_'||coalesce(v_state->>'financialStatus','CONTRACT'),
      'replayed',false,'externalEffects',false);
  end if;
  if exists(select 1 from public.eva_finance_contracts fc where fc.empresa_id=p_empresa and fc.source_lead_id=p_client_id
      and (fc.status<>'draft' or fc.cancelled_at is not null)) then
    return jsonb_build_object('clientId',p_client_id,'outcome','SKIPPED','skipReason','FORMER_CUSTOMER','replayed',false,'externalEffects',false);
  end if;
  if exists(select 1 from private.eva_clinic_courtesies k where k.empresa_id=p_empresa and k.product_id=v_product and k.client_id=p_client_id) then
    return jsonb_build_object('clientId',p_client_id,'outcome','SKIPPED','skipReason','COURTESY','replayed',false,'externalEffects',false);
  end if;
  v_phone:=private.eva_clinic_degustacao_phone_digits(l.contact_number);
  if v_phone is null then raise exception 'clinic_degustacao_phone_required' using errcode='22023'; end if;
  v_phone_hash:=private.eva_clinic_degustacao_sha(v_phone);
  v_cpf_hash:=private.eva_clinic_degustacao_sha(private.eva_clinic_degustacao_cpf(p_empresa,p_client_id));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao-phone:'||v_phone_hash,0));
  if v_cpf_hash is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao-cpf:'||v_cpf_hash,0));
  end if;
  if exists(select 1 from private.eva_clinic_degustacoes o where o.empresa_id=p_empresa and o.product_id=v_product and o.phone_sha256=v_phone_hash) then
    return jsonb_build_object('clientId',p_client_id,'outcome','DENIED','denyReason','PHONE_ALREADY_USED','replayed',false,'externalEffects',false);
  end if;
  if v_cpf_hash is not null and (
      exists(select 1 from private.eva_clinic_degustacoes o where o.empresa_id=p_empresa and o.product_id=v_product and o.cpf_sha256=v_cpf_hash)
      or exists(select 1 from private.eva_clinic_trial_provisionings t where t.empresa_id=p_empresa and t.product_id=v_product and t.cpf_sha256=v_cpf_hash)) then
    return jsonb_build_object('clientId',p_client_id,'outcome','DENIED','denyReason','CPF_ALREADY_USED','replayed',false,'externalEffects',false);
  end if;
  if exists(select 1 from private.eva_clinic_trial_provisionings t where t.empresa_id=p_empresa and t.product_id=v_product and t.client_id=p_client_id) then
    return jsonb_build_object('clientId',p_client_id,'outcome','DENIED','denyReason','TRIAL_ALREADY_USED','replayed',false,'externalEffects',false);
  end if;
  v_cfg:=private.eva_clinic_degustacao_config(p_empresa,v_product);
  v_command:=private.eva_clinic_degustacao_command(p_empresa,v_product,v_id,'grant',
    case when v_service then 'WORKFLOW_AUTOMATION' else 'USER_REQUEST' end,
    jsonb_build_object('clientId',p_client_id,'kind',v_cfg->>'kind','grantedVia',p_via,'grantedByRef',v_ref));
  insert into private.eva_clinic_degustacoes(id,empresa_id,product_id,client_id,kind,consultations_granted,days_granted,
    phone_sha256,cpf_sha256,granted_via,granted_by_user_id,granted_by_ref,reason,grant_command_id)
  values(v_id,p_empresa,v_product,p_client_id,v_cfg->>'kind',(v_cfg->>'consultations')::integer,
    case when v_cfg->>'kind'='DIAS' then (v_cfg->>'days')::integer else (v_cfg->>'consultaValidDays')::integer end,
    v_phone_hash,v_cpf_hash,p_via,auth.uid(),v_ref,btrim(p_reason),v_command)
  returning * into d;
  perform private.eva_clinic_degustacao_log(null::private.eva_clinic_degustacoes,d,'GRANT',p_reason,v_command);
  -- Portal já ativo: o prazo começa já.
  if exists(select 1 from public.eva_client_auth_links al where al.empresa_id=p_empresa and al.client_id=p_client_id and al.status='ACTIVE') then
    v_activation:=private.eva_clinic_degustacao_activate(d.id,v_ref);
    select * into d from private.eva_clinic_degustacoes where id=d.id;
  end if;
  return private.eva_clinic_degustacao_view(d)||jsonb_build_object('outcome','GRANTED','activation',v_activation,
    'replayed',false,'chargeCreated',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_degustacao_grant(uuid,uuid,text,text,text) from public,anon;
grant execute on function public.eva_clinic_degustacao_grant(uuid,uuid,text,text,text) to authenticated,service_role;

-- Diretoria: padrão do produto e lista das degustações.
create function public.eva_clinic_degustacao_settings(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid;
begin
  begin
    v_product:=private.eva_patient_principal_assert(p_empresa);
  exception when insufficient_privilege then
    return jsonb_build_object('allowed',false,'externalEffects',false);
  end;
  return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_trial'),
    'productId',v_product,'settings',private.eva_clinic_degustacao_config(p_empresa,v_product),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_degustacao_settings(uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_degustacao_settings(uuid) to authenticated;

create function public.eva_clinic_degustacao_settings_set(p_empresa uuid,p_kind text,p_days integer,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); v_command uuid; v_days integer;
begin
  perform private.eva_clinic_degustacao_reason(p_reason);
  if coalesce(p_kind,'') not in ('CONSULTA','DIAS') then raise exception 'clinic_degustacao_kind_invalid' using errcode='22023'; end if;
  v_days:=coalesce(p_days,7);
  if v_days not between 1 and 30 then raise exception 'clinic_degustacao_days_invalid' using errcode='22023'; end if;
  if not private.eva_patient_plan_flag(p_empresa,'eva.clinic_trial') then
    raise exception 'clinic_degustacao_disabled' using errcode='42501'; end if;
  v_command:=private.eva_clinic_degustacao_command(p_empresa,v_product,v_product,'settings','CLEVEL_DECISION',
    jsonb_build_object('kind',p_kind,'days',v_days,'reason',btrim(p_reason)));
  -- Só vale para as próximas concessões; as já concedidas mantêm o que receberam.
  insert into private.eva_clinic_degustacao_settings(empresa_id,product_id,kind,days,updated_by_user_id,command_id)
  values(p_empresa,v_product,p_kind,v_days,auth.uid(),v_command)
  on conflict(empresa_id,product_id) do update set kind=excluded.kind,days=excluded.days,
    updated_by_user_id=excluded.updated_by_user_id,command_id=excluded.command_id,updated_at=now();
  return jsonb_build_object('allowed',true,'settings',private.eva_clinic_degustacao_config(p_empresa,v_product),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_degustacao_settings_set(uuid,text,integer,text) from public,anon,service_role;
grant execute on function public.eva_clinic_degustacao_settings_set(uuid,text,integer,text) to authenticated;

create function public.eva_clinic_degustacao_list(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid;
begin
  begin
    v_product:=private.eva_patient_principal_assert(p_empresa);
  exception when insufficient_privilege then
    return jsonb_build_object('allowed',false,'items','[]'::jsonb,'externalEffects',false);
  end;
  return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_trial'),
    'items',coalesce((select jsonb_agg(q.item order by q.created_at desc,q.id) from (
        select private.eva_clinic_degustacao_view(d)||jsonb_build_object('name',coalesce(l.contact_name,'Paciente')) item,d.created_at,d.id
        from private.eva_clinic_degustacoes d join public.crm_leads l on l.id=d.client_id
        where d.empresa_id=p_empresa and d.product_id=v_product order by d.created_at desc limit 2000) q),'[]'::jsonb),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_degustacao_list(uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_degustacao_list(uuid) to authenticated;

-- Contrato da coordenação: degustações vivas lidas por public.eva_client_status.
-- DEFINER porque as tabelas são privadas (authenticated não tem USAGE em
-- private); só devolve a empresa que o chamador acessa (ou o service role).
create or replace function private.eva_clinic_trial_active(p_empresa uuid)
returns table(client_id uuid,trial_until timestamptz,kind text)
language sql stable security definer set search_path='' as $$
  select x.client_id,x.trial_until,x.kind from (
    select d.client_id,d.ends_at trial_until,d.kind from private.eva_clinic_degustacoes d
    where d.empresa_id=p_empresa and d.status='ATIVA' and private.eva_clinic_degustacao_live(d)
    union all
    -- Trial 207 antigo (consentimento no portal): provisionado e sem consulta encerrada.
    select t.client_id,null::timestamptz,'CONSULTA' from private.eva_clinic_trial_provisionings t
    where t.empresa_id=p_empresa and t.status='VERIFIED'
      and not exists(select 1 from private.eva_clinic_degustacoes d where d.empresa_id=t.empresa_id and d.client_id=t.client_id)
      and not exists(select 1 from private.eva_clinic_consultation_terminal_receipts r
        join private.eva_clinic_emergency_sessions s on s.id=r.attempt_id and s.access_kind='TRIAL'
        where r.empresa_id=t.empresa_id and r.product_id=t.product_id and r.client_id=t.client_id)) x
  where auth.role() is not distinct from 'service_role' or private.crm_has_empresa_access(p_empresa);
$$;
revoke all on function private.eva_clinic_trial_active(uuid) from public,anon;
grant execute on function private.eva_clinic_trial_active(uuid) to authenticated,service_role;

-- Degustação que acabou (encerrada, vencida ou consulta grátis usada): a função única
-- de status a lê para OPORTUNIDADE (decisão do dono 26/10), nunca CANCELADO. Mesma
-- assinatura do stub de 20261026200000; quem já pagou fica PAGANTE pela precedência.
create or replace function private.eva_clinic_trial_ended(p_empresa uuid)
returns table(client_id uuid,ended_at timestamptz)
language sql stable security definer set search_path='' as $$
  select x.client_id,max(x.ended_at) from (
    select d.client_id,coalesce(d.closed_at,d.ends_at,d.updated_at) ended_at from private.eva_clinic_degustacoes d
    where d.empresa_id=p_empresa
      and (d.status='ENCERRADA' or (d.status='ATIVA' and not private.eva_clinic_degustacao_live(d)))
    union all
    -- Trial 207 antigo: a consulta grátis terminou.
    select r.client_id,coalesce(r.ended_at,r.created_at) from private.eva_clinic_consultation_terminal_receipts r
    join private.eva_clinic_emergency_sessions s on s.id=r.attempt_id and s.access_kind='TRIAL'
    where r.empresa_id=p_empresa
      and not exists(select 1 from private.eva_clinic_degustacoes d where d.empresa_id=r.empresa_id and d.client_id=r.client_id)) x
  where auth.role() is not distinct from 'service_role' or private.crm_has_empresa_access(p_empresa)
  group by x.client_id;
$$;
revoke all on function private.eva_clinic_trial_ended(uuid) from public,anon;
grant execute on function private.eva_clinic_trial_ended(uuid) to authenticated,service_role;

-- Estado financeiro: a degustação é a camada mais externa.
alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_before_degustacao;
revoke all on function private.eva_patient_plan_financial_state_before_degustacao(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_degustacao(p_empresa_id,p_product_id,p_client_id);
  d private.eva_clinic_degustacoes; v_used integer; v_last date;
begin
  -- Plano próprio, atrasado, pós-pago, cortesia ou contrato vivo governam.
  if state->>'financialStatus' in ('PAGANTE','ATRASADO') then return state; end if;
  if state->>'contractId' is not null and state->>'financialStatus' is distinct from 'CANCELADO' then return state; end if;
  select * into d from private.eva_clinic_degustacoes
    where empresa_id=p_empresa_id and product_id=p_product_id and client_id=p_client_id and portal_activated_at is not null;
  if d.id is null then return state; end if;
  v_used:=private.eva_clinic_degustacao_used(d);
  v_last:=((d.ends_at at time zone 'America/Sao_Paulo')-interval '1 microsecond')::date;
  if private.eva_clinic_degustacao_live(d) then
    -- Sem o Individual da LSX no catálogo a degustação não abre o PA.
    if not private.eva_finance_postpaid_provider_plan_bound(p_empresa_id,p_product_id) then return state; end if;
    return jsonb_build_object('role','holder','contractId',null,'financialStatus','PAGANTE','canConsultPaid',true,
      'coverageUntil',d.ends_at,'planCode','DEGUSTACAO','planLabel',private.eva_clinic_degustacao_label(d),
      'providerPlanId',to_jsonb(203),'billingMode','TRIAL','lsxTag','TRIAL','clientStatus','DEGUSTACAO',
      'degustacaoId',d.id,'trialKind',d.kind,'trialStatus','ATIVA','trialUntil',d.ends_at,'trialLastDay',v_last,
      'trialConsultationsLeft',case when d.kind='CONSULTA' then greatest(d.consultations_granted-v_used,0) end,
      'version',encode(extensions.digest(jsonb_build_object('degustacaoId',d.id,'status','PAGANTE',
        'coverageUntil',d.ends_at,'used',v_used,'clientId',p_client_id)::text,'sha256'),'hex'));
  end if;
  -- Acabou: CANCELADO para a conciliação inativar a LSX; o portal oferece planos.
  -- trialEnded=true: para o status do cliente volta a lead abordável (contrato
  -- integrado, seção 8), não CANCELADO, até o dono decidir o contrário.
  return jsonb_build_object('role',coalesce(state->>'role','holder'),
    'contractId',case when state->>'financialStatus'='CANCELADO' then state->'contractId' else 'null'::jsonb end,
    'financialStatus','CANCELADO','canConsultPaid',false,'coverageUntil',null,'planCode',state->'planCode','providerPlanId',null,
    'billingMode','TRIAL','trialEnded',true,'degustacaoId',d.id,'trialKind',d.kind,
    'trialStatus',case when d.status='ATIVA' then 'ENCERRADA' else d.status end,'trialUntil',d.ends_at,'trialLastDay',v_last,
    'version',encode(extensions.digest(jsonb_build_object('degustacaoId',d.id,'status','CANCELADO','used',v_used,
      'clientId',p_client_id,'innerVersion',state->>'version')::text,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Evidência do PA: o direito da degustação, só enquanto o estado vivo é PAGANTE por ela.
create function private.eva_clinic_degustacao_pa_entitlement_ids(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns setof uuid language sql stable security definer set search_path='' as $$
  select ent.id from private.eva_clinic_degustacoes d
    join public.eva_clinic_entitlements ent on ent.empresa_id=d.empresa_id and ent.product_id=d.product_id
      and ent.client_id=d.client_id and ent.source_ref='clinic-degustacao:'||d.id::text
      and ent.entitlement_type='PA' and ent.status='ACTIVE' and ent.valid_from<=now() and ent.valid_until>now()
    cross join lateral (select private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,p_client_id) s) st
    where d.empresa_id=p_empresa_id and d.product_id=p_product_id and d.client_id=p_client_id and d.status='ATIVA'
      and st.s->>'financialStatus'='PAGANTE' and st.s->>'degustacaoId'=d.id::text;
$$;
revoke all on function private.eva_clinic_degustacao_pa_entitlement_ids(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function private.eva_clinic_degustacao_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clinic_degustacao_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clinic_degustacao_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_degustacao_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_clinic_degustacao_patch('private.eva_clinic_received_pa_entitlement_ids(uuid,uuid,uuid)',
 $old$courtesy(id);$old$,
 $new$courtesy(id)
  union all
  select trial.id from private.eva_clinic_degustacao_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id) trial(id);$new$);

-- Conciliação LSX: o fim da degustação (sem contrato) também inativa; a tag
-- "Degustação" segue para o worker enquanto ativa.
select private.eva_clinic_degustacao_patch('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)',
 $old$state->>'billingMode' is distinct from 'COURTESY')$old$,
 $new$coalesce(state->>'billingMode','') not in ('COURTESY','TRIAL'))$new$);
select private.eva_clinic_degustacao_patch('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)',
 $old$'trialId',b.metadata->>'trialId','holderCpf'$old$,
 $new$'trialId',b.metadata->>'trialId','lsxTag',q.financial_state->>'lsxTag','holderCpf'$new$);
select private.eva_clinic_degustacao_patch('public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)',
 $old$'extraLife',coalesce(t.financial_state->>'extraLife','false')='true',$old$,
 $new$'lsxTag',t.financial_state->>'lsxTag',
   'extraLife',coalesce(t.financial_state->>'extraLife','false')='true',$new$);

drop function private.eva_clinic_degustacao_patch(regprocedure,text,text);

-- Agendador (service role): ativa o que ficou pendente, registra consulta usada
-- e encerra o que acabou (data ou consulta), com trial.ended para o CRM.
create function public.eva_clinic_degustacao_tick(p_limit integer default 100)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d private.eva_clinic_degustacoes; v_used integer; v_command uuid; v_after private.eva_clinic_degustacoes;
  v_activated integer:=0; v_used_events integer:=0; v_ended integer:=0; v_out jsonb;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_limit is null or p_limit not between 1 and 500 then raise exception 'clinic_degustacao_limit_invalid' using errcode='22023'; end if;
  for d in select g.* from private.eva_clinic_degustacoes g
    where g.status='CONCEDIDA' and exists(select 1 from public.eva_client_auth_links al
      where al.empresa_id=g.empresa_id and al.client_id=g.client_id and al.status='ACTIVE')
    order by g.created_at limit p_limit for update of g skip locked
  loop
    v_out:=private.eva_clinic_degustacao_activate(d.id,'system:scheduler');
    if v_out->>'outcome'='ACTIVATED' then v_activated:=v_activated+1; end if;
  end loop;
  for d in select g.* from private.eva_clinic_degustacoes g where g.status='ATIVA'
    order by g.ends_at limit p_limit for update of g skip locked
  loop
    v_used:=private.eva_clinic_degustacao_used(d);
    if v_used>d.consultations_used then
      v_command:=private.eva_clinic_degustacao_command(d.empresa_id,d.product_id,d.id,'consultation_used','WORKFLOW_AUTOMATION',
        jsonb_build_object('clientId',d.client_id,'consultationsUsed',v_used));
      update private.eva_clinic_degustacoes set consultations_used=v_used where id=d.id returning * into v_after;
      perform private.eva_clinic_degustacao_log(d,v_after,'CONSULTATION_USED','Consulta da degustação realizada',v_command);
      perform private.eva_clinic_degustacao_event(v_after,'consultation.used',v_command,'system:scheduler',
        jsonb_build_object('access_kind','TRIAL','consultations_used',v_used,'consultations',d.consultations_granted));
      v_used_events:=v_used_events+1;
      d:=v_after;
    end if;
    if not private.eva_clinic_degustacao_live(d) then
      perform private.eva_clinic_degustacao_finish(d,'ENCERRADA',
        case when d.ends_at<=now() then 'expired_date' else 'consultation_used' end,'system:scheduler');
      v_ended:=v_ended+1;
    end if;
  end loop;
  return jsonb_build_object('activated',v_activated,'consultationsUsed',v_used_events,'ended',v_ended,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_degustacao_tick(integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_degustacao_tick(integer) to service_role;

notify pgrst,'reload schema';
commit;
