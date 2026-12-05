-- NFS-e direto no Emissor Nacional (Sefin Nacional / ADN), sem intermediária.
--
-- O Emissor Nacional entra como SEGUNDO provedor da NFS-e, escolhido por empresa em
-- eva_nfse_settings.provider. A BrasilNFe continua o padrão e funciona igual. Reaproveita a
-- fila (eva_nfse_invoices), a configuração (eva_nfse_settings), os arquivos (eva_nfse_files), a
-- flag eva.nfse_emission (a mesma, por empresa, que continua DESLIGADA) e as RPCs do worker.
-- O runner novo (worker Bun) só roda com EVA_NFSE_DIRECT_ENABLED=true; nada aqui liga runtime.
--
-- * eva_nfse_settings ganha provider, código de tributação nacional (6 dígitos) e NBS (9 dígitos).
-- * eva_nfse_invoices ganha chave_acesso (50 caracteres, 0-9 e A-Z), dps_id (id da DPS) e provider
--   (qual provedor trata ESTA nota). O provider vem de eva_nfse_settings no enfileiramento
--   (eva_nfse_sweep) e o claim filtra por ele: trocar a configuração depois não muda o provedor
--   de nota em andamento. Notas existentes ficam BRASILNFE pelo default.
--   Trigger em eva_nfse_settings recusa trocar provedor, CNPJ ou município com nota em andamento;
--   o claim grava o id da DPS (Emissor Nacional) antes do envio.
-- * private.eva_nfse_certificates: só os ids do Vault do certificado A1 (.pfx e senha) por empresa,
--   mais titular e validade lidos pelo worker. O pfx e a senha ficam SÓ no Supabase Vault: nunca
--   em coluna legível, retorno de tela, log ou registro de eventos.
-- * eva_nfse_set_certificate (tela, finance.management.manage), eva_nfse_certificate_status (tela,
--   finance.management.read), eva_nfse_certificate_runtime e eva_nfse_certificate_report (só
--   service_role, para o worker).
-- * eva_nfse_claim ganha p_provider (default 'BRASILNFE': a chamada atual da Edge, só com p_limit,
--   continua igual) e devolve provider, accessKey, dpsId, emitente e os códigos nacionais.
-- * eva_nfse_report grava accessKey e dpsId quando vierem (chave repetida em outra nota vira
--   reason_code 'chave_duplicada', sem derrubar o report); eva_nfse_overview os mostra na lista.
--
-- Só aditiva. A troca de assinatura do eva_nfse_claim (drop + create com o parâmetro novo com
-- default) mantém a chamada atual; as demais funções são create or replace com a mesma assinatura.
begin;

-- ── Colunas novas ────────────────────────────────────────────────────────────────────────
alter table public.eva_nfse_settings
  add column if not exists provider text not null default 'BRASILNFE'
    check (provider in ('BRASILNFE', 'EMISSOR_NACIONAL')),
  add column if not exists codigo_tributacao_nacional text
    check (codigo_tributacao_nacional is null or codigo_tributacao_nacional ~ '^[0-9]{6}$'),
  add column if not exists codigo_nbs text
    check (codigo_nbs is null or codigo_nbs ~ '^[0-9]{9}$');

alter table public.eva_nfse_invoices
  add column if not exists provider text not null default 'BRASILNFE'
    check (provider in ('BRASILNFE', 'EMISSOR_NACIONAL')),
  add column if not exists chave_acesso text
    check (chave_acesso is null or chave_acesso ~ '^[0-9A-Z]{50}$'),
  add column if not exists dps_id text
    check (dps_id is null or char_length(dps_id) <= 60);
-- Uma chave de acesso pertence a uma nota só.
create unique index if not exists eva_nfse_invoices_chave_acesso_uidx
  on public.eva_nfse_invoices (chave_acesso) where chave_acesso is not null;

-- ── Certificado A1 por empresa: só ids do Vault ──────────────────────────────────────────
create table if not exists private.eva_nfse_certificates (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  pfx_secret_id uuid not null,
  password_secret_id uuid not null,
  subject text check (subject is null or char_length(subject) <= 300),
  expires_at timestamptz,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null
);
alter table private.eva_nfse_certificates enable row level security;
alter table private.eva_nfse_certificates force row level security;
revoke all on table private.eva_nfse_certificates from public, anon, authenticated, service_role;
drop policy if exists eva_nfse_certificates_deny_all on private.eva_nfse_certificates;
create policy eva_nfse_certificates_deny_all on private.eva_nfse_certificates
  as restrictive for all to public using (false) with check (false);
comment on table private.eva_nfse_certificates is
  'Ids do Vault do certificado A1 (pfx e senha) da NFS-e por empresa, titular e validade. O conteúdo fica só no Vault.';
-- Um segredo do Vault pertence a uma empresa só.
create unique index if not exists eva_nfse_certificates_pfx_secret_uidx
  on private.eva_nfse_certificates (pfx_secret_id);
create unique index if not exists eva_nfse_certificates_password_secret_uidx
  on private.eva_nfse_certificates (password_secret_id);

-- Apagar o certificado (ou a empresa, pelo cascade) apaga os 2 segredos do Vault: nunca fica
-- pfx nem senha órfãos. SECURITY DEFINER (justificativa): só o dono do schema apaga em
-- vault.secrets; é função de trigger (não pode ser chamada por RPC) e só apaga os ids da linha.
create or replace function private.eva_nfse_certificates_purge_vault()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from vault.secrets vs where vs.id in (old.pfx_secret_id, old.password_secret_id);
  return old;
end; $$;
revoke all on function private.eva_nfse_certificates_purge_vault() from public, anon, authenticated;
drop trigger if exists eva_nfse_certificates_purge_vault on private.eva_nfse_certificates;
create trigger eva_nfse_certificates_purge_vault
  after delete on private.eva_nfse_certificates
  for each row execute function private.eva_nfse_certificates_purge_vault();

-- ── Tela: enviar o certificado ───────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): cria e atualiza os segredos do certificado no Supabase Vault
-- e grava os ids em private.eva_nfse_certificates, que o navegador não acessa. Exige
-- finance.management.manage da empresa no próprio corpo; nunca devolve o pfx nem a senha.
create or replace function public.eva_nfse_set_certificate(p_empresa_id uuid, p_pfx_base64 text, p_password text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_pfx text := regexp_replace(coalesce(p_pfx_base64, ''), '[[:space:]]', '', 'g');
  v_password text := coalesce(p_password, '');
  v_bytes bytea;
  v_row private.eva_nfse_certificates;
  v_pfx_id uuid;
  v_password_id uuid;
  v_pfx_name text;
  v_password_name text;
  v_now timestamptz := pg_catalog.now();
begin
  if p_empresa_id is null then
    raise exception 'nfse_certificate_invalid_input' using errcode = '22023';
  end if;
  if v_user is null or not private.eva_has_capability(p_empresa_id, 'finance.management.manage', v_user) then
    raise exception 'Sem permissão para enviar o certificado' using errcode = '42501';
  end if;
  -- 20 KB decodificados cabem em ~27.400 caracteres de base64.
  if char_length(v_pfx) < 100 or char_length(v_pfx) > 27400 or v_pfx !~ '^[A-Za-z0-9+/]+={0,2}$' then
    raise exception 'nfse_certificate_invalid_file' using errcode = '22023';
  end if;
  begin
    v_bytes := pg_catalog.decode(v_pfx, 'base64');
  exception when others then
    raise exception 'nfse_certificate_invalid_file' using errcode = '22023';
  end;
  -- PKCS#12 é DER: começa por SEQUENCE (0x30).
  if octet_length(v_bytes) < 64 or octet_length(v_bytes) > 20480 or get_byte(v_bytes, 0) <> 48 then
    raise exception 'nfse_certificate_invalid_file' using errcode = '22023';
  end if;
  if char_length(v_password) < 1 or char_length(v_password) > 256 or v_password ~ '[[:cntrl:]]' then
    raise exception 'nfse_certificate_invalid_password' using errcode = '22023';
  end if;

  v_pfx_name := 'eva_nfse/' || p_empresa_id::text || '/pfx';
  v_password_name := 'eva_nfse/' || p_empresa_id::text || '/password';

  select * into v_row from private.eva_nfse_certificates c where c.empresa_id = p_empresa_id for update;
  v_pfx_id := v_row.pfx_secret_id;
  v_password_id := v_row.password_secret_id;
  -- Sem linha (primeiro envio): reaproveita um segredo com o mesmo nome, se já existir.
  if v_pfx_id is null then
    select vs.id into v_pfx_id from vault.secrets vs where vs.name = v_pfx_name;
  end if;
  if v_password_id is null then
    select vs.id into v_password_id from vault.secrets vs where vs.name = v_password_name;
  end if;

  if v_pfx_id is null then
    v_pfx_id := vault.create_secret(v_pfx, v_pfx_name, 'Eva: certificado A1 da NFS-e (pfx em base64)');
  else
    perform vault.update_secret(v_pfx_id, v_pfx);
  end if;
  if v_password_id is null then
    v_password_id := vault.create_secret(v_password, v_password_name, 'Eva: senha do certificado A1 da NFS-e');
  else
    perform vault.update_secret(v_password_id, v_password);
  end if;

  -- Titular e validade são zerados: o worker lê o pfx novo e grava (eva_nfse_certificate_report).
  insert into private.eva_nfse_certificates(empresa_id, pfx_secret_id, password_secret_id, subject,
    expires_at, updated_at, updated_by)
  values (p_empresa_id, v_pfx_id, v_password_id, null, null, v_now, v_user)
  on conflict (empresa_id) do update set
    pfx_secret_id = excluded.pfx_secret_id, password_secret_id = excluded.password_secret_id,
    subject = null, expires_at = null, updated_at = excluded.updated_at, updated_by = excluded.updated_by;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'finance.nfse_certificate', p_empresa_id, 'finance.nfse.certificate_set', 'FINANCE_CONTROL',
    jsonb_build_object('empresaId', p_empresa_id), v_user);

  return jsonb_build_object('ok', true, 'updatedAt', v_now);
end; $$;
revoke all on function public.eva_nfse_set_certificate(uuid, text, text) from public, anon;
grant execute on function public.eva_nfse_set_certificate(uuid, text, text) to authenticated, service_role;

-- ── Tela: estado do certificado (sem conteúdo) ───────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê titular e validade em private.eva_nfse_certificates, que o
-- navegador não acessa; exige finance.management.read da empresa e nunca devolve os ids do Vault.
create or replace function public.eva_nfse_certificate_status(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_row private.eva_nfse_certificates;
begin
  if p_empresa_id is null then
    raise exception 'nfse_certificate_invalid_input' using errcode = '22023';
  end if;
  if auth.role() is distinct from 'service_role'
     and (v_user is null or not private.eva_has_capability(p_empresa_id, 'finance.management.read', v_user)) then
    raise exception 'Sem acesso financeiro' using errcode = '42501';
  end if;
  select * into v_row from private.eva_nfse_certificates c where c.empresa_id = p_empresa_id;
  return jsonb_build_object(
    'configured', v_row.empresa_id is not null,
    'subject', v_row.subject, 'expiresAt', v_row.expires_at, 'updatedAt', v_row.updated_at);
end; $$;
revoke all on function public.eva_nfse_certificate_status(uuid) from public, anon;
grant execute on function public.eva_nfse_certificate_status(uuid) to authenticated, service_role;

-- ── Worker: certificado em claro, só em memória ──────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê o pfx e a senha decifrados do Supabase Vault para o worker
-- assinar e abrir o mTLS. Só service_role executa (GRANT e checagem no corpo).
create or replace function public.eva_nfse_certificate_runtime(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_row private.eva_nfse_certificates;
  v_pfx text;
  v_password text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_row from private.eva_nfse_certificates c where c.empresa_id = p_empresa_id;
  if v_row.empresa_id is null then
    raise exception 'nfse_certificate_not_configured' using errcode = 'P0002';
  end if;
  select ds.decrypted_secret into v_pfx from vault.decrypted_secrets ds where ds.id = v_row.pfx_secret_id;
  select ds.decrypted_secret into v_password from vault.decrypted_secrets ds where ds.id = v_row.password_secret_id;
  if v_pfx is null or v_password is null then
    raise exception 'nfse_certificate_not_configured' using errcode = 'P0002';
  end if;
  return jsonb_build_object('pfxBase64', v_pfx, 'password', v_password);
end; $$;
revoke all on function public.eva_nfse_certificate_runtime(uuid) from public, anon, authenticated;
grant execute on function public.eva_nfse_certificate_runtime(uuid) to service_role;

-- SECURITY DEFINER (justificativa): o worker grava titular e validade lidos do pfx em
-- private.eva_nfse_certificates, sem escrita direta na tabela; só service_role executa.
create or replace function public.eva_nfse_certificate_report(p_empresa_id uuid, p_subject text, p_expires_at timestamptz)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_rows integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_expires_at is null then
    raise exception 'nfse_certificate_invalid_input' using errcode = '22023';
  end if;
  update private.eva_nfse_certificates
     set subject = nullif(left(regexp_replace(btrim(coalesce(p_subject, '')), '[[:cntrl:]]', '', 'g'), 300), ''),
         expires_at = p_expires_at
   where empresa_id = p_empresa_id;
  get diagnostics v_rows = row_count;
  if v_rows = 0 then
    raise exception 'nfse_certificate_not_configured' using errcode = 'P0002';
  end if;
  return jsonb_build_object('ok', true);
end; $$;
revoke all on function public.eva_nfse_certificate_report(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function public.eva_nfse_certificate_report(uuid, text, timestamptz) to service_role;

-- ── Fila: o provedor da nota é fixado no enfileiramento ──────────────────────────────────
-- Mesmo corpo da versão de 20261026650000 (cancelamento direto, pedido de cancelamento e filtro
-- do cliente antes do LIMIT preservados); a única mudança é gravar provider = settings.provider
-- na nota nova.
-- SECURITY DEFINER (justificativa): lê pagamentos, contratos e o status do cliente de todas as
-- empresas e grava a fila, como a versão anterior; só service_role executa e o corpo recusa
-- qualquer outro papel.
create or replace function public.eva_nfse_sweep(p_limit integer default 50)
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
    -- Pagamentos confirmados do Asaas, ainda sem nota, de quem paga e valor maior que zero.
    -- O filtro do cliente vem antes do LIMIT: um pagamento que não gera nota não ocupa a vez.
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
         and private.eva_nfse_payer_eligible(p.empresa_id, coalesce(c.source_lead_id, cu.source_lead_id))
       order by p.paid_at
       limit p_limit
    loop
      v_doc := regexp_replace(coalesce(r.document, ''), '[^0-9]', '', 'g');
      insert into public.eva_nfse_invoices(
        empresa_id, payment_id, contract_id, client_id, serie_rps, ambiente, amount_cents,
        competence_date, tomador_name, tomador_doc_masked, provider)
      values (
        r.empresa_id, r.payment_id, r.contract_id, r.lead_id, s.serie_rps, s.ambiente, r.amount_cents,
        (r.paid_at at time zone 'America/Sao_Paulo')::date, left(r.legal_name, 200),
        private.eva_nfse_mask_document(v_doc), s.provider)
      on conflict (payment_id) do nothing;
      get diagnostics v_rows = row_count;
      v_enqueued := v_enqueued + v_rows;
    end loop;
  end loop;

  -- Estorno ou cancelamento do pagamento: nota nunca emitida (e fora de voo) vira CANCELADA;
  -- nota emitida (ou com resposta ainda desconhecida) ganha pedido de cancelamento.
  update public.eva_nfse_invoices n
     set status = 'CANCELADA', phase = 'CONCLUIDA', cancelled_at = pg_catalog.now(),
         reason_code = 'pagamento_estornado',
         reason_message = 'Pagamento estornado ou cancelado antes da emissão da nota.',
         updated_at = pg_catalog.now()
    from public.eva_finance_payments p
   where p.id = n.payment_id
     and p.status in ('refunded', 'chargeback', 'cancelled')
     and n.status in ('PENDENTE', 'ERRO')
     and n.phase = 'EMITIR'
     -- Reservada e sem resultado gravado, a nota pode existir no provedor: em voo, o resultado
     -- decide; claim antigo vai para consulta no passo abaixo. Só cancela direto o que nunca saiu.
     and n.claimed_at is null;
  get diagnostics v_cancelled_direct = row_count;

  update public.eva_nfse_invoices n
     set cancel_requested_at = pg_catalog.now(),
         phase = case when n.status = 'EMITIDA' then 'CANCELAR'
                      when n.phase = 'EMITIR' then 'CONSULTAR' else n.phase end,
         -- ERRO volta para a fila: a consulta acha a nota (cancela) ou não (encerra).
         status = case when n.status = 'ERRO' then 'PENDENTE' else n.status end,
         next_attempt_at = pg_catalog.now(), attempts = 0, updated_at = pg_catalog.now()
    from public.eva_finance_payments p
   where p.id = n.payment_id
     and p.status in ('refunded', 'chargeback', 'cancelled')
     and n.cancel_requested_at is null
     and (n.status = 'EMITIDA' or (n.status = 'PENDENTE' and n.phase = 'CONSULTAR')
          or (n.status = 'ERRO' and n.phase in ('CONSULTAR', 'CANCELAR'))
          or (n.status = 'PENDENTE' and n.phase = 'EMITIR' and n.claimed_at is not null
              and n.claimed_at < pg_catalog.now() - interval '10 minutes'));
  get diagnostics v_cancel_requested = row_count;

  return jsonb_build_object('enqueued', v_enqueued, 'cancelRequested', v_cancel_requested,
    'cancelledDirect', v_cancelled_direct);
end; $$;
revoke all on function public.eva_nfse_sweep(integer) from public, anon, authenticated;
grant execute on function public.eva_nfse_sweep(integer) to service_role;

-- ── Worker: claim por provedor ───────────────────────────────────────────────────────────
-- A assinatura ganha p_provider com default: a Edge atual chama só com p_limit e segue igual.
-- O drop evita duas versões (PostgREST não escolhe entre sobrecargas com os mesmos nomes).
drop function if exists public.eva_nfse_claim(integer);
-- SECURITY DEFINER (justificativa): devolve o documento do tomador direto do cadastro
-- financeiro para o provedor, sem gravá-lo na fila; só service_role executa.
create function public.eva_nfse_claim(p_limit integer default 10, p_provider text default 'BRASILNFE')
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
  if p_provider is null or p_provider not in ('BRASILNFE', 'EMISSOR_NACIONAL') then
    raise exception 'nfse_claim_invalid_provider' using errcode = '22023';
  end if;

  for n in
    select * from public.eva_nfse_invoices x
     where (x.status = 'PENDENTE' or (x.status = 'EMITIDA' and x.phase = 'CANCELAR'))
       and x.next_attempt_at <= pg_catalog.now()
       and (x.claimed_at is null or x.claimed_at < pg_catalog.now() - interval '10 minutes')
       and x.provider = p_provider
       and private.eva_patient_plan_flag(x.empresa_id, 'eva.nfse_emission')
       and private.eva_nfse_settings_ready(x.empresa_id)
     order by x.next_attempt_at, x.created_at
     limit p_limit
     for update skip locked
  loop
    -- 20261026650000: EMITIR já reservado sem resultado gravado vira CONSULTAR (nunca duas notas).
    if n.phase = 'EMITIR' and n.claimed_at is not null then
      update public.eva_nfse_invoices set phase = 'CONSULTAR' where id = n.id;
      n.phase := 'CONSULTAR';
    end if;
    select * into s from public.eva_nfse_settings where empresa_id = n.empresa_id;
    -- Emissor Nacional: grava o id da DPS ANTES do envio (mesmo formato de buildDpsId da
    -- open-nfse: DPS + município 7 + '2' + CNPJ 14 + série 5 + nDPS 15). A consulta depois de
    -- timeout usa este id salvo, e não um recalculado da configuração atual (nunca duas notas).
    if n.provider = 'EMISSOR_NACIONAL' and n.phase = 'EMITIR' and n.dps_id is null
       and s.municipio_prestacao_ibge ~ '^[0-9]{7}$' and upper(s.cnpj_prestador) ~ '^[0-9A-Z]{14}$'
       and n.serie_rps ~ '^(?:[0-9]{1,4}|[0-8][0-9]{4})$' and n.rps_number between 1 and 999999999999999 then
      n.dps_id := 'DPS' || s.municipio_prestacao_ibge || '2' || upper(s.cnpj_prestador)
        || lpad(n.serie_rps, 5, '0') || lpad(n.rps_number::text, 15, '0');
      update public.eva_nfse_invoices set dps_id = n.dps_id where id = n.id;
    end if;
    update public.eva_nfse_invoices
       set claimed_at = pg_catalog.now(), attempts = attempts + 1, updated_at = pg_catalog.now()
     where id = n.id;
    v_job := jsonb_build_object(
      'invoiceId', n.id, 'empresaId', n.empresa_id, 'operation', n.phase,
      'attempts', n.attempts + 1, 'rpsNumber', n.rps_number, 'serieRps', n.serie_rps,
      'ambiente', n.ambiente, 'lotCode', n.provider_lot_code, 'invoiceNumber', n.invoice_number,
      'amountCents', n.amount_cents, 'competenceDate', n.competence_date,
      'issueDate', (pg_catalog.now() at time zone 'America/Sao_Paulo')::date,
      'cancelRequested', n.cancel_requested_at is not null,
      'provider', n.provider, 'accessKey', n.chave_acesso, 'dpsId', n.dps_id,
      'emitente', jsonb_build_object(
        'cnpj', s.cnpj_prestador, 'inscricaoMunicipal', s.inscricao_municipal,
        'municipioIbge', s.municipio_prestacao_ibge, 'regime', s.regime_tributario));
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
          'aliquotaIssBps', s.aliquota_iss_bps, 'regime', s.regime_tributario,
          'codigoTributacaoNacional', s.codigo_tributacao_nacional, 'codigoNbs', s.codigo_nbs));
    end if;
    v_jobs := v_jobs || jsonb_build_array(v_job);
  end loop;
  return v_jobs;
end; $$;
revoke all on function public.eva_nfse_claim(integer, text) from public, anon, authenticated;
grant execute on function public.eva_nfse_claim(integer, text) to service_role;

-- ── Worker: resultado de uma tentativa (grava accessKey e dpsId) ─────────────────────────
-- Mesmo corpo de 20261026410000 com o remendo de 20261026650000; no fim, guarda a chave de
-- acesso (50 caracteres, 0-9 e A-Z) e o id da DPS
-- quando vierem válidos. Valor fora do formato é ignorado (não trava o resultado da nota).
-- SECURITY DEFINER (justificativa): grava o resultado na fila, nos arquivos e no registro de
-- eventos sem dar escrita direta ao papel do worker; só service_role executa.
create or replace function public.eva_nfse_report(p_invoice_id uuid, p_outcome text, p_data jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  n public.eva_nfse_invoices;
  v_prov bigint;
  v_max constant integer := 10;
  v_code text := nullif(left(coalesce(p_data ->> 'reasonCode', ''), 80), '');
  v_msg text := nullif(left(regexp_replace(coalesce(p_data ->> 'reasonMessage', ''), '[0-9]{6,}', '***', 'g'), 240), '');
  v_event text;
  v_access_key text := case when (p_data ->> 'accessKey') ~ '^[0-9A-Z]{50}$' then p_data ->> 'accessKey' end;
  v_dps_id text := case when (p_data ->> 'dpsId') ~ '^[A-Za-z0-9]{1,60}$' then p_data ->> 'dpsId' end;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if v_code is not null and v_code !~ '^[a-z0-9_]{1,80}$' then v_code := 'erro_do_provedor'; end if;
  select * into n from public.eva_nfse_invoices where id = p_invoice_id for update;
  if not found then raise exception 'nfse_invoice_not_found' using errcode = 'P0002'; end if;

  -- 20261026650000: ISSUED de nota cujo pagamento foi estornado em voo vai para cancelamento.
  if p_outcome = 'ISSUED' and n.cancel_requested_at is null and (n.status = 'CANCELADA' or exists(
       select 1 from public.eva_finance_payments p where p.id = n.payment_id
          and p.status in ('refunded', 'chargeback', 'cancelled'))) then
    update public.eva_nfse_invoices set cancel_requested_at = pg_catalog.now(), cancelled_at = null,
        reason_code = null, reason_message = null
      where id = n.id;
    n.cancel_requested_at := pg_catalog.now();
  end if;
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

  -- Emissor Nacional: chave de acesso e id da DPS, quando vierem.
  if v_access_key is not null or v_dps_id is not null then
    begin
      update public.eva_nfse_invoices set
          chave_acesso = coalesce(v_access_key, chave_acesso),
          dps_id = coalesce(v_dps_id, dps_id)
        where id = n.id;
    exception when unique_violation then
      -- A chave já pertence a outra nota: não derruba o report (o resultado acima fica gravado).
      -- Marca o motivo para conferência e guarda só o id da DPS.
      update public.eva_nfse_invoices set
          dps_id = coalesce(v_dps_id, dps_id),
          reason_code = 'chave_duplicada',
          reason_message = 'A chave de acesso informada já pertence a outra nota. Confira a nota no Emissor Nacional.'
        where id = n.id;
      v_code := 'chave_duplicada';
    end;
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

-- ── Tela: visão geral com chave de acesso ────────────────────────────────────────────────
-- Mesmo corpo de 20261026410000, mais accessKey e dpsId em cada nota. As colunas novas da
-- configuração (provider, códigos nacionais) já saem em settings; os ids do Vault não estão lá.
-- SECURITY DEFINER (justificativa): lê a flag (schema private, sem acesso do navegador) e
-- monta a lista; checa a capacidade financeira e filtra por empresa no próprio corpo.
create or replace function public.eva_nfse_overview(p_empresa_id uuid, p_status text default null, p_limit integer default 100)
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
        'accessKey', n.chave_acesso, 'dpsId', n.dps_id,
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

-- ── Trava: provedor, CNPJ e município não mudam com nota em andamento ────────────────────
-- Nota PENDENTE, em consulta ou em cancelamento depende do provedor, do CNPJ e do município
-- da configuração (id da DPS e emitente). Trocar agora deixaria uma nota possivelmente já
-- emitida sem quem a consulte (nota duplicada ou cancelamento falso). Trigger BEFORE UPDATE
-- para valer no RPC eva_nfse_settings_save e no UPDATE direto (authenticated tem UPDATE pela RLS).
-- SECURITY DEFINER (justificativa): precisa ver todas as notas da empresa, sem depender da RLS
-- de leitura de quem salva; é função de trigger (não pode ser chamada por RPC) e só lê.
create or replace function private.eva_nfse_settings_lock_in_flight()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (new.provider is distinct from old.provider
      or new.cnpj_prestador is distinct from old.cnpj_prestador
      or new.municipio_prestacao_ibge is distinct from old.municipio_prestacao_ibge)
     and exists (
       select 1 from public.eva_nfse_invoices i
        where i.empresa_id = old.empresa_id
          and (i.status = 'PENDENTE' or i.phase in ('CONSULTAR', 'CANCELAR'))
          and i.status <> 'CANCELADA') then
    raise exception 'Não é possível trocar o provedor, o CNPJ ou o município da NFS-e enquanto houver nota pendente, em consulta ou em cancelamento. Aguarde terminar e tente de novo.'
      using errcode = '22023';
  end if;
  return new;
end; $$;
revoke all on function private.eva_nfse_settings_lock_in_flight() from public, anon, authenticated;

drop trigger if exists eva_nfse_settings_lock_in_flight on public.eva_nfse_settings;
create trigger eva_nfse_settings_lock_in_flight
  before update on public.eva_nfse_settings
  for each row execute function private.eva_nfse_settings_lock_in_flight();

-- ── Tela: salvar configuração com provedor e códigos nacionais ───────────────────────────
-- Mesmo corpo de 20261026410000, mais provider (troca recusada com nota PENDENTE ou em
-- cancelamento), codigoTributacaoNacional e codigoNbs. Chave
-- ausente no JSON mantém o valor salvo (a tela antiga continua funcionando). Emissor Nacional
-- exige série só com números (1 a 5 dígitos).
-- SECURITY INVOKER: a RLS das políticas acima decide quem pode gravar.
create or replace function public.eva_nfse_settings_save(p_empresa_id uuid, p_settings jsonb)
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  v_row public.eva_nfse_settings;
begin
  if p_empresa_id is null or p_settings is null or jsonb_typeof(p_settings) <> 'object' then
    raise exception 'nfse_settings_invalid_input' using errcode = '22023';
  end if;
  -- A trava de provedor, CNPJ e município com nota em andamento fica no trigger
  -- eva_nfse_settings_lock_in_flight (vale também para UPDATE direto na tabela).
  insert into public.eva_nfse_settings as t(
    empresa_id, cnpj_prestador, inscricao_municipal, item_lista_servico, codigo_cnae,
    codigo_tributacao_municipio, municipio_prestacao_ibge, aliquota_iss_bps, regime_tributario,
    service_description, ambiente, serie_rps, emit_from, provider, codigo_tributacao_nacional,
    codigo_nbs, updated_by, updated_at)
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
    coalesce(nullif(upper(btrim(p_settings ->> 'provider')), ''), 'BRASILNFE'),
    nullif(regexp_replace(coalesce(p_settings ->> 'codigoTributacaoNacional', ''), '[^0-9]', '', 'g'), ''),
    nullif(regexp_replace(coalesce(p_settings ->> 'codigoNbs', ''), '[^0-9]', '', 'g'), ''),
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
    provider = case when p_settings ? 'provider' then excluded.provider else t.provider end,
    codigo_tributacao_nacional = case when p_settings ? 'codigoTributacaoNacional'
      then excluded.codigo_tributacao_nacional else t.codigo_tributacao_nacional end,
    codigo_nbs = case when p_settings ? 'codigoNbs' then excluded.codigo_nbs else t.codigo_nbs end,
    updated_by = excluded.updated_by,
    updated_at = excluded.updated_at
  returning * into v_row;
  if v_row.provider = 'EMISSOR_NACIONAL' and v_row.serie_rps !~ '^[0-9]{1,5}$' then
    raise exception 'nfse_settings_serie_numeric' using errcode = '22023';
  end if;
  return to_jsonb(v_row) - 'updated_by';
end; $$;
revoke all on function public.eva_nfse_settings_save(uuid, jsonb) from public, anon;
grant execute on function public.eva_nfse_settings_save(uuid, jsonb) to authenticated, service_role;

notify pgrst, 'reload schema';
commit;
