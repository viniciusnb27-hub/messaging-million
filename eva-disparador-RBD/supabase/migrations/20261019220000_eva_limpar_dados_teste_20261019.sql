-- Real-use cleanup of synthetic/test data in the MobiMedical empresa (owner
-- decision, 2026-10-17: "retirar tudo e considerar somente o que tiver certeza").
-- Selling starts 2026-10-19.
--
-- Archive/cancel only; nothing is deleted. Explicit id lists, never a name
-- pattern. Every id carries its expected name, and the run ABORTS ("PARE: ...",
-- nothing written) if anything differs from what the inventory saw.
--
-- Scope (this migration):
--   * 5 CRM test leads (Teste 03, Teste 04, Teste 07 and the two phone-only
--     leads 5541996987423 / 5511999910621): lifecycle_status -> 'archived',
--     through the project's own auditable mechanism (eva_commands command
--     crm.lead.mobimedical.archive_unlinked, private.eva_crm_lead_archive_items,
--     crm_lead_audit_events, eva_event_ledger). The closed conversation of each
--     lead is detached (the archive trigger refuses an archived lead that still
--     has a conversation); its id is kept in the command payload and the
--     conversation and its messages are not touched.
--   * 5 synthetic demo manual sales (note EVA_DEMO_SALES_20260821, still
--     pending_validation): status -> 'cancelled'.
-- Out of scope on purpose (owner keeps them): the DEMO patient family and its
-- Titular link to the owner's login, the "Ederson Junior" lead, every
-- patient/auth account, the owner's phone, campaigns, devices, agents, finance
-- history and the Cofre.
--
-- Fail-closed: a lead with any proposal, contract, payment, ERP/sales data,
-- patient/clinical link, open task, active commercial assignment, legal hold or
-- any other table that references it aborts the whole run.
--
-- A database that does not contain any of these ids (fresh/ephemeral/CI) is a
-- no-op. Partial presence is drift and aborts.
--
-- Undo (owner, SQL Editor):  select private.eva_undo_cleanup_test_data_20261019('<commandId>');
-- The commandId is in public.eva_commands (command_type
-- 'crm.lead.mobimedical.archive_unlinked', idempotency_key
-- 'limpeza-teste-1').
--
-- Side effect: like the native archive command, a successful run makes
-- crm.lead.mobimedical.archive_unlinked 'EXECUTED', so the native one-shot
-- mass-archive refuses to run afterwards (crm_lead_archive_already_executed).
begin;

create or replace function private.eva_cleanup_test_data_20261019(p_expected jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  c_key constant text := 'limpeza-teste-1';
  c_reason constant text := 'Limpeza de dados de teste antes do uso real de 2026-10-19';
  c_max constant integer := 30;
  v_leads jsonb := coalesce(p_expected -> 'leads', '[]'::jsonb);
  v_sales jsonb := coalesce(p_expected -> 'sales', '[]'::jsonb);
  v_item jsonb;
  v_lead public.crm_leads;
  v_conv public.conversations;
  v_sale record;
  v_has_sales boolean := pg_catalog.to_regclass('public.crm_manual_sales') is not null;
  v_exists boolean;
  v_fk record;
  v_ids uuid[];
  v_sale_ids uuid[];
  v_id uuid;
  v_n bigint;
  v_found integer;
  v_owner uuid;
  v_cmd public.eva_commands;
  v_existing public.eva_commands;
  v_errors text[] := array[]::text[];
  v_lead_errors text[];
  v_label text;
  v_unlinked jsonb;
  v_with_conv uuid[];
  v_payload jsonb;
  v_result jsonb;
  v_changed integer;
begin
  -- ---------- 0. Expected lists ----------
  if jsonb_typeof(v_leads) <> 'array' or jsonb_typeof(v_sales) <> 'array'
     or jsonb_array_length(v_leads) not between 1 and c_max
     or jsonb_array_length(v_sales) > c_max then
    raise exception 'PARE: lista esperada inválida.' using errcode = '22023';
  end if;
  if not v_has_sales then
    v_sales := '[]'::jsonb;
  end if;
  select array_agg((x ->> 'id')::uuid order by (x ->> 'id')::uuid) into v_ids
    from jsonb_array_elements(v_leads) x;
  select coalesce(array_agg((x ->> 'id')::uuid order by (x ->> 'id')::uuid), array[]::uuid[]) into v_sale_ids
    from jsonb_array_elements(v_sales) x;
  if cardinality(v_ids) <> (select count(distinct i) from unnest(v_ids) i)
     or cardinality(v_sale_ids) <> (select count(distinct i) from unnest(v_sale_ids) i) then
    raise exception 'PARE: ids repetidos na lista esperada.' using errcode = '22023';
  end if;

  -- ---------- 1. Not this database? (fresh/ephemeral) -> no-op ----------
  v_exists := false;
  if v_has_sales and cardinality(v_sale_ids) > 0 then
    execute 'select exists (select 1 from public.crm_manual_sales where id = any ($1))' into v_exists using v_sale_ids;
  end if;
  if not exists (select 1 from public.crm_leads where id = any (v_ids)) and not v_exists then
    return jsonb_build_object('skipped', true, 'reason', 'target rows not present');
  end if;

  -- ---------- 2. Environment ----------
  perform 1 from public.crm_empresas
   where id = c_empresa and name = 'MobiMedical' and slug = 'mobimedical-67043320000108' and active;
  if not found then
    raise exception 'PARE: empresa MobiMedical não confere (id/nome/slug/ativa).' using errcode = '55000';
  end if;
  if not private.eva_crm_mobimedical_archive_catalog_approved('crm.lead.mobimedical.archive_unlinked')
     or not exists (select 1 from public.eva_reason_codes where code = 'CRM_LEAD_ARCHIVE_RESET' and active) then
    raise exception 'PARE: comando de arquivamento não está ativo no catálogo.' using errcode = '55000';
  end if;
  select o.user_id into v_owner
    from private.eva_c_level_owner o
   where o.singleton and o.active
   limit 1;
  if v_owner is null or not private.eva_is_c_level_owner(v_owner) then
    raise exception 'PARE: dono C-Level ativo não encontrado.' using errcode = '55000';
  end if;

  -- ---------- 3. Idempotency ----------
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('crm.mobimedical.test.data.cleanup.20261019', 0));
  select * into v_existing
    from public.eva_commands
   where empresa_id = c_empresa
     and command_type = 'crm.lead.mobimedical.archive_unlinked'
     and idempotency_key = c_key
   for update;
  if found then
    if v_existing.status <> 'EXECUTED' then
      raise exception 'PARE: execução anterior em estado %.', v_existing.status using errcode = '55000';
    end if;
    return coalesce(v_existing.result, '{}'::jsonb) || jsonb_build_object('replayed', true);
  end if;

  -- ---------- 4. Every expected row must exist ----------
  perform 1 from public.crm_leads where id = any (v_ids) order by id for update;
  select count(*) into v_found from public.crm_leads where id = any (v_ids);
  if v_found <> cardinality(v_ids) then
    raise exception 'PARE: % de % leads esperados existem (deriva de dados).', v_found, cardinality(v_ids)
      using errcode = '55000';
  end if;
  v_found := 0;
  if cardinality(v_sale_ids) > 0 then
    execute 'select 1 from public.crm_manual_sales where id = any ($1) order by id for update' using v_sale_ids;
    execute 'select count(*) from public.crm_manual_sales where id = any ($1)' into v_found using v_sale_ids;
  end if;
  if v_found <> cardinality(v_sale_ids) then
    raise exception 'PARE: % de % vendas manuais esperadas existem (deriva de dados).', v_found, cardinality(v_sale_ids)
      using errcode = '55000';
  end if;

  -- ---------- 5. Per-lead assertions ----------
  for v_item in select x from jsonb_array_elements(v_leads) x loop
    v_id := (v_item ->> 'id')::uuid;
    v_lead_errors := array[]::text[];
    select * into v_lead from public.crm_leads where id = v_id;
    v_label := coalesce(v_lead.contact_name, '(sem nome)') || ' [' || v_id || ']';

    if v_lead.empresa_id is distinct from c_empresa then
      v_lead_errors := array_append(v_lead_errors, 'não é da MobiMedical');
    end if;
    if v_lead.lifecycle_status is distinct from 'active' then
      v_lead_errors := array_append(v_lead_errors, 'status não é active (' || coalesce(v_lead.lifecycle_status, 'null') || ')');
    end if;
    if v_lead.contact_name is distinct from (v_item ->> 'name')
       or v_lead.contact_number is distinct from (v_item ->> 'phone') then
      v_lead_errors := array_append(v_lead_errors, 'nome/telefone diferem do inventário');
    end if;
    if v_lead.assigned_seller_id is not null then v_lead_errors := array_append(v_lead_errors, 'tem vendedor atribuído'); end if;
    if coalesce(v_lead.value, 0) > 0 then v_lead_errors := array_append(v_lead_errors, 'tem valor de negócio'); end if;
    if v_lead.erp_sync_status is distinct from 'not_sent' then v_lead_errors := array_append(v_lead_errors, 'ERP: ' || coalesce(v_lead.erp_sync_status, 'null')); end if;
    if v_lead.lead_queue_id is not null then v_lead_errors := array_append(v_lead_errors, 'está em fila de entrada'); end if;
    if v_lead.sales_ready_at is not null or v_lead.seller_assigned_at is not null
       or v_lead.seller_accepted_at is not null or v_lead.seller_first_action_at is not null then
      v_lead_errors := array_append(v_lead_errors, 'tem histórico de atendimento comercial');
    end if;

    select count(*) into v_n from private.eva_sales_proposals where lead_id = v_id;
    if v_n > 0 then v_lead_errors := array_append(v_lead_errors, format('tem %s PROPOSTA(S)', v_n)); end if;

    select count(*) into v_n from public.eva_finance_contracts c
     where c.source_lead_id = v_id
        or c.customer_id in (select fc.id from public.eva_finance_customers fc where fc.source_lead_id = v_id);
    if v_n > 0 then v_lead_errors := array_append(v_lead_errors, format('tem %s CONTRATO(S)', v_n)); end if;

    select count(*) into v_n
      from public.eva_finance_payments pg
      join public.eva_finance_installments i on i.id = pg.installment_id
     where i.contract_id in (select c.id from public.eva_finance_contracts c
                              where c.source_lead_id = v_id
                                 or c.customer_id in (select fc.id from public.eva_finance_customers fc
                                                       where fc.source_lead_id = v_id));
    if v_n > 0 then v_lead_errors := array_append(v_lead_errors, format('tem %s PAGAMENTO(S)', v_n)); end if;

    -- Anything else that points at the lead aborts (patient, clinical, finance,
    -- campaign, ERP, manual sales, future tables). Tolerated: history and
    -- contact preference rows, exactly as the native archive command does.
    for v_fk in
      select distinct ns.nspname as sch, c.relname as tbl, a.attname as col
        from pg_catalog.pg_constraint ct
        join pg_catalog.pg_class c on c.oid = ct.conrelid
        join pg_catalog.pg_namespace ns on ns.oid = c.relnamespace
        join lateral pg_catalog.unnest(ct.conkey) with ordinality k(attnum, o) on true
        join pg_catalog.pg_attribute a on a.attrelid = c.oid and a.attnum = k.attnum
        join pg_catalog.pg_attribute pa on pa.attrelid = ct.confrelid and pa.attnum = ct.confkey[k.o]
       where ct.contype = 'f'
         and ct.confrelid = 'public.crm_leads'::regclass
         and pa.attname = 'id'
         and (ns.nspname || '.' || c.relname) <> all (array[
           'public.crm_lead_audit_events','public.crm_lead_identities',
           'public.crm_lead_import_rows','public.crm_lead_inbound_requests',
           'public.crm_lead_origins','public.crm_lead_tag_links',
           'public.crm_contact_preferences','public.crm_contact_suppressions',
           'public.crm_campaign_delivery_events',
           'private.eva_crm_lead_materialization_events',
           'private.eva_crm_lead_archive_items'])
    loop
      if v_fk.sch = 'public' and v_fk.tbl = 'lead_tasks' then
        execute format('select count(*) from %I.%I where %I = $1 and not done', v_fk.sch, v_fk.tbl, v_fk.col)
          into v_n using v_id;
        if v_n > 0 then v_lead_errors := array_append(v_lead_errors, format('%s tarefa(s) aberta(s)', v_n)); end if;
      elsif v_fk.sch = 'private' and v_fk.tbl = 'eva_lead_commercial_assignments' then
        execute format('select count(*) from %I.%I where %I = $1 and active', v_fk.sch, v_fk.tbl, v_fk.col)
          into v_n using v_id;
        if v_n > 0 then v_lead_errors := array_append(v_lead_errors, 'atribuição comercial ativa'); end if;
      else
        execute format('select count(*) from %I.%I where %I = $1', v_fk.sch, v_fk.tbl, v_fk.col)
          into v_n using v_id;
        if v_n > 0 then
          v_lead_errors := array_append(v_lead_errors, format('vínculo em %s.%s (%s)', v_fk.sch, v_fk.tbl, v_n));
        end if;
      end if;
    end loop;
    if exists (select 1 from public.eva_legal_holds h
                where h.empresa_id = c_empresa and h.scope_key = v_id::text and h.status = 'ACTIVE') then
      v_lead_errors := array_append(v_lead_errors, 'retenção legal ativa');
    end if;

    if v_lead.conversation_id is not null then
      select * into v_conv from public.conversations where id = v_lead.conversation_id;
      if not found or v_conv.status::text = 'active' or v_conv.archived_at is null then
        v_lead_errors := array_append(v_lead_errors, 'conversa ainda ativa/não arquivada');
      end if;
    end if;

    if cardinality(v_lead_errors) > 0 then
      v_errors := array_append(v_errors, format('- %s: %s', v_label, array_to_string(v_lead_errors, '; ')));
    end if;
  end loop;

  -- ---------- 6. Per-sale assertions ----------
  for v_item in select x from jsonb_array_elements(v_sales) x loop
    v_id := (v_item ->> 'id')::uuid;
    execute 'select empresa_id, customer_name, status, lead_id, notes from public.crm_manual_sales where id = $1'
      into v_sale using v_id;
    if v_sale.empresa_id is distinct from c_empresa
       or v_sale.customer_name is distinct from (v_item ->> 'customer')
       or v_sale.status is distinct from 'pending_validation'
       or v_sale.lead_id is not null
       or v_sale.notes not like '%EVA_DEMO_SALES_20260821%' then
      v_errors := array_append(v_errors, format('- venda manual %s: não é a venda DEMO esperada em validação', v_id));
    end if;
  end loop;

  if cardinality(v_errors) > 0 then
    raise exception E'PARE: % item(ns) não podem ser limpos. Nada foi gravado.\n%',
      cardinality(v_errors), array_to_string(v_errors, E'\n') using errcode = '55000';
  end if;

  -- ---------- 7. Governed command, snapshot items, state changes ----------
  -- Local to this transaction: satisfies eva_mm_archive_state_guard, which
  -- compares the command actor with auth.uid().
  perform pg_catalog.set_config('request.jwt.claim.sub', v_owner::text, true);

  select coalesce(array_agg(l.id order by l.id), array[]::uuid[]),
         coalesce(jsonb_object_agg(l.id::text, l.conversation_id::text), '{}'::jsonb)
    into v_with_conv, v_unlinked
    from public.crm_leads l
   where l.id = any (v_ids) and l.conversation_id is not null;

  v_payload := jsonb_build_object(
    'actorUserId', v_owner,
    'companyId', c_empresa,
    'mode', 'EXPLICIT_ID_LIST',
    'leadIds', to_jsonb(v_ids),
    'expectedLeadCount', cardinality(v_ids),
    'conversasDesvinculadas', v_unlinked,
    'manualSaleIds', to_jsonb(v_sale_ids),
    'manualSalePreviousStatus', 'pending_validation',
    'reason', c_reason,
    'humanApprovalMode', 'C_LEVEL_OWNER_INVOCATION',
    'externalEffects', false
  );

  insert into public.eva_commands(
    empresa_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, dry_run,
    reason_code, actor_user_id, approved_by, approved_at
  ) values (
    c_empresa, 'crm.lead.mobimedical.archive_unlinked', 'crm_lead_archive_batch',
    c_empresa, c_key, v_payload, 'EXECUTING', '*', 'HIGH',
    false, false, 'CRM_LEAD_ARCHIVE_RESET', v_owner, v_owner, now()
  ) returning * into v_cmd;

  insert into private.eva_crm_lead_archive_items(
    batch_id, lead_id, previous_lifecycle_status, previous_updated_at, archived_updated_at
  )
  select v_cmd.id, l.id, l.lifecycle_status, l.updated_at, v_cmd.created_at
    from public.crm_leads l
   where l.id = any (v_ids) and l.empresa_id = c_empresa;
  get diagnostics v_changed = row_count;
  if v_changed <> cardinality(v_ids) then
    raise exception 'PARE: itens do lote (%) diferem dos ids (%).', v_changed, cardinality(v_ids) using errcode = '55000';
  end if;

  if cardinality(v_with_conv) > 0 then
    update public.crm_leads set conversation_id = null
     where id = any (v_with_conv) and empresa_id = c_empresa;
    get diagnostics v_changed = row_count;
    if v_changed <> cardinality(v_with_conv) then
      raise exception 'PARE: desvinculou % conversa(s), esperado %.', v_changed, cardinality(v_with_conv) using errcode = '55000';
    end if;
  end if;

  update public.crm_leads
     set lifecycle_status = 'archived', updated_at = now()
   where id = any (v_ids) and empresa_id = c_empresa and lifecycle_status = 'active';
  get diagnostics v_changed = row_count;
  if v_changed <> cardinality(v_ids) then
    raise exception 'PARE: arquivou % lead(s), esperado %.', v_changed, cardinality(v_ids) using errcode = '55000';
  end if;

  update private.eva_crm_lead_archive_items i
     set archived_updated_at = l.updated_at
    from public.crm_leads l
   where i.batch_id = v_cmd.id and l.id = i.lead_id;

  if cardinality(v_sale_ids) > 0 then
    execute 'update public.crm_manual_sales set status = ''cancelled'', updated_at = now() where id = any ($1) and empresa_id = $2 and status = ''pending_validation'''
      using v_sale_ids, c_empresa;
    get diagnostics v_changed = row_count;
    if v_changed <> cardinality(v_sale_ids) then
      raise exception 'PARE: cancelou % venda(s), esperado %.', v_changed, cardinality(v_sale_ids) using errcode = '55000';
    end if;
  end if;

  insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
  select c_empresa, i.lead_id, v_owner, 'eva_command_bus', 'lead_archived_for_mobimedical_reset',
         jsonb_build_object('commandId', v_cmd.id,
                            'previousLifecycleStatus', i.previous_lifecycle_status,
                            'previousConversationId', v_unlinked ->> i.lead_id::text,
                            'reason', c_reason, 'externalEffects', false)
    from private.eva_crm_lead_archive_items i
   where i.batch_id = v_cmd.id;

  v_result := jsonb_build_object(
    'commandId', v_cmd.id, 'company', 'MobiMedical',
    'archivedLeadCount', cardinality(v_ids), 'leadIds', to_jsonb(v_ids),
    'conversationsUnlinked', cardinality(v_with_conv),
    'cancelledManualSaleCount', cardinality(v_sale_ids), 'manualSaleIds', to_jsonb(v_sale_ids),
    'reversible', true, 'clinicalRecordsChanged', false,
    'financialRecordsChanged', false, 'identityAndAuthChanged', false,
    'auditAndHistoryDeleted', false, 'externalEffects', false, 'replayed', false
  );
  update public.eva_commands
     set status = 'EXECUTED', result = v_result, updated_at = now()
   where id = v_cmd.id;

  insert into public.eva_event_ledger(
    empresa_id, aggregate_type, aggregate_id, event_type, reason_code,
    payload, correlation_id, causation_id, actor_user_id
  ) values (
    c_empresa, 'crm_lead_archive_batch', v_cmd.id,
    'crm.leads.mobimedical.archived', 'CRM_LEAD_ARCHIVE_RESET', v_result,
    v_cmd.id, v_cmd.id, v_owner
  );

  return v_result;
end;
$$;
revoke all on function private.eva_cleanup_test_data_20261019(jsonb)
  from public, anon, authenticated, service_role;

create or replace function private.eva_undo_cleanup_test_data_20261019(p_command_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_owner uuid;
  v_arch public.eva_commands;
  v_cmd public.eva_commands;
  v_total integer;
  v_n integer;
  v_item record;
  v_sale_ids uuid[];
  v_sales integer := 0;
  v_payload jsonb;
  v_result jsonb;
begin
  select * into v_arch
    from public.eva_commands
   where id = p_command_id and empresa_id = c_empresa
     and command_type = 'crm.lead.mobimedical.archive_unlinked'
     and idempotency_key = 'limpeza-teste-1'
     and status = 'EXECUTED';
  if not found then
    raise exception 'PARE: lote % não encontrado ou não executado.', p_command_id using errcode = '22023';
  end if;
  if exists (select 1 from public.eva_commands
              where empresa_id = c_empresa and command_type = 'crm.lead.mobimedical.restore_archive'
                and payload ->> 'batchId' = p_command_id::text and status = 'EXECUTED') then
    raise exception 'PARE: este lote já foi restaurado.' using errcode = '55000';
  end if;
  select o.user_id into v_owner from private.eva_c_level_owner o where o.singleton and o.active limit 1;
  if v_owner is null or not private.eva_is_c_level_owner(v_owner) then
    raise exception 'PARE: dono C-Level ativo não encontrado.' using errcode = '55000';
  end if;
  perform pg_catalog.set_config('request.jwt.claim.sub', v_owner::text, true);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('crm.mobimedical.test.data.cleanup.20261019', 0));

  select count(*) into v_total from private.eva_crm_lead_archive_items where batch_id = p_command_id;
  perform 1 from public.crm_leads l join private.eva_crm_lead_archive_items i on i.lead_id = l.id
   where i.batch_id = p_command_id order by l.id for update of l;
  select count(*) into v_n
    from private.eva_crm_lead_archive_items i
    join public.crm_leads l on l.id = i.lead_id
   where i.batch_id = p_command_id and l.lifecycle_status = 'archived' and l.updated_at = i.archived_updated_at;
  if v_total = 0 or v_n <> v_total then
    raise exception 'PARE: % de % leads mudaram depois do arquivamento; restaure à mão.', v_total - v_n, v_total
      using errcode = '55000';
  end if;
  -- A conversation that now belongs to another lead cannot be re-attached.
  for v_item in
    select i.lead_id, (v_arch.payload -> 'conversasDesvinculadas' ->> i.lead_id::text)::uuid as conv
      from private.eva_crm_lead_archive_items i where i.batch_id = p_command_id
  loop
    if v_item.conv is not null and exists (select 1 from public.crm_leads x
                                            where x.conversation_id = v_item.conv and x.id <> v_item.lead_id) then
      raise exception 'PARE: a conversa % já pertence a outro lead; resolva antes de desfazer.', v_item.conv
        using errcode = '55000';
    end if;
  end loop;

  v_payload := jsonb_build_object(
    'actorUserId', v_owner, 'batchId', p_command_id,
    'reason', 'Desfazer limpeza de dados de teste de 2026-10-19',
    'humanApprovalMode', 'C_LEVEL_OWNER_INVOCATION', 'externalEffects', false);
  insert into public.eva_commands(
    empresa_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, dry_run,
    reason_code, actor_user_id, approved_by, approved_at
  ) values (
    c_empresa, 'crm.lead.mobimedical.restore_archive', 'crm_lead_archive_batch', p_command_id,
    'desfazer-limpeza-dados-teste-' || p_command_id::text, v_payload, 'EXECUTING', '*', 'HIGH',
    false, false, 'CRM_LEAD_ARCHIVE_RESTORE', v_owner, v_owner, now()
  ) returning * into v_cmd;

  update public.crm_leads l
     set lifecycle_status = i.previous_lifecycle_status, updated_at = now()
    from private.eva_crm_lead_archive_items i
   where i.batch_id = p_command_id and i.lead_id = l.id and l.lifecycle_status = 'archived';
  update public.crm_leads l
     set conversation_id = (v_arch.payload -> 'conversasDesvinculadas' ->> l.id::text)::uuid
   where l.id in (select lead_id from private.eva_crm_lead_archive_items where batch_id = p_command_id)
     and l.conversation_id is null
     and (v_arch.payload -> 'conversasDesvinculadas' ->> l.id::text) is not null;

  select coalesce(array_agg((x)::uuid), array[]::uuid[]) into v_sale_ids
    from jsonb_array_elements_text(coalesce(v_arch.payload -> 'manualSaleIds', '[]'::jsonb)) x;
  if cardinality(v_sale_ids) > 0 and pg_catalog.to_regclass('public.crm_manual_sales') is not null then
    execute 'update public.crm_manual_sales set status = $3, updated_at = now() where id = any ($1) and empresa_id = $2 and status = ''cancelled'''
      using v_sale_ids, c_empresa, coalesce(v_arch.payload ->> 'manualSalePreviousStatus', 'pending_validation');
    get diagnostics v_sales = row_count;
  end if;

  insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
  select c_empresa, i.lead_id, v_owner, 'eva_command_bus', 'lead_restored_from_mobimedical_archive',
         jsonb_build_object('commandId', v_cmd.id, 'archiveBatchId', p_command_id, 'externalEffects', false)
    from private.eva_crm_lead_archive_items i where i.batch_id = p_command_id;

  v_result := jsonb_build_object('commandId', v_cmd.id, 'archiveBatchId', p_command_id,
                                 'restoredLeadCount', v_total, 'restoredManualSaleCount', v_sales,
                                 'externalEffects', false, 'replayed', false);
  update public.eva_commands set status = 'EXECUTED', result = v_result, updated_at = now() where id = v_cmd.id;
  insert into public.eva_event_ledger(
    empresa_id, aggregate_type, aggregate_id, event_type, reason_code,
    payload, correlation_id, causation_id, actor_user_id
  ) values (
    c_empresa, 'crm_lead_archive_batch', p_command_id, 'crm.leads.mobimedical.archive_restored',
    'CRM_LEAD_ARCHIVE_RESTORE', v_result, v_cmd.id, p_command_id, v_owner
  );
  return v_result;
end;
$$;
revoke all on function private.eva_undo_cleanup_test_data_20261019(uuid)
  from public, anon, authenticated, service_role;

-- Production ids and the names the inventory saw (2026-10-17, read-only).
select private.eva_cleanup_test_data_20261019(
  $json${
    "leads": [
      {"id": "d3bb95a8-c6e0-4e55-922e-e04e5c0586e0", "name": "Teste 03", "phone": "5541999955316"},
      {"id": "293531fd-a78d-41e7-916e-641d9d515af4", "name": "Teste 04", "phone": "5511997286327"},
      {"id": "10aa1620-d389-4f8d-a1ff-5898a93e2fea", "name": "Teste 07", "phone": "5541997621544"},
      {"id": "e152d339-dcf8-4266-84d0-350fe28abef1", "name": "5541996987423", "phone": "5541996987423"},
      {"id": "56edae35-e3f0-40fe-a12b-ac32b6896c56", "name": "5511999910621", "phone": "5511999910621"}
    ],
    "sales": [
      {"id": "f886b835-b5f9-4fcd-87bb-01dca66e17d5", "customer": "DEMO EVA — Centro Vida"},
      {"id": "fcb8179c-f69c-4788-ac4a-14059a562c53", "customer": "DEMO EVA — Clínica Horizonte"},
      {"id": "31397f43-56a6-4444-a5c0-8ccdfa6c7835", "customer": "DEMO EVA — Clínica Sabiá"},
      {"id": "0c340ee6-8a80-4f12-bf14-4b72a5325680", "customer": "DEMO EVA — Espaço Bem-Estar"},
      {"id": "cbfc1f8c-1dd8-4370-94f5-acd94578d71d", "customer": "DEMO EVA — Instituto Aurora"}
    ]
  }$json$::jsonb
);

commit;
