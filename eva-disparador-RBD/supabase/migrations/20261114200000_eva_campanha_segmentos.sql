-- Campanha por cidade com 3 segmentos (mei, b2b, restaurante), aprovada pelo dono em 09/11/2026.
-- Contrato: eva-contratos/campanha-segmentos.md, seção "Banco". Só aditiva; não envia mensagem, não
-- liga flag nem provedor. Campanha sem segmento (blast_contacts.segmento nulo) segue igual.
--   1. blast_contacts.segmento e a tabela blast_campaign_segments (status e mensagens por segmento);
--   2. eva_campaign_segment_control: iniciar ou pausar um segmento (ou os 3), com as travas do disparo;
--   3. fila (claim_blast_contacts e o planejador do kernel) só pega contato de segmento em execução;
--      segmento sem pendente nem em processamento vira completed;
--   4. eva_campaign_live ganha a chave segments;
--   5. a importação da Base aceita p_filters ->> 'segmento'.
-- As funções já instaladas (fila, painel e núcleo da importação) partem da definição em produção:
-- se um trecho esperado não existir, a migration falha em vez de publicar pela metade.

begin;

-- 1. Coluna e tabela ---------------------------------------------------------------------------

alter table public.blast_contacts add column if not exists segmento text;
alter table public.blast_contacts drop constraint if exists blast_contacts_segmento_check;
alter table public.blast_contacts add constraint blast_contacts_segmento_check
  check (segmento is null or segmento in ('mei', 'b2b', 'restaurante')) not valid;
alter table public.blast_contacts validate constraint blast_contacts_segmento_check;

create index if not exists blast_contacts_campaign_segmento_status_idx
  on public.blast_contacts (campaign_id, segmento, status) where segmento is not null;

-- authenticated tem UPDATE na tabela inteira de blast_contacts (com campaigns:manage), então o
-- segmento só muda por service_role ou pelo banco: sessão postgres/superusuário ou função SECURITY
-- DEFINER do postgres (aí current_user é o dono). Só UPDATE: a importação grava o segmento no INSERT.
-- SECURITY INVOKER de propósito: current_user precisa ser quem chama, não o dono da função.
create or replace function private.eva_blast_contacts_segmento_guard()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_claims text := pg_catalog.current_setting('request.jwt.claims', true);
  v_role text := coalesce(nullif(v_claims, '')::jsonb ->> 'role', '');
begin
  if new.segmento is not distinct from old.segmento then
    return new;
  end if;
  if v_role = 'service_role'
     or current_user in ('postgres', 'supabase_admin')
     or exists (select 1 from pg_catalog.pg_roles r where r.rolname = current_user and r.rolsuper) then
    return new;
  end if;
  raise exception 'blast_contact_segmento_read_only' using errcode = '42501';
end $$;
revoke all on function private.eva_blast_contacts_segmento_guard() from public, anon, authenticated;

drop trigger if exists blast_contacts_segmento_guard on public.blast_contacts;
create trigger blast_contacts_segmento_guard
  before update on public.blast_contacts
  for each row execute function private.eva_blast_contacts_segmento_guard();

create table if not exists public.blast_campaign_segments (
  campaign_id uuid not null references public.blast_campaigns(id) on delete cascade,
  empresa_id uuid not null,
  segmento text not null check (segmento in ('mei', 'b2b', 'restaurante')),
  status text not null default 'idle' check (status in ('idle', 'running', 'paused', 'completed')),
  opening_messages jsonb not null default '[]'::jsonb
    check (jsonb_typeof(opening_messages) = 'array'),
  started_at timestamptz,
  paused_at timestamptz,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  primary key (campaign_id, segmento)
);
create index if not exists blast_campaign_segments_empresa_idx
  on public.blast_campaign_segments (empresa_id);

-- Mensagens de abertura: lista JSON de no máximo 10 textos, cada um com 1 a 1000 caracteres.
-- CHECK não aceita subconsulta, então a regra fica numa função IMMUTABLE. EXECUTE para
-- authenticated porque ele edita opening_messages (o CHECK roda como quem grava).
create or replace function private.eva_campaign_segment_opening_messages_valid(p_messages jsonb)
returns boolean language plpgsql immutable set search_path = '' as $$
begin
  if p_messages is null or pg_catalog.jsonb_typeof(p_messages) <> 'array' then
    return false;
  end if;
  if pg_catalog.jsonb_array_length(p_messages) > 10 then
    return false;
  end if;
  return not exists (
    select 1 from pg_catalog.jsonb_array_elements(p_messages) e(item)
     where pg_catalog.jsonb_typeof(e.item) <> 'string'
        or pg_catalog.char_length(e.item #>> '{}') not between 1 and 1000);
end $$;
revoke all on function private.eva_campaign_segment_opening_messages_valid(jsonb) from public, anon;
grant execute on function private.eva_campaign_segment_opening_messages_valid(jsonb)
  to authenticated, service_role;

alter table public.blast_campaign_segments
  drop constraint if exists blast_campaign_segments_opening_messages_valid;
alter table public.blast_campaign_segments add constraint blast_campaign_segments_opening_messages_valid
  check (private.eva_campaign_segment_opening_messages_valid(opening_messages));

-- A empresa vem sempre da campanha (nunca do pedido) e updated_at/updated_by são do banco.
create or replace function private.eva_blast_campaign_segments_stamp()
returns trigger language plpgsql set search_path = pg_catalog, public, private as $$
begin
  new.empresa_id := (select c.empresa_id from public.blast_campaigns c where c.id = new.campaign_id);
  new.updated_at := now();
  if tg_op = 'UPDATE' then
    new.campaign_id := old.campaign_id;
    new.segmento := old.segmento;
    new.updated_by := coalesce(auth.uid(), new.updated_by);
  end if;
  return new;
end $$;
revoke all on function private.eva_blast_campaign_segments_stamp() from public, anon, authenticated;

drop trigger if exists blast_campaign_segments_stamp on public.blast_campaign_segments;
create trigger blast_campaign_segments_stamp
  before insert or update on public.blast_campaign_segments
  for each row execute function private.eva_blast_campaign_segments_stamp();

-- Mesmas regras de blast_campaigns por empresa. Status só muda pelas RPCs (com as travas do
-- disparo): authenticated lê e só pode editar as mensagens de abertura do segmento.
alter table public.blast_campaign_segments enable row level security;

drop policy if exists blast_campaign_segments_tenant_select on public.blast_campaign_segments;
create policy blast_campaign_segments_tenant_select on public.blast_campaign_segments
  for select to authenticated
  using (empresa_id = any ((select private.crm_accessible_empresa_ids())::uuid[]));

drop policy if exists blast_campaign_segments_tenant_update on public.blast_campaign_segments;
create policy blast_campaign_segments_tenant_update on public.blast_campaign_segments
  for update to authenticated
  using (private.user_has_empresa_capability((select auth.uid()), empresa_id, 'campaigns:manage'))
  with check (private.user_has_empresa_capability((select auth.uid()), empresa_id, 'campaigns:manage'));

-- Trava do portal do paciente, como em toda tabela pública com RLS (20261111100000_eva_vender_campo.sql).
drop policy if exists eva_patient_auth_lock on public.blast_campaign_segments;
create policy eva_patient_auth_lock on public.blast_campaign_segments
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

revoke all on table public.blast_campaign_segments from public, anon, authenticated;
grant select on table public.blast_campaign_segments to authenticated;
grant update (opening_messages) on table public.blast_campaign_segments to authenticated;
grant all on table public.blast_campaign_segments to service_role;

-- Segmento em execução (ou pausado) sem contato pendente nem em processamento terminou.
-- SECURITY INVOKER: só é chamada de dentro das funções da fila e não é exposta.
create or replace function private.eva_campaign_segments_settle(p_campaign_id uuid)
returns void language plpgsql set search_path = pg_catalog, public, private as $$
begin
  update public.blast_campaign_segments s
     set status = 'completed', updated_at = now()
   where s.campaign_id = p_campaign_id and s.status in ('running', 'paused')
     and not exists (select 1 from public.blast_contacts c
                      where c.campaign_id = s.campaign_id and c.segmento = s.segmento
                        and c.status::text in ('pending', 'processing'));
end $$;
revoke all on function private.eva_campaign_segments_settle(uuid) from public, anon, authenticated;

-- 2. Iniciar e pausar segmento -------------------------------------------------------------------

-- SECURITY DEFINER (justificativa): reusa as travas de private.eva_campaign_launch_state (schema
-- private, fechado para authenticated) e regrava next_attempt_at dos contatos e o status da campanha,
-- como public.eva_campaign_launch. Quem chama passa por private.eva_whatsapp_scope_admin_actor (o
-- mesmo admin que pode disparar a campanha, 42501). Execute só para authenticated.
create or replace function public.eva_campaign_segment_control(
  p_campaign_id uuid, p_segmento text, p_action text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_campaign public.blast_campaigns;
  v_empresa_id uuid;
  v_actor uuid;
  v_targets text[];
  v_state jsonb;
  v_blocking text[];
  v_pending integer;
  v_running_pending integer;
  v_pace integer;
  v_limit integer;
  v_was_running boolean;
  v_status text;
begin
  if p_segmento is null or p_segmento not in ('mei', 'b2b', 'restaurante', 'all')
     or p_action is null or p_action not in ('start', 'pause') then
    raise exception 'campaign_segment_invalid_request' using errcode = '22023';
  end if;

  -- Primeiro a trava de quem chama (leitura sem lock), depois o lock da campanha: quem não pode
  -- disparar não segura a linha da campanha. Após o lock, confere que a campanha é a mesma.
  select c.empresa_id into v_empresa_id from public.blast_campaigns c where c.id = p_campaign_id;
  if not found then
    raise exception 'campaign_segment_not_found' using errcode = 'P0002';
  end if;
  v_actor := private.eva_whatsapp_scope_admin_actor(v_empresa_id);

  select * into v_campaign from public.blast_campaigns c where c.id = p_campaign_id for update;
  if v_campaign.id is null or v_campaign.empresa_id is distinct from v_empresa_id then
    raise exception 'campaign_segment_not_found' using errcode = 'P0002';
  end if;

  perform 1 from public.blast_campaign_segments s where s.campaign_id = p_campaign_id for update;
  if p_segmento <> 'all' and not exists (
       select 1 from public.blast_campaign_segments s
        where s.campaign_id = p_campaign_id and s.segmento = p_segmento) then
    raise exception 'campaign_segment_not_found' using errcode = 'P0002';
  end if;
  v_was_running := v_campaign.status::text = 'running';

  if p_action = 'start' then
    -- Entra quem está parado (idle/paused); em "todos", só segmento que ainda tem pendente.
    select coalesce(pg_catalog.array_agg(s.segmento order by s.segmento), '{}') into v_targets
      from public.blast_campaign_segments s
     where s.campaign_id = p_campaign_id and (p_segmento = 'all' or s.segmento = p_segmento)
       and s.status in ('idle', 'paused')
       and (p_segmento <> 'all' or exists (
             select 1 from public.blast_contacts c
              where c.campaign_id = s.campaign_id and c.segmento = s.segmento
                and c.status::text = 'pending'));

    -- Segmento pedido já em execução: devolve o estado atual (duplo clique).
    if pg_catalog.cardinality(v_targets) = 0 and v_was_running and exists (
         select 1 from public.blast_campaign_segments s
          where s.campaign_id = p_campaign_id and s.status = 'running'
            and (p_segmento = 'all' or s.segmento = p_segmento)) then
      null;
    else
      -- Mesmas travas do eva_campaign_launch; "sem pendentes" olha só os segmentos pedidos e a
      -- campanha já em execução pode receber mais um segmento.
      v_state := private.eva_campaign_launch_state(p_campaign_id);
      select coalesce(pg_catalog.array_agg(distinct c ->> 'code' order by c ->> 'code'), '{}')
        into v_blocking
        from pg_catalog.jsonb_array_elements(v_state -> 'checks') c
       where c ->> 'level' = 'block' and c ->> 'code' <> 'no_pending_contacts'
         and not (c ->> 'code' = 'campaign_status_invalid' and v_was_running);
      select pg_catalog.count(*)::integer into v_pending from public.blast_contacts c
       where c.campaign_id = p_campaign_id and c.status::text = 'pending'
         and c.segmento = any (v_targets);
      if v_pending = 0 then
        v_blocking := v_blocking || 'no_pending_contacts'::text;
      end if;
      if pg_catalog.cardinality(v_blocking) > 0 then
        raise exception 'campaign_launch_blocked:%', pg_catalog.array_to_string(v_blocking, ',')
          using errcode = '55000';
      end if;

      v_pace := (v_state ->> 'paceSeconds')::integer;
      v_limit := (v_state -> 'optOut' ->> 'limit')::integer;

      update public.blast_campaign_segments
         set status = 'running', started_at = coalesce(started_at, pg_catalog.now()),
             paused_at = null, updated_by = v_actor
       where campaign_id = p_campaign_id and segmento = any (v_targets);

      -- Escalonamento de eva_campaign_launch (um contato a cada intervalo ÷ chips), intercalando os
      -- segmentos em execução: os chips são os mesmos, então o ritmo da campanha não dobra.
      -- Só regrava agenda e claim; segmento e checagem de WhatsApp ficam como estão.
      with running_pending as (
        select contact.id, contact.segmento,
               pg_catalog.row_number() over (partition by contact.segmento
                 order by contact.next_attempt_at nulls first, contact.id) as turn
          from public.blast_contacts contact
          join public.blast_campaign_segments segment
            on segment.campaign_id = contact.campaign_id and segment.segmento = contact.segmento
           and segment.status = 'running'
         where contact.campaign_id = p_campaign_id and contact.status = 'pending'
      ), ordered_contacts as (
        select id, pg_catalog.row_number() over (order by turn, segmento, id) - 1 as position
          from running_pending
      ) update public.blast_contacts contact
           set next_attempt_at = greatest(pg_catalog.now(),
                   coalesce(v_campaign.scheduled_at, pg_catalog.now()))
                 + pg_catalog.make_interval(secs => ordered_contacts.position::integer * v_pace),
               claimed_at = null, claim_token = null, error_message = null
          from ordered_contacts where contact.id = ordered_contacts.id;
      get diagnostics v_running_pending = row_count;

      if not v_was_running then
        insert into private.eva_campaign_launches(campaign_id, empresa_id, actor_user_id, reason,
          pending_contacts, sending_chips, pace_seconds, optout_baseline, optout_limit, chips, checks)
        values (p_campaign_id, v_campaign.empresa_id, v_actor,
          'Início por segmento: ' || pg_catalog.array_to_string(v_targets, ', '),
          v_running_pending, (v_state ->> 'sendingChips')::integer, v_pace,
          private.eva_campaign_optouts_since(p_campaign_id, null), v_limit,
          coalesce((select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
              'deviceId', c -> 'deviceId', 'name', c -> 'name', 'replyScope', c -> 'replyScope'))
            from pg_catalog.jsonb_array_elements(v_state -> 'chips') c
           where (c ->> 'sends')::boolean), '[]'::jsonb),
          v_state -> 'checks');

        update public.blast_campaigns
           set status = 'running', started_at = coalesce(started_at, pg_catalog.now()),
               completed_at = null,
               error_message = null, pause_code = null,
               estimated_duration_seconds = greatest(v_running_pending - 1, 0) * v_pace
         where id = p_campaign_id;
      else
        update public.blast_campaigns
           set estimated_duration_seconds = greatest(v_running_pending - 1, 0) * v_pace
         where id = p_campaign_id;
      end if;

      insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
        reason_code, payload, actor_user_id)
      values (v_campaign.empresa_id, 'blast_campaign', p_campaign_id, 'CAMPAIGN_SEGMENT_STARTED',
        'CAMPAIGN_LAUNCH_CONTROL', pg_catalog.jsonb_build_object(
          'segments', pg_catalog.to_jsonb(v_targets), 'pendingContacts', v_pending, 'paceSeconds', v_pace, 'campaignWasRunning', v_was_running,
          'providerNetworkAttempted', false), v_actor);
    end if;
  else
    select coalesce(pg_catalog.array_agg(s.segmento order by s.segmento), '{}') into v_targets
      from public.blast_campaign_segments s
     where s.campaign_id = p_campaign_id and (p_segmento = 'all' or s.segmento = p_segmento)
       and s.status = 'running';

    if pg_catalog.cardinality(v_targets) > 0 then
      update public.blast_campaign_segments
         set status = 'paused', paused_at = pg_catalog.now(), updated_by = v_actor
       where campaign_id = p_campaign_id and segmento = any (v_targets);

      -- Nenhum segmento em execução: a campanha pausa como na pausa manual.
      if v_was_running and not exists (
           select 1 from public.blast_campaign_segments s
            where s.campaign_id = p_campaign_id and s.status = 'running') then
        update public.blast_campaigns set status = 'paused', pause_code = 'manual'
         where id = p_campaign_id;
      end if;

      insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
        reason_code, payload, actor_user_id)
      values (v_campaign.empresa_id, 'blast_campaign', p_campaign_id, 'CAMPAIGN_SEGMENT_PAUSED',
        'CAMPAIGN_LAUNCH_CONTROL', pg_catalog.jsonb_build_object(
          'segments', pg_catalog.to_jsonb(v_targets), 'providerNetworkAttempted', false), v_actor);
    end if;
  end if;

  select c.status::text into v_status from public.blast_campaigns c where c.id = p_campaign_id;
  return pg_catalog.jsonb_build_object(
    'campaignId', p_campaign_id,
    'segments', coalesce((select pg_catalog.jsonb_agg(
          pg_catalog.jsonb_build_object('segmento', s.segmento, 'status', s.status)
        order by pg_catalog.array_position(array['mei', 'b2b', 'restaurante'], s.segmento))
      from public.blast_campaign_segments s where s.campaign_id = p_campaign_id), '[]'::jsonb),
    'campaignStatus', v_status);
end $$;
revoke all on function public.eva_campaign_segment_control(uuid, text, text) from public, anon;
grant execute on function public.eva_campaign_segment_control(uuid, text, text) to authenticated;

-- 3, 4 e 5. Fila, painel e importação, a partir da definição instalada ----------------------------

do $$
declare
  v_def text;
  v_new text;
begin
  -- claim_blast_contacts (caminho sem kernel): fecha segmento terminado e só pega contato sem
  -- segmento ou de segmento em execução. As demais travas (janela, efeito externo, opt-out,
  -- blacklist, aquecimento) ficam como estão.
  v_def := pg_get_functiondef('public.claim_blast_contacts(uuid, integer, uuid)'::regprocedure);
  v_new := replace(v_def,
    $f$  if not public.blast_send_window_open(campaign_row.send_timezone$f$,
    $f$  perform private.eva_campaign_segments_settle(p_campaign_id);
  if not public.blast_send_window_open(campaign_row.send_timezone$f$);
  if v_new = v_def then
    raise exception 'eva_campanha_segmentos: janela do claim_blast_contacts não encontrada';
  end if;
  v_def := v_new;
  v_new := replace(v_def,
    $f$      and ((contact.status = 'pending' and coalesce(contact.next_attempt_at, now()) <= now())$f$,
    $f$      and (contact.segmento is null or exists (select 1 from public.blast_campaign_segments segment
        where segment.campaign_id = contact.campaign_id and segment.segmento = contact.segmento
          and segment.status = 'running'))
      and ((contact.status = 'pending' and coalesce(contact.next_attempt_at, now()) <= now())$f$);
  if v_new = v_def then
    raise exception 'eva_campanha_segmentos: filtro do claim_blast_contacts não encontrado';
  end if;
  execute v_new;

  -- Kernel da fila: o planejador fecha segmento terminado antes de enfileirar e quem escolhe o
  -- contato (eva_queue_enqueue_next_blast_contact) aplica o mesmo filtro de segmento.
  v_def := pg_get_functiondef('public.eva_queue_plan_running_blasts(integer)'::regprocedure);
  v_new := replace(v_def,
    $f$    v_result:=public.eva_queue_enqueue_next_blast_contact(v_campaign.id);$f$,
    $f$    perform private.eva_campaign_segments_settle(v_campaign.id);
    v_result:=public.eva_queue_enqueue_next_blast_contact(v_campaign.id);$f$);
  if v_new = v_def then
    raise exception 'eva_campanha_segmentos: laço do eva_queue_plan_running_blasts não encontrado';
  end if;
  execute v_new;

  v_def := pg_get_functiondef('public.eva_queue_enqueue_next_blast_contact(uuid)'::regprocedure);
  v_new := replace(v_def,
    $f$  where c.campaign_id=v_campaign.id and c.queued_at is null$f$,
    $f$  where c.campaign_id=v_campaign.id and c.queued_at is null
    and (c.segmento is null or exists (select 1 from public.blast_campaign_segments s
      where s.campaign_id=c.campaign_id and s.segmento=c.segmento and s.status='running'))$f$);
  if v_new = v_def then
    raise exception 'eva_campanha_segmentos: filtro do eva_queue_enqueue_next_blast_contact não encontrado';
  end if;
  execute v_new;

  -- Painel ao vivo: chave segments (as chaves atuais não mudam).
  v_def := pg_get_functiondef('public.eva_campaign_live(uuid)'::regprocedure);
  v_new := replace(v_def,
    $f$    'totals', v_totals,
    'chips', v_chips,$f$,
    $f$    'totals', v_totals,
    'segments', coalesce((select jsonb_agg(jsonb_build_object(
        'segmento', s.segmento, 'status', s.status, 'total', n.total, 'pending', n.pending,
        'processing', n.processing, 'sent', n.sent, 'replied', n.replied, 'failed', n.failed,
        'cancelled', n.cancelled,
        'progress', round(100.0 * (n.total - n.pending - n.processing) / nullif(n.total, 0))::integer)
        order by array_position(array['mei', 'b2b', 'restaurante'], s.segmento))
      from public.blast_campaign_segments s
      cross join lateral (
        select count(*)::integer as total,
               (count(*) filter (where c.status::text = 'pending'))::integer as pending,
               (count(*) filter (where c.status::text = 'processing'))::integer as processing,
               (count(*) filter (where c.status::text in ('sent', 'replied')))::integer as sent,
               (count(*) filter (where c.status::text = 'replied'))::integer as replied,
               (count(*) filter (where c.status::text = 'error'))::integer as failed,
               (count(*) filter (where c.status::text = 'cancelled'))::integer as cancelled
          from public.blast_contacts c
         where c.campaign_id = s.campaign_id and c.segmento = s.segmento) n
     where s.campaign_id = v_campaign.id), '[]'::jsonb),
    'chips', v_chips,$f$);
  if v_new = v_def then
    raise exception 'eva_campanha_segmentos: retorno do eva_campaign_live não encontrado';
  end if;
  execute v_new;

  -- Importação da Base: p_filters ->> 'segmento' grava blast_contacts.segmento e cria o segmento
  -- (idle). Lote de um segmento novo ou ainda idle entra mesmo com a campanha fora do rascunho.
  v_def := pg_get_functiondef(
    'private.eva_campaign_import_leads_batch_core(uuid, text, jsonb, jsonb)'::regprocedure);
  v_new := replace(v_def,
    $f$  v_filters jsonb := coalesce(p_filters, '{}'::jsonb);
begin$f$,
    $f$  v_filters jsonb := coalesce(p_filters, '{}'::jsonb);
  v_segmento text := nullif(btrim(coalesce(p_filters ->> 'segmento', '')), '');
  v_segment_open boolean := false;
begin
  if v_segmento is not null and v_segmento not in ('mei', 'b2b', 'restaurante') then
    raise exception 'campaign_audience_invalid_segment' using errcode = '22023';
  end if;$f$);
  if v_new = v_def then
    raise exception 'eva_campanha_segmentos: declaração do núcleo da importação não encontrada';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$  if v_campaign.archived_at is not null or v_campaign.status::text <> 'pending' then
    raise exception 'campaign_audience_not_draft' using errcode = '55000';
  end if;
  if exists (select 1 from public.blast_contacts where campaign_id = p_campaign_id
              and status::text <> 'pending') then$f$,
    $f$  v_segment_open := v_segmento is not null and coalesce((
      select s.status = 'idle' from public.blast_campaign_segments s
       where s.campaign_id = p_campaign_id and s.segmento = v_segmento), true);
  if v_campaign.archived_at is not null
     or (v_campaign.status::text <> 'pending' and not v_segment_open) then
    raise exception 'campaign_audience_not_draft' using errcode = '55000';
  end if;
  if not v_segment_open and exists (select 1 from public.blast_contacts where campaign_id = p_campaign_id
              and status::text <> 'pending') then$f$);
  if v_new = v_def then
    raise exception 'eva_campanha_segmentos: trava de rascunho do núcleo da importação não encontrada';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$      source_cnpj_digits, cnpj_digits, source_person_type, destination_hash)$f$,
    $f$      source_cnpj_digits, cnpj_digits, source_person_type, destination_hash, segmento)$f$);
  if v_new = v_def then
    raise exception 'eva_campanha_segmentos: colunas do insert da importação não encontradas';
  end if;
  v_def := v_new;

  v_new := replace(v_def,
    $f$         'cofre_receita_mei', m.cnpj, m.cnpj, 'pj', m.hash
    from mei_in m where m.reason is null
  on conflict do nothing;
  get diagnostics v_inserted = row_count;$f$,
    $f$         'cofre_receita_mei', m.cnpj, m.cnpj, 'pj', m.hash, v_segmento
    from mei_in m where m.reason is null
  on conflict do nothing;
  get diagnostics v_inserted = row_count;

  if v_segmento is not null then
    insert into public.blast_campaign_segments (campaign_id, empresa_id, segmento, updated_by)
    values (p_campaign_id, v_campaign.empresa_id, v_segmento, v_actor)
    on conflict (campaign_id, segmento) do nothing;
  end if;$f$);
  if v_new = v_def then
    raise exception 'eva_campanha_segmentos: valores do insert da importação não encontrados';
  end if;
  execute v_new;
end
$$;

notify pgrst, 'reload schema';
commit;
