-- MobiPedidos, trem de 06/11/2026: encaixes entre Pix, Open Delivery e canais.
--
-- 1. Pedido entregue pelo canal (external_order_links.delivered_by = 'channel') não abre
--    corrida nem entrega local. A trava fica nas duas tabelas, então vale para o botão,
--    para o modo automático e para a atribuição de entregador.
-- 2. Política service_role nas 4 tabelas novas que não têm leitura por usuário.
-- 3. Agendamento dos workers: Pix (expira e estorna), logística (envia, cancela e limpa
--    telefone) e canais (polling). As funções só existem aqui; nenhuma é chamada nesta
--    migration. Quem liga é o dono, depois de gravar os segredos no Vault.
--
-- Não aplicar em produção sem o dono pedir. Nada aqui liga flag.
--
-- Rollback (seguro, nenhuma tabela nova):
--   select pedidos_private.mobipedidos_unschedule_worker(t.worker)
--     from pedidos_private.mobipedidos_worker_targets() t;
--   drop index pedidos.delivery_profiles_tenant_scope_idx, pedidos.delivery_quotes_tenant_scope_idx,
--     pedidos.delivery_dispatches_tenant_scope_idx, pedidos.delivery_external_events_tenant_scope_idx;
--   drop policy delivery_quotes_service_role_only on pedidos.delivery_quotes;
--   drop policy order_contacts_service_role_only on pedidos_private.order_contacts;
--   drop policy channel_event_inbox_service_role_only on pedidos_private.channel_event_inbox;
--   drop policy channel_order_contacts_service_role_only on pedidos_private.channel_order_contacts;
--   drop trigger deliveries_block_channel on pedidos.deliveries;
--   drop trigger delivery_dispatches_block_channel on pedidos.delivery_dispatches;
--   drop function pedidos_private.mobipedidos_block_channel_delivery();
--   drop function pedidos_private.mobipedidos_schedule_worker(text, text, text);
--   drop function pedidos_private.mobipedidos_unschedule_worker(text);
--   drop function pedidos_private.mobipedidos_worker_http_command(text, text);
--   drop function pedidos_private.mobipedidos_worker_targets();
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): a trava lê external_order_links em qualquer papel e o agendamento lê cron e Vault; EXECUTE restrito.
begin;

-- ---------------------------------------------------------------------------
-- 1. Entrega do canal.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_block_channel_delivery()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from pedidos.external_order_links l
    where l.order_id = new.order_id and l.delivered_by = 'channel'
  ) then
    raise exception 'MP-DELIVERY-409-CHANNEL_DELIVERY' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

revoke all on function pedidos_private.mobipedidos_block_channel_delivery() from public, anon, authenticated, service_role;

drop trigger if exists delivery_dispatches_block_channel on pedidos.delivery_dispatches;
create trigger delivery_dispatches_block_channel
  before insert on pedidos.delivery_dispatches
  for each row execute function pedidos_private.mobipedidos_block_channel_delivery();

drop trigger if exists deliveries_block_channel on pedidos.deliveries;
create trigger deliveries_block_channel
  before insert on pedidos.deliveries
  for each row execute function pedidos_private.mobipedidos_block_channel_delivery();

-- ---------------------------------------------------------------------------
-- 2. Tabelas das frentes sem leitura por usuário: política explícita só para service_role.
-- ---------------------------------------------------------------------------
create policy delivery_quotes_service_role_only on pedidos.delivery_quotes
  for all to service_role using (true) with check (true);
create policy order_contacts_service_role_only on pedidos_private.order_contacts
  for all to service_role using (true) with check (true);
create policy channel_event_inbox_service_role_only on pedidos_private.channel_event_inbox
  for all to service_role using (true) with check (true);
create policy channel_order_contacts_service_role_only on pedidos_private.channel_order_contacts
  for all to service_role using (true) with check (true);

-- Índices que cobrem a chave de escopo loja e tenant das tabelas de entrega.
create index if not exists delivery_profiles_tenant_scope_idx on pedidos.delivery_profiles (restaurant_id, tenant_id);
create index if not exists delivery_quotes_tenant_scope_idx on pedidos.delivery_quotes (restaurant_id, tenant_id);
create index if not exists delivery_dispatches_tenant_scope_idx on pedidos.delivery_dispatches (restaurant_id, tenant_id);
create index if not exists delivery_external_events_tenant_scope_idx on pedidos.delivery_external_events (restaurant_id, tenant_id);

-- ---------------------------------------------------------------------------
-- 3. Agendamento. O segredo é lido do Vault a cada execução e nunca fica em cron.job.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_worker_targets()
returns table (worker text, path text, header_name text, secret_name text, default_schedule text)
language sql
immutable
set search_path = ''
as $$
  values
    ('pix', 'pedidos-payments/worker', 'x-eva-internal-secret', 'mobipedidos_pix_worker_secret', '* * * * *'),
    ('logistics', 'pedidos-logistics/sweep', 'x-sweep-secret', 'mobipedidos_logistics_sweep_secret', '* * * * *'),
    ('channels', 'pedidos-channels/tick', 'x-channels-secret', 'mobipedidos_channels_cron_secret', '30 seconds')
$$;

create or replace function pedidos_private.mobipedidos_worker_http_command(p_project_url text, p_worker text)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_url text := regexp_replace(btrim(coalesce(p_project_url, '')), '/+$', '');
  v_target record;
begin
  if v_url !~ '^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?$' then
    raise exception 'project_url inválida: use https://<project-ref>.supabase.co';
  end if;
  select t.* into v_target from pedidos_private.mobipedidos_worker_targets() t where t.worker = p_worker;
  if not found then
    raise exception 'worker não permitido: %', p_worker;
  end if;
  return format(
    $cmd$select net.http_post(
  url := %L,
  headers := jsonb_build_object(
    'Content-Type', 'application/json',
    %L, (select s.decrypted_secret from vault.decrypted_secrets s where s.name = %L limit 1)
  ),
  body := '{}'::jsonb,
  timeout_milliseconds := 25000
);$cmd$,
    v_url || '/functions/v1/' || v_target.path, v_target.header_name, v_target.secret_name);
end;
$$;

create or replace function pedidos_private.mobipedidos_schedule_worker(
  p_project_url text, p_worker text, p_schedule text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_target record;
  v_has_secret boolean;
  v_schedule text;
  v_job_name text := 'mobipedidos:' || coalesce(p_worker, '');
  v_job_id bigint;
begin
  select t.* into v_target from pedidos_private.mobipedidos_worker_targets() t where t.worker = p_worker;
  if not found then
    raise exception 'worker não permitido: %', p_worker;
  end if;
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    raise exception 'pg_cron não está ligado neste projeto (Database > Extensions)';
  end if;
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_net') then
    raise exception 'pg_net não está ligado neste projeto (Database > Extensions)';
  end if;
  if pg_catalog.to_regclass('vault.decrypted_secrets') is null then
    raise exception 'Vault indisponível neste projeto';
  end if;
  execute 'select exists (select 1 from vault.decrypted_secrets where name = $1 and coalesce(decrypted_secret, '''') <> '''')'
    into v_has_secret using v_target.secret_name;
  if not v_has_secret then
    raise exception 'segredo % não encontrado no Vault', v_target.secret_name;
  end if;

  v_schedule := coalesce(nullif(btrim(p_schedule), ''), v_target.default_schedule);
  execute 'select cron.schedule($1, $2, $3)'
    into v_job_id
    using v_job_name, v_schedule, pedidos_private.mobipedidos_worker_http_command(p_project_url, p_worker);
  return jsonb_build_object('jobName', v_job_name, 'jobId', v_job_id, 'schedule', v_schedule);
end;
$$;

create or replace function pedidos_private.mobipedidos_unschedule_worker(p_worker text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job_name text := 'mobipedidos:' || coalesce(p_worker, '');
  v_exists boolean;
begin
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    return false;
  end if;
  execute 'select exists (select 1 from cron.job where jobname = $1)' into v_exists using v_job_name;
  if not v_exists then
    return false;
  end if;
  execute 'select cron.unschedule($1)' using v_job_name;
  return true;
end;
$$;

revoke all on function pedidos_private.mobipedidos_worker_targets() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_worker_http_command(text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_schedule_worker(text, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_unschedule_worker(text) from public, anon, authenticated, service_role;

commit;
