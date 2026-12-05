-- NFS-e automática pela BrasilNFe: fila idempotente, configuração por empresa e telas.
--
-- Pronta e DESLIGADA. A flag eva.nfse_emission nasce OFF, o worker só roda com
-- EVA_NFSE_WORKER_ENABLED=true no agendador e BRASILNFE_TOKEN no secret da Edge (o dono cola;
-- nada aqui cria ou lê token). Sem flag, sem configuração completa ou sem data de início
-- (emit_from), nenhuma nota é enfileirada nem emitida.
--
-- * public.eva_nfse_settings: dados do prestador por empresa (CNPJ, inscrição municipal,
--   código de serviço, CNAE, alíquota de ISS, regime, descrição do serviço de telemedicina,
--   ambiente de homologação ou produção, data de início).
-- * public.eva_nfse_invoices: uma nota por pagamento (unique payment_id). Status PENDENTE,
--   EMITIDA, ERRO e CANCELADA, número, código de verificação, motivo seguro (sem CPF).
--   O CPF/CNPJ do tomador não é gravado: só a versão mascarada; o documento completo é lido
--   do cadastro financeiro no momento do claim e vai direto ao provedor.
-- * public.eva_nfse_files: PDF e XML devolvidos pelo provedor, para baixar na tela.
-- * eva_nfse_sweep: enfileira pagamentos confirmados do Asaas de cliente PAGANTE (nunca
--   CORTESIA, DEGUSTACAO, DEPENDENTE nem valor zero) e transforma estorno/cancelamento do
--   pagamento em cancelamento da nota. eva_nfse_claim e eva_nfse_report servem o worker.
-- * DRE: a nota emitida se liga à provisão de imposto (20261026170000) só por leitura:
--   guarda quanto está provisionado e NÃO lança nada novo no razão gerencial. O estorno do
--   pagamento continua devolvendo a provisão pelo caminho que já existe.
--
-- Só aditiva. Não altera pagamento, recebível, contrato, razão nem provedor existentes.
begin;

-- dono: Ederson (Diretoria) liga e desliga depois de colar o token e conferir a homologação.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.nfse_emission', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- ── Configuração por empresa ─────────────────────────────────────────────────────────────
create table public.eva_nfse_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  cnpj_prestador text check (cnpj_prestador is null or cnpj_prestador ~ '^[0-9]{14}$'),
  inscricao_municipal text check (inscricao_municipal is null or char_length(inscricao_municipal) between 1 and 30),
  item_lista_servico text check (item_lista_servico is null or item_lista_servico ~ '^[0-9]{4,6}$'),
  codigo_cnae text check (codigo_cnae is null or codigo_cnae ~ '^[0-9]{7}$'),
  codigo_tributacao_municipio text check (codigo_tributacao_municipio is null or char_length(codigo_tributacao_municipio) between 1 and 20),
  municipio_prestacao_ibge text check (municipio_prestacao_ibge is null or municipio_prestacao_ibge ~ '^[0-9]{7}$'),
  aliquota_iss_bps integer check (aliquota_iss_bps is null or aliquota_iss_bps between 0 and 500),
  regime_tributario text check (regime_tributario is null or regime_tributario in
    ('SIMPLES_NACIONAL','MEI','LUCRO_PRESUMIDO','LUCRO_REAL')),
  service_description text not null default 'Serviços de telemedicina: atendimento médico online, plano de assinatura.'
    check (char_length(btrim(service_description)) between 10 and 500),
  ambiente text not null default 'HOMOLOGACAO' check (ambiente in ('HOMOLOGACAO','PRODUCAO')),
  serie_rps text not null default 'A' check (serie_rps ~ '^[A-Z0-9]{1,5}$'),
  emit_from date,
  updated_by uuid,
  updated_at timestamptz not null default now()
);
alter table public.eva_nfse_settings enable row level security;
create policy eva_nfse_settings_read on public.eva_nfse_settings
  for select to authenticated
  using (private.eva_has_capability(empresa_id, 'finance.management.read', (select auth.uid())));
create policy eva_nfse_settings_insert on public.eva_nfse_settings
  for insert to authenticated
  with check (private.eva_has_capability(empresa_id, 'finance.management.manage', (select auth.uid())));
create policy eva_nfse_settings_update on public.eva_nfse_settings
  for update to authenticated
  using (private.eva_has_capability(empresa_id, 'finance.management.manage', (select auth.uid())))
  with check (private.eva_has_capability(empresa_id, 'finance.management.manage', (select auth.uid())));
create policy eva_patient_auth_lock on public.eva_nfse_settings
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_nfse_settings from public, anon;
grant select, insert, update on public.eva_nfse_settings to authenticated;
grant all on public.eva_nfse_settings to service_role;

-- ── Fila de notas: uma por pagamento ─────────────────────────────────────────────────────
create table public.eva_nfse_invoices (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  payment_id uuid not null unique references public.eva_finance_payments(id) on delete restrict,
  contract_id uuid references public.eva_finance_contracts(id) on delete set null,
  client_id uuid,
  rps_number bigint generated always as identity unique,
  serie_rps text not null default 'A',
  ambiente text not null check (ambiente in ('HOMOLOGACAO','PRODUCAO')),
  status text not null default 'PENDENTE' check (status in ('PENDENTE','EMITIDA','ERRO','CANCELADA')),
  phase text not null default 'EMITIR' check (phase in ('EMITIR','CONSULTAR','CANCELAR','CONCLUIDA')),
  amount_cents bigint not null check (amount_cents > 0),
  competence_date date not null,
  tomador_name text check (tomador_name is null or char_length(tomador_name) <= 200),
  tomador_doc_masked text check (tomador_doc_masked is null or char_length(tomador_doc_masked) <= 24),
  invoice_number text check (invoice_number is null or char_length(invoice_number) <= 40),
  verification_code text check (verification_code is null or char_length(verification_code) <= 60),
  link_url text check (link_url is null or link_url ~ '^https://'),
  provider_lot_code text check (provider_lot_code is null or char_length(provider_lot_code) <= 80),
  provider_protocol text check (provider_protocol is null or char_length(provider_protocol) <= 80),
  iss_cents bigint check (iss_cents is null or iss_cents >= 0),
  provision_cents bigint check (provision_cents is null or provision_cents >= 0),
  reason_code text check (reason_code is null or reason_code ~ '^[a-z0-9_]{1,80}$'),
  reason_message text check (reason_message is null or (char_length(reason_message) <= 240
    and reason_message !~ '[0-9]{6,}')),
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  claimed_at timestamptz,
  cancel_requested_at timestamptz,
  issued_at timestamptz,
  cancelled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index eva_nfse_invoices_empresa_created_idx
  on public.eva_nfse_invoices (empresa_id, created_at desc);
create index eva_nfse_invoices_queue_idx
  on public.eva_nfse_invoices (next_attempt_at)
  where status = 'PENDENTE' or (status = 'EMITIDA' and phase = 'CANCELAR');
alter table public.eva_nfse_invoices enable row level security;
create policy eva_nfse_invoices_read on public.eva_nfse_invoices
  for select to authenticated
  using (private.eva_has_capability(empresa_id, 'finance.management.read', (select auth.uid())));
create policy eva_patient_auth_lock on public.eva_nfse_invoices
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_nfse_invoices from public, anon;
grant select on public.eva_nfse_invoices to authenticated;
grant all on public.eva_nfse_invoices to service_role;

-- PDF e XML devolvidos pelo provedor (base64).
create table public.eva_nfse_files (
  invoice_id uuid not null references public.eva_nfse_invoices(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  kind text not null check (kind in ('pdf','xml')),
  content_base64 text not null check (char_length(content_base64) between 1 and 8000000),
  created_at timestamptz not null default now(),
  primary key (invoice_id, kind)
);
alter table public.eva_nfse_files enable row level security;
create policy eva_nfse_files_read on public.eva_nfse_files
  for select to authenticated
  using (private.eva_has_capability(empresa_id, 'finance.management.read', (select auth.uid())));
create policy eva_patient_auth_lock on public.eva_nfse_files
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_nfse_files from public, anon;
grant select on public.eva_nfse_files to authenticated;
grant all on public.eva_nfse_files to service_role;

-- Configuração completa para emitir (CNPJ, inscrição, serviço, CNAE, município, alíquota,
-- regime e data de início). Sem isso nada é enfileirado.
create function private.eva_nfse_settings_ready(p_empresa_id uuid)
returns boolean language sql stable security invoker set search_path = '' as $$
  select coalesce((
    select s.cnpj_prestador is not null and s.inscricao_municipal is not null
       and s.item_lista_servico is not null and s.codigo_cnae is not null
       and s.municipio_prestacao_ibge is not null and s.aliquota_iss_bps is not null
       and s.regime_tributario is not null and s.emit_from is not null
      from public.eva_nfse_settings s where s.empresa_id = p_empresa_id
  ), false);
$$;
revoke all on function private.eva_nfse_settings_ready(uuid) from public, anon, authenticated, service_role;

create function private.eva_nfse_mask_document(p_digits text)
returns text language sql immutable set search_path = '' as $$
  select case length(p_digits)
    when 11 then '***.' || substr(p_digits, 4, 3) || '.' || substr(p_digits, 7, 3) || '-**'
    when 14 then '**.***.' || substr(p_digits, 6, 3) || '/' || substr(p_digits, 9, 4) || '-**'
    else null end;
$$;
revoke all on function private.eva_nfse_mask_document(text) from public, anon, authenticated, service_role;

-- Atraso entre tentativas: 2, 4, 8 ... minutos, no máximo 6 horas.
create function private.eva_nfse_backoff(p_attempts integer)
returns interval language sql immutable set search_path = '' as $$
  select make_interval(mins => least(360, (2 ^ least(greatest(p_attempts, 1), 9))::integer));
$$;
revoke all on function private.eva_nfse_backoff(integer) from public, anon, authenticated, service_role;

-- ── Worker: varredura (enfileira e pede cancelamento) ────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê pagamentos, contratos e o status do cliente de todas as
-- empresas e grava a fila, sem dar acesso direto ao worker; só service_role executa, e o
-- corpo recusa qualquer outro papel.
create function public.eva_nfse_sweep(p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s record;
  r record;
  v_doc text;
  v_enqueued integer := 0;
  v_cancel_requested integer := 0;
  v_cancelled_direct integer := 0;
  v_rows integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'nfse_sweep_invalid_limit' using errcode = '22023';
  end if;

  for s in
    select * from public.eva_nfse_settings
     where emit_from is not null
       and private.eva_nfse_settings_ready(empresa_id)
       and private.eva_patient_plan_flag(empresa_id, 'eva.nfse_emission')
  loop
    -- Pagamentos confirmados do Asaas, ainda sem nota, de cliente PAGANTE e valor maior que zero.
    for r in
      select p.id as payment_id, p.empresa_id, p.amount_cents, p.paid_at,
             c.id as contract_id, coalesce(c.source_lead_id, cu.source_lead_id) as lead_id,
             cu.legal_name, cu.document
        from public.eva_finance_payments p
        join public.eva_finance_installments i on i.id = p.installment_id
        join public.eva_finance_contracts c on c.id = i.contract_id
        join public.eva_finance_customers cu on cu.id = c.customer_id
       where p.empresa_id = s.empresa_id
         and p.provider = 'asaas'
         and p.status = 'confirmed'
         and p.amount_cents > 0
         and p.paid_at >= greatest(
               (s.emit_from::timestamp at time zone 'America/Sao_Paulo'),
               pg_catalog.now() - interval '45 days')
         and not exists (select 1 from public.eva_nfse_invoices n where n.payment_id = p.id)
       order by p.paid_at
       limit p_limit
    loop
      if r.lead_id is null
         or (public.eva_client_status_resolve(r.empresa_id, r.lead_id) ->> 'status') is distinct from 'PAGANTE' then
        continue;
      end if;
      v_doc := regexp_replace(coalesce(r.document, ''), '[^0-9]', '', 'g');
      insert into public.eva_nfse_invoices(
        empresa_id, payment_id, contract_id, client_id, serie_rps, ambiente, amount_cents,
        competence_date, tomador_name, tomador_doc_masked)
      values (
        r.empresa_id, r.payment_id, r.contract_id, r.lead_id, s.serie_rps, s.ambiente, r.amount_cents,
        (r.paid_at at time zone 'America/Sao_Paulo')::date, left(r.legal_name, 200),
        private.eva_nfse_mask_document(v_doc))
      on conflict (payment_id) do nothing;
      get diagnostics v_rows = row_count;
      v_enqueued := v_enqueued + v_rows;
    end loop;
  end loop;

  -- Estorno ou cancelamento do pagamento: nota nunca emitida vira CANCELADA; nota emitida
  -- (ou com resposta ainda desconhecida) ganha pedido de cancelamento.
  update public.eva_nfse_invoices n
     set status = 'CANCELADA', phase = 'CONCLUIDA', cancelled_at = pg_catalog.now(),
         reason_code = 'pagamento_estornado',
         reason_message = 'Pagamento estornado ou cancelado antes da emissão da nota.',
         updated_at = pg_catalog.now()
    from public.eva_finance_payments p
   where p.id = n.payment_id
     and p.status in ('refunded', 'chargeback', 'cancelled')
     and n.status in ('PENDENTE', 'ERRO')
     and n.phase = 'EMITIR';
  get diagnostics v_cancelled_direct = row_count;

  update public.eva_nfse_invoices n
     set cancel_requested_at = pg_catalog.now(),
         phase = case when n.status = 'EMITIDA' then 'CANCELAR' else n.phase end,
         next_attempt_at = pg_catalog.now(), attempts = 0, updated_at = pg_catalog.now()
    from public.eva_finance_payments p
   where p.id = n.payment_id
     and p.status in ('refunded', 'chargeback', 'cancelled')
     and n.cancel_requested_at is null
     and (n.status = 'EMITIDA' or (n.status = 'PENDENTE' and n.phase = 'CONSULTAR')
          or (n.status = 'ERRO' and n.phase in ('CONSULTAR', 'CANCELAR')));
  get diagnostics v_cancel_requested = row_count;

  return jsonb_build_object('enqueued', v_enqueued, 'cancelRequested', v_cancel_requested,
    'cancelledDirect', v_cancelled_direct);
end; $$;
revoke all on function public.eva_nfse_sweep(integer) from public, anon, authenticated;
grant execute on function public.eva_nfse_sweep(integer) to service_role;

-- ── Worker: pega as notas devidas e devolve o necessário para falar com o provedor ───────
-- SECURITY DEFINER (justificativa): devolve o documento do tomador direto do cadastro
-- financeiro para o provedor, sem gravá-lo na fila; só service_role executa.
create function public.eva_nfse_claim(p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  n public.eva_nfse_invoices;
  s public.eva_nfse_settings;
  cu public.eva_finance_customers;
  v_jobs jsonb := '[]'::jsonb;
  v_job jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'nfse_claim_invalid_limit' using errcode = '22023';
  end if;

  for n in
    select * from public.eva_nfse_invoices x
     where (x.status = 'PENDENTE' or (x.status = 'EMITIDA' and x.phase = 'CANCELAR'))
       and x.next_attempt_at <= pg_catalog.now()
       and (x.claimed_at is null or x.claimed_at < pg_catalog.now() - interval '10 minutes')
       and private.eva_patient_plan_flag(x.empresa_id, 'eva.nfse_emission')
       and private.eva_nfse_settings_ready(x.empresa_id)
     order by x.next_attempt_at, x.created_at
     limit p_limit
     for update skip locked
  loop
    select * into s from public.eva_nfse_settings where empresa_id = n.empresa_id;
    update public.eva_nfse_invoices
       set claimed_at = pg_catalog.now(), attempts = attempts + 1, updated_at = pg_catalog.now()
     where id = n.id;
    v_job := jsonb_build_object(
      'invoiceId', n.id, 'empresaId', n.empresa_id, 'operation', n.phase,
      'attempts', n.attempts + 1, 'rpsNumber', n.rps_number, 'serieRps', n.serie_rps,
      'ambiente', n.ambiente, 'lotCode', n.provider_lot_code, 'invoiceNumber', n.invoice_number,
      'amountCents', n.amount_cents, 'competenceDate', n.competence_date,
      'issueDate', (pg_catalog.now() at time zone 'America/Sao_Paulo')::date,
      'cancelRequested', n.cancel_requested_at is not null);
    if n.phase = 'EMITIR' then
      select cu2.* into cu
        from public.eva_finance_payments p
        join public.eva_finance_installments i on i.id = p.installment_id
        join public.eva_finance_contracts c on c.id = i.contract_id
        join public.eva_finance_customers cu2 on cu2.id = c.customer_id
       where p.id = n.payment_id;
      v_job := v_job || jsonb_build_object(
        'tomador', jsonb_build_object(
          'document', regexp_replace(coalesce(cu.document, ''), '[^0-9]', '', 'g'),
          'name', cu.legal_name, 'email', cu.email),
        'service', jsonb_build_object(
          'description', s.service_description, 'itemListaServico', s.item_lista_servico,
          'cnae', s.codigo_cnae, 'codTributacaoMunicipio', s.codigo_tributacao_municipio,
          'municipioPrestacaoIbge', s.municipio_prestacao_ibge,
          'aliquotaIssBps', s.aliquota_iss_bps, 'regime', s.regime_tributario));
    end if;
    v_jobs := v_jobs || jsonb_build_array(v_job);
  end loop;
  return v_jobs;
end; $$;
revoke all on function public.eva_nfse_claim(integer) from public, anon, authenticated;
grant execute on function public.eva_nfse_claim(integer) to service_role;

-- ── Worker: resultado de uma tentativa ───────────────────────────────────────────────────
-- Resultados: ISSUED, AWAITING (prefeitura ainda processa), UNKNOWN (sem resposta; consulta
-- antes de emitir de novo), RETRY, FAILED, CANCELLED, CANCEL_PENDING, NOT_FOUND.
-- SECURITY DEFINER (justificativa): grava o resultado na fila, nos arquivos e no registro de
-- eventos sem dar escrita direta ao papel do worker; só service_role executa.
create function public.eva_nfse_report(p_invoice_id uuid, p_outcome text, p_data jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  n public.eva_nfse_invoices;
  v_prov bigint;
  v_max constant integer := 10;
  v_code text := nullif(left(coalesce(p_data ->> 'reasonCode', ''), 80), '');
  v_msg text := nullif(left(regexp_replace(coalesce(p_data ->> 'reasonMessage', ''), '[0-9]{6,}', '***', 'g'), 240), '');
  v_event text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if v_code is not null and v_code !~ '^[a-z0-9_]{1,80}$' then v_code := 'erro_do_provedor'; end if;
  select * into n from public.eva_nfse_invoices where id = p_invoice_id for update;
  if not found then raise exception 'nfse_invoice_not_found' using errcode = 'P0002'; end if;

  if p_outcome = 'ISSUED' then
    select e.amount_cents - coalesce((
             select sum(x.amount_cents) from private.eva_finance_management_entries x
              where x.empresa_id = e.empresa_id and x.event_key = e.event_key
                and x.line_key = 'tax_provision_release'), 0)
      into v_prov
      from private.eva_finance_management_entries e
      join public.eva_finance_receivables rc on e.event_key = 'receivable:' || rc.id::text
     where rc.payment_id = n.payment_id and e.empresa_id = n.empresa_id and e.line_key = 'tax_provision';
    update public.eva_nfse_invoices set
        status = 'EMITIDA',
        phase = case when cancel_requested_at is not null then 'CANCELAR' else 'CONCLUIDA' end,
        invoice_number = left(p_data ->> 'invoiceNumber', 40),
        verification_code = left(p_data ->> 'verificationCode', 60),
        link_url = case when (p_data ->> 'linkUrl') ~ '^https://' then left(p_data ->> 'linkUrl', 500) end,
        provider_lot_code = coalesce(left(p_data ->> 'lotCode', 80), provider_lot_code),
        iss_cents = (p_data ->> 'issCents')::bigint,
        provision_cents = greatest(coalesce(v_prov, 0), 0),
        issued_at = coalesce(issued_at, pg_catalog.now()),
        reason_code = null, reason_message = null, claimed_at = null,
        next_attempt_at = pg_catalog.now(), updated_at = pg_catalog.now()
      where id = n.id;
    if nullif(p_data ->> 'pdfBase64', '') is not null then
      insert into public.eva_nfse_files(invoice_id, empresa_id, kind, content_base64)
      values (n.id, n.empresa_id, 'pdf', p_data ->> 'pdfBase64')
      on conflict (invoice_id, kind) do update set content_base64 = excluded.content_base64;
    end if;
    if nullif(p_data ->> 'xmlBase64', '') is not null then
      insert into public.eva_nfse_files(invoice_id, empresa_id, kind, content_base64)
      values (n.id, n.empresa_id, 'xml', p_data ->> 'xmlBase64')
      on conflict (invoice_id, kind) do update set content_base64 = excluded.content_base64;
    end if;
    v_event := 'finance.nfse.issued';
  elsif p_outcome in ('AWAITING', 'UNKNOWN') then
    update public.eva_nfse_invoices set
        phase = 'CONSULTAR', provider_lot_code = coalesce(left(p_data ->> 'lotCode', 80), provider_lot_code),
        provider_protocol = coalesce(left(p_data ->> 'protocol', 80), provider_protocol),
        status = case when attempts >= v_max then 'ERRO' else status end,
        reason_code = case when attempts >= v_max then 'prefeitura_sem_resposta' end,
        reason_message = case when attempts >= v_max
          then 'A prefeitura não confirmou a nota no prazo. Confira no provedor e use Reemitir.' end,
        claimed_at = null, next_attempt_at = pg_catalog.now() + private.eva_nfse_backoff(attempts),
        updated_at = pg_catalog.now()
      where id = n.id;
  elsif p_outcome = 'RETRY' then
    update public.eva_nfse_invoices set
        status = case when attempts >= v_max and status = 'PENDENTE' then 'ERRO' else status end,
        reason_code = coalesce(v_code, 'falha_temporaria'), reason_message = v_msg,
        claimed_at = null, next_attempt_at = pg_catalog.now() + private.eva_nfse_backoff(attempts),
        updated_at = pg_catalog.now()
      where id = n.id;
    if n.attempts >= v_max then v_event := 'finance.nfse.failed'; end if;
  elsif p_outcome = 'FAILED' and n.phase = 'CANCELAR' then
    -- A nota existe: o cancelamento recusado não pode escondê-la. Fica EMITIDA, com o motivo, e
    -- tenta de novo em um dia.
    update public.eva_nfse_invoices set
        reason_code = coalesce(v_code, 'cancelamento_recusado'), reason_message = v_msg,
        claimed_at = null, next_attempt_at = pg_catalog.now() + interval '1 day',
        updated_at = pg_catalog.now()
      where id = n.id;
    v_event := 'finance.nfse.failed';
  elsif p_outcome = 'FAILED' then
    update public.eva_nfse_invoices set
        status = 'ERRO', reason_code = coalesce(v_code, 'recusada_pelo_provedor'), reason_message = v_msg,
        claimed_at = null, updated_at = pg_catalog.now()
      where id = n.id;
    v_event := 'finance.nfse.failed';
  elsif p_outcome = 'CANCELLED' then
    update public.eva_nfse_invoices set
        status = 'CANCELADA', phase = 'CONCLUIDA', cancelled_at = pg_catalog.now(),
        reason_code = 'pagamento_estornado',
        reason_message = 'Nota cancelada porque o pagamento foi estornado ou cancelado.',
        claimed_at = null, updated_at = pg_catalog.now()
      where id = n.id;
    v_event := 'finance.nfse.cancelled';
  elsif p_outcome = 'CANCEL_PENDING' then
    update public.eva_nfse_invoices set
        reason_code = coalesce(v_code, 'cancelamento_em_andamento'), reason_message = v_msg,
        claimed_at = null, next_attempt_at = pg_catalog.now() + private.eva_nfse_backoff(attempts),
        updated_at = pg_catalog.now()
      where id = n.id;
  elsif p_outcome = 'NOT_FOUND' then
    update public.eva_nfse_invoices set
        status = case when cancel_requested_at is not null then 'CANCELADA' else status end,
        phase = case when cancel_requested_at is not null then 'CONCLUIDA' else 'EMITIR' end,
        cancelled_at = case when cancel_requested_at is not null then pg_catalog.now() end,
        reason_code = case when cancel_requested_at is not null then 'pagamento_estornado' end,
        reason_message = case when cancel_requested_at is not null
          then 'Pagamento estornado antes de a nota existir no provedor.' end,
        claimed_at = null, next_attempt_at = pg_catalog.now() + interval '5 minutes', updated_at = pg_catalog.now()
      where id = n.id;
  else
    raise exception 'nfse_report_invalid_outcome' using errcode = '22023';
  end if;

  if v_event is not null then
    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
    values (n.empresa_id, 'finance.nfse_invoice', n.id, v_event, 'SYSTEM_RECONCILIATION',
      jsonb_build_object('invoiceId', n.id, 'paymentId', n.payment_id, 'amountCents', n.amount_cents,
        'reasonCode', v_code));
  end if;
  return jsonb_build_object('invoiceId', n.id, 'outcome', p_outcome);
end; $$;
revoke all on function public.eva_nfse_report(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function public.eva_nfse_report(uuid, text, jsonb) to service_role;

-- ── Telas: visão geral, salvar configuração, reemitir, baixar ───────────────────────────
-- SECURITY DEFINER (justificativa): lê a flag (schema private, sem acesso do navegador) e
-- monta a lista; checa a capacidade financeira e filtra por empresa no próprio corpo.
create function public.eva_nfse_overview(p_empresa_id uuid, p_status text default null, p_limit integer default 100)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_invoices jsonb;
  v_summary jsonb;
  v_settings jsonb;
begin
  if p_empresa_id is null or p_limit is null or p_limit not between 1 and 200
     or (p_status is not null and p_status not in ('PENDENTE','EMITIDA','ERRO','CANCELADA')) then
    raise exception 'nfse_overview_invalid_input' using errcode = '22023';
  end if;
  if v_user is null or not private.eva_has_capability(p_empresa_id, 'finance.management.read', v_user) then
    raise exception 'Sem acesso financeiro' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(q.inv order by (q.inv ->> 'createdAt') desc), '[]'::jsonb) into v_invoices
    from (
      select jsonb_build_object(
        'id', n.id, 'status', n.status, 'phase', n.phase, 'amountCents', n.amount_cents,
        'competenceDate', n.competence_date, 'tomadorName', n.tomador_name,
        'tomadorDocMasked', n.tomador_doc_masked, 'invoiceNumber', n.invoice_number,
        'verificationCode', n.verification_code, 'linkUrl', n.link_url,
        'reasonCode', n.reason_code, 'reasonMessage', n.reason_message, 'attempts', n.attempts,
        'issCents', n.iss_cents, 'provisionCents', n.provision_cents, 'ambiente', n.ambiente,
        'issuedAt', n.issued_at, 'cancelledAt', n.cancelled_at, 'createdAt', n.created_at,
        'cancelRequested', n.cancel_requested_at is not null,
        'hasPdf', exists (select 1 from public.eva_nfse_files f where f.invoice_id = n.id and f.kind = 'pdf'),
        'hasXml', exists (select 1 from public.eva_nfse_files f where f.invoice_id = n.id and f.kind = 'xml')
      ) as inv
        from public.eva_nfse_invoices n
       where n.empresa_id = p_empresa_id and (p_status is null or n.status = p_status)
       order by n.created_at desc
       limit p_limit
    ) q;
  select jsonb_build_object(
      'pendente', count(*) filter (where status = 'PENDENTE'),
      'emitida', count(*) filter (where status = 'EMITIDA'),
      'erro', count(*) filter (where status = 'ERRO'),
      'cancelada', count(*) filter (where status = 'CANCELADA'),
      'emittedCents', coalesce(sum(amount_cents) filter (where status = 'EMITIDA'), 0))
    into v_summary
    from public.eva_nfse_invoices where empresa_id = p_empresa_id;
  select to_jsonb(s) - 'updated_by' into v_settings from public.eva_nfse_settings s where s.empresa_id = p_empresa_id;
  return jsonb_build_object(
    'flagEnabled', coalesce(private.eva_patient_plan_flag(p_empresa_id, 'eva.nfse_emission'), false),
    'settingsReady', private.eva_nfse_settings_ready(p_empresa_id),
    'canManage', private.eva_has_capability(p_empresa_id, 'finance.management.manage', v_user),
    'settings', v_settings, 'summary', v_summary, 'invoices', v_invoices);
end; $$;
revoke all on function public.eva_nfse_overview(uuid, text, integer) from public, anon;
grant execute on function public.eva_nfse_overview(uuid, text, integer) to authenticated, service_role;

-- SECURITY INVOKER: a RLS das políticas acima decide quem pode gravar.
create function public.eva_nfse_settings_save(p_empresa_id uuid, p_settings jsonb)
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  v_row public.eva_nfse_settings;
begin
  if p_empresa_id is null or p_settings is null or jsonb_typeof(p_settings) <> 'object' then
    raise exception 'nfse_settings_invalid_input' using errcode = '22023';
  end if;
  insert into public.eva_nfse_settings as t(
    empresa_id, cnpj_prestador, inscricao_municipal, item_lista_servico, codigo_cnae,
    codigo_tributacao_municipio, municipio_prestacao_ibge, aliquota_iss_bps, regime_tributario,
    service_description, ambiente, serie_rps, emit_from, updated_by, updated_at)
  values (
    p_empresa_id,
    nullif(regexp_replace(coalesce(p_settings ->> 'cnpjPrestador', ''), '[^0-9]', '', 'g'), ''),
    nullif(btrim(p_settings ->> 'inscricaoMunicipal'), ''),
    nullif(regexp_replace(coalesce(p_settings ->> 'itemListaServico', ''), '[^0-9]', '', 'g'), ''),
    nullif(regexp_replace(coalesce(p_settings ->> 'codigoCnae', ''), '[^0-9]', '', 'g'), ''),
    nullif(btrim(p_settings ->> 'codigoTributacaoMunicipio'), ''),
    nullif(regexp_replace(coalesce(p_settings ->> 'municipioPrestacaoIbge', ''), '[^0-9]', '', 'g'), ''),
    (p_settings ->> 'aliquotaIssBps')::integer,
    nullif(p_settings ->> 'regimeTributario', ''),
    coalesce(nullif(btrim(p_settings ->> 'serviceDescription'), ''),
      'Serviços de telemedicina: atendimento médico online, plano de assinatura.'),
    coalesce(nullif(p_settings ->> 'ambiente', ''), 'HOMOLOGACAO'),
    coalesce(nullif(upper(btrim(p_settings ->> 'serieRps')), ''), 'A'),
    nullif(p_settings ->> 'emitFrom', '')::date,
    auth.uid(), pg_catalog.now())
  on conflict (empresa_id) do update set
    cnpj_prestador = excluded.cnpj_prestador,
    inscricao_municipal = excluded.inscricao_municipal,
    item_lista_servico = excluded.item_lista_servico,
    codigo_cnae = excluded.codigo_cnae,
    codigo_tributacao_municipio = excluded.codigo_tributacao_municipio,
    municipio_prestacao_ibge = excluded.municipio_prestacao_ibge,
    aliquota_iss_bps = excluded.aliquota_iss_bps,
    regime_tributario = excluded.regime_tributario,
    service_description = excluded.service_description,
    ambiente = excluded.ambiente,
    serie_rps = excluded.serie_rps,
    emit_from = excluded.emit_from,
    updated_by = excluded.updated_by,
    updated_at = excluded.updated_at
  returning * into v_row;
  return to_jsonb(v_row) - 'updated_by';
end; $$;
revoke all on function public.eva_nfse_settings_save(uuid, jsonb) from public, anon;
grant execute on function public.eva_nfse_settings_save(uuid, jsonb) to authenticated, service_role;

-- SECURITY DEFINER (justificativa): muda o estado da fila, que o navegador não escreve direto;
-- exige a capacidade de gerir o financeiro da empresa e só aceita nota em ERRO com pagamento
-- ainda confirmado.
create function public.eva_nfse_retry(p_empresa_id uuid, p_invoice_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  n public.eva_nfse_invoices;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id, 'finance.management.manage', v_user) then
    raise exception 'Sem permissão para reemitir notas' using errcode = '42501';
  end if;
  select * into n from public.eva_nfse_invoices where id = p_invoice_id and empresa_id = p_empresa_id for update;
  if not found then raise exception 'nfse_invoice_not_found' using errcode = 'P0002'; end if;
  if n.status <> 'ERRO' then raise exception 'nfse_retry_only_failed' using errcode = '22023'; end if;
  if not exists (select 1 from public.eva_finance_payments p where p.id = n.payment_id and p.status = 'confirmed') then
    raise exception 'nfse_retry_payment_not_confirmed' using errcode = '22023';
  end if;
  update public.eva_nfse_invoices set
      status = 'PENDENTE', attempts = 0, claimed_at = null, next_attempt_at = pg_catalog.now(),
      reason_code = null, reason_message = null,
      phase = case when phase = 'CONSULTAR' then 'CONSULTAR' else 'EMITIR' end,
      updated_at = pg_catalog.now()
    where id = n.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (n.empresa_id, 'finance.nfse_invoice', n.id, 'finance.nfse.retry_requested', 'FINANCE_CONTROL',
    jsonb_build_object('invoiceId', n.id, 'paymentId', n.payment_id), v_user);
  return jsonb_build_object('invoiceId', n.id, 'status', 'PENDENTE');
end; $$;
revoke all on function public.eva_nfse_retry(uuid, uuid) from public, anon;
grant execute on function public.eva_nfse_retry(uuid, uuid) to authenticated, service_role;

-- SECURITY INVOKER: a política eva_nfse_files_read limita ao financeiro da empresa.
create function public.eva_nfse_file_get(p_empresa_id uuid, p_invoice_id uuid, p_kind text)
returns jsonb language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object('kind', f.kind, 'contentBase64', f.content_base64,
           'fileName', 'nfse-' || coalesce(n.invoice_number, n.rps_number::text) || '.' || f.kind)
    from public.eva_nfse_files f
    join public.eva_nfse_invoices n on n.id = f.invoice_id
   where f.invoice_id = p_invoice_id and f.empresa_id = p_empresa_id and f.kind = p_kind
     and p_kind in ('pdf', 'xml');
$$;
revoke all on function public.eva_nfse_file_get(uuid, uuid, text) from public, anon;
grant execute on function public.eva_nfse_file_get(uuid, uuid, text) to authenticated, service_role;

notify pgrst, 'reload schema';
commit;
