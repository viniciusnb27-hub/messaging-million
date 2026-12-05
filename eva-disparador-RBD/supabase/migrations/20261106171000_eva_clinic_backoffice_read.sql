-- Clínica na EVA, backoffice da Diretoria (somente leitura). Contrato:
-- docs/clinica-gestao/CONTRATO.md; forma no cliente tipado src/lib/eva/clinic-backoffice.ts.
--
-- * Flag eva.clinic_backoffice nasce OFF. Ela decide só a tela: a casca lê a flag; as RPCs não
--   dependem dela, porque já exigem a Diretoria.
-- * Quatro RPCs em public (pendencies, patients, consultations, lsx_health). Nenhuma muda dado.
-- * Sem conteúdo clínico: nada de prontuário, diagnóstico, CID, queixa, conduta, médico,
--   consultation_code, magic_link, safe_error ou evidence. Só status operacional.
-- * CPF sai mascarado (***.***.***-45, como na cortesia) e telefone não sai. Nome que parece telefone vira
--   "Paciente" (crm_leads.contact_name pode guardar o número).
-- * Status do cliente sai de public.eva_client_status. Campo sem fonte vira null.
-- * Dinheiro em centavos; "hoje" em America/Sao_Paulo; limite máximo 200 em toda lista.
--
-- Só aditiva: uma flag e funções novas; nenhuma tabela, coluna ou índice. Nada liga sozinho.
-- Não aplicar em produção sem o dono pedir. Rollback: forward-fix (drop das funções e da flag).

begin;

-- dono: Ederson (Diretoria) liga e desliga, depois de conferir as abas com a operação.
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_backoffice',false)
on conflict(flag_key) do nothing;

-- ---------------------------------------------------------------------------
-- Gate de acesso.
-- ---------------------------------------------------------------------------
-- Mecanismo: private.eva_is_diretoria(empresa, usuário), a definição única de Diretoria
-- (20261028290000): usuário ativo, não banido, membro ativo da empresa e com papel c_level em
-- public.user_roles ou crm_empresa_members. Por passar por private.eva_is_member, a sessão de
-- paciente de quem também é da equipe não entra.
create function private.eva_clinic_backoffice_require(p_empresa uuid)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if auth.uid() is null or p_empresa is null
     or not coalesce(private.eva_is_diretoria(p_empresa, auth.uid()), false) then
    raise exception 'CLINIC-BACKOFFICE-403' using errcode = '42501';
  end if;
end;
$$;

revoke all on function private.eva_clinic_backoffice_require(uuid)
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Apoios (sem EXECUTE para nenhum papel da API; só as RPCs abaixo chamam).
-- ---------------------------------------------------------------------------

-- O produto da clínica da empresa: o mesmo recorte de public.eva_client_status_resolve.
create function private.eva_clinic_backoffice_product(p_empresa uuid)
returns uuid
language sql
stable
set search_path = ''
as $$
  select cfg.product_id
  from public.eva_clinic_product_config cfg
  join public.eva_products p on p.id = cfg.product_id and p.code = 'MOBIMEDICAL'
  where cfg.empresa_id = p_empresa and cfg.provider_key = 'MOBIMEDICAL'
  limit 1;
$$;

revoke all on function private.eva_clinic_backoffice_product(uuid)
  from public, anon, authenticated, service_role;

create function private.eva_clinic_backoffice_uuid(p_value text)
returns uuid
language sql
immutable
set search_path = ''
as $$
  select case when p_value ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
              then p_value::uuid end;
$$;

revoke all on function private.eva_clinic_backoffice_uuid(text)
  from public, anon, authenticated, service_role;

-- Nome para a tela. Sem letra, ou com sequência que parece telefone, não sai.
create function private.eva_clinic_backoffice_label(p_name text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when p_name ~ '[[:alpha:]]' and p_name !~ '[0-9][0-9 ().+-]{6,}[0-9]'
              then btrim(p_name) end;
$$;

revoke all on function private.eva_clinic_backoffice_label(text)
  from public, anon, authenticated, service_role;

-- As mesmas duas fontes de private.eva_clinic_courtesy_cpf_masked: conta do portal e cliente
-- financeiro pessoa física. Fica aqui dentro: quem devolve para a tela é só a máscara abaixo.
create function private.eva_clinic_backoffice_cpf_digits(p_empresa uuid, p_client uuid)
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select ip.cpf_digits
     from public.eva_client_auth_links al
     join public.eva_identity_profiles ip on ip.user_id = al.user_id
     where al.empresa_id = p_empresa and al.client_id = p_client and al.status = 'ACTIVE'
       and ip.cpf_digits ~ '^[0-9]{11}$'
     order by al.created_at desc
     limit 1),
    (select regexp_replace(f.document, '[^0-9]', '', 'g')
     from public.eva_finance_customers f
     where f.empresa_id = p_empresa and f.source_lead_id = p_client and f.person_kind = 'person'
       and regexp_replace(coalesce(f.document, ''), '[^0-9]', '', 'g') ~ '^[0-9]{11}$'
     order by f.created_at desc
     limit 1));
$$;

revoke all on function private.eva_clinic_backoffice_cpf_digits(uuid, uuid)
  from public, anon, authenticated, service_role;

create function private.eva_clinic_backoffice_cpf_masked(p_empresa uuid, p_client uuid)
returns text
language sql
stable
set search_path = ''
as $$
  select '***.***.***-' || right(d.cpf, 2)
  from (select private.eva_clinic_backoffice_cpf_digits(p_empresa, p_client) as cpf) d
  where d.cpf is not null;
$$;

revoke all on function private.eva_clinic_backoffice_cpf_masked(uuid, uuid)
  from public, anon, authenticated, service_role;

-- Horário pedido (data + texto livre) no fuso de São Paulo; texto fora do formato vira null.
create function private.eva_clinic_backoffice_scheduled_for(p_date date, p_time text)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select case when p_time ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$'
              then (p_date + p_time::time) at time zone 'America/Sao_Paulo' end;
$$;

revoke all on function private.eva_clinic_backoffice_scheduled_for(date, text)
  from public, anon, authenticated, service_role;

-- Códigos de conflito da importação que significam cadastro duplicado (mesmo CPF em dois
-- pacientes da LSX, dois vínculos ou duas identidades para o mesmo paciente).
create function private.eva_clinic_backoffice_lsx_duplicate_codes()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array['cpf_on_two_provider_patients', 'client_already_bound', 'binding_ambiguous',
               'identity_ambiguous']::text[];
$$;

revoke all on function private.eva_clinic_backoffice_lsx_duplicate_codes()
  from public, anon, authenticated, service_role;

-- Pendências da Clínica em public.eva_data_quality_issues: título de negócio e atalho.
-- action_href null = atalho para a ficha do cliente, quando ele é conhecido.
-- plan_contract = código financeiro sem produto confiável: só entra se a evidência apontar para
-- um contrato de plano de paciente da clínica.
create function private.eva_clinic_backoffice_issue_catalog()
returns table (issue_code text, title text, action_href text, plan_contract boolean)
language sql
immutable
set search_path = ''
as $$
  values
    ('clinic_session_reconcile_required', 'Sessão sem confirmação da LSX', '/clinica/ajustes', false),
    ('clinic_session_lsx_cancel_required', 'Sessão cancelada para tirar da agenda', '/clinica/ajustes', false),
    ('clinic_session_refund_required', 'Reembolso de sessão a fazer', '/financeiro/operacao/receber', false),
    ('clinic_session_package_reversal_failed', 'Estorno de pacote de sessões sem baixa', '/financeiro/operacao/receber', false),
    ('clinic_paid_consultation_refund_required', 'Reembolso de consulta paga a fazer', '/financeiro/operacao/receber', false),
    ('clinic_degustacao_identity_review', 'Degustação aguardando conferência', null, false),
    ('clinic_courtesy_ending_soon', 'Cortesia perto do fim', null, false),
    ('lsx_suspension_forbidden', 'A LSX recusou a inativação do paciente', '/clinica/lsx', false),
    ('lsx_reactivation_forbidden', 'A LSX recusou a reativação do paciente', '/clinica/lsx', false),
    ('lsx_suspension_manual_review', 'Paciente sem pagamento ainda ativo na LSX', '/clinica/lsx', false),
    ('lsx_status_conflict', 'Situação na LSX diferente da Eva', '/clinica/lsx', false),
    ('lsx_status_unavailable', 'Situação na LSX indisponível', '/clinica/lsx', false),
    ('lsx_sync_retrying', 'Atualização na LSX em nova tentativa', '/clinica/lsx', false),
    ('lsx_phone_invalid', 'Telefone inválido no cadastro da LSX', null, false),
    ('lsx_phone_not_mobile', 'Telefone da LSX não é celular', null, false),
    ('lsx_phone_used_by_other_client', 'Telefone da LSX já usado por outro cliente', null, false),
    ('lsx_email_invalid', 'E-mail inválido no cadastro da LSX', null, false),
    ('lsx_email_used_by_other_client', 'E-mail da LSX já usado por outro cliente', null, false),
    ('lsx_cpf_divergent', 'CPF da LSX diferente do cadastro', null, false),
    ('lsx_cpf_used_by_other_client', 'CPF da LSX já usado por outro cliente', null, false),
    ('lsx_name_divergent', 'Nome da LSX diferente do cadastro', null, false),
    ('withdrawal_refund_required', 'Reembolso de desistência a fazer', '/financeiro/operacao/receber', true),
    ('payment_after_cancellation_refund_required', 'Pagamento depois do cancelamento a devolver', '/financeiro/operacao/receber', true),
    ('asaas_subscription_cancel_review', 'Cancelamento no Asaas sem confirmação', '/financeiro/operacao/contratos', true),
    ('cobranca_cancelamento_revisar', 'Cancelamento por falta de pagamento a revisar', '/financeiro/operacao/contratos', true);
$$;

revoke all on function private.eva_clinic_backoffice_issue_catalog()
  from public, anon, authenticated, service_role;

-- Valor da pendência, das chaves que os gravadores usam. Sem valor na evidência = null.
create function private.eva_clinic_backoffice_issue_cents(p_evidence jsonb)
returns bigint
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    case when p_evidence ->> 'amountCents' ~ '^[0-9]{1,15}$' then (p_evidence ->> 'amountCents')::bigint end,
    case when p_evidence ->> 'totalCents' ~ '^[0-9]{1,15}$' then (p_evidence ->> 'totalCents')::bigint end,
    case when p_evidence ->> 'grossAmountCents' ~ '^[0-9]{1,15}$' then (p_evidence ->> 'grossAmountCents')::bigint end,
    (select sum((x.value ->> 'amountCents')::bigint)::bigint
     from jsonb_array_elements(
       case when jsonb_typeof(p_evidence -> 'payments') = 'array' then p_evidence -> 'payments'
            else '[]'::jsonb end) as x(value)
     where x.value ->> 'amountCents' ~ '^[0-9]{1,15}$'));
$$;

revoke all on function private.eva_clinic_backoffice_issue_cents(jsonb)
  from public, anon, authenticated, service_role;

-- Cliente da pendência, conforme o que cada gravador guarda. Quem chama confere a empresa.
create function private.eva_clinic_backoffice_issue_client(
  p_empresa uuid,
  p_entity_type text,
  p_entity_id uuid,
  p_evidence jsonb
)
returns uuid
language sql
stable
set search_path = ''
as $$
  select coalesce(
    case when p_entity_type in ('clinic.client_status', 'crm_lead') then p_entity_id end,
    private.eva_clinic_backoffice_uuid(p_evidence ->> 'clientId'),
    case p_entity_type
      when 'clinic.financial_reconciliation' then
        (select r.client_id from private.eva_clinic_financial_reconciliations r
         where r.id = p_entity_id and r.empresa_id = p_empresa)
      when 'patient.clinic.consultation' then
        (select k.beneficiary_client_id from private.eva_clinic_paid_consultations k
         where k.id = p_entity_id and k.empresa_id = p_empresa)
      when 'patient.clinic.session_use' then
        (select r.beneficiary_client_id from public.eva_clinic_appointment_requests r
         where r.id = p_entity_id and r.empresa_id = p_empresa)
      when 'patient.clinic.session_package' then
        (select k.holder_client_id from private.eva_clinic_session_packages k
         where k.id = p_entity_id and k.empresa_id = p_empresa)
      when 'patient.clinic.session_ledger' then
        (select k.holder_client_id from private.eva_clinic_session_ledger g
         join private.eva_clinic_session_packages k on k.id = g.package_id
         where g.id = p_entity_id and g.empresa_id = p_empresa)
      when 'patient.clinic.session_installment' then
        (select c.source_lead_id from public.eva_finance_installments n
         join public.eva_finance_contracts c on c.id = n.contract_id
         where n.id = p_entity_id and n.empresa_id = p_empresa)
    end,
    (select c.source_lead_id from public.eva_finance_contracts c
     where c.id = private.eva_clinic_backoffice_uuid(p_evidence ->> 'contractId')
       and c.empresa_id = p_empresa));
$$;

revoke all on function private.eva_clinic_backoffice_issue_client(uuid, text, uuid, jsonb)
  from public, anon, authenticated, service_role;

-- Quem é paciente: cliente da empresa (não arquivado) com vínculo real com a clínica: direito de
-- uso, vínculo na LSX, cortesia, degustação, trial 207, dependente ou plano. Lead sem nada disso
-- fica em Clientes. Sem chamar status: é a base barata que a RPC pagina.
-- p_pattern é um ilike já escapado no nome; p_cpf, 11 dígitos exatos, substitui o nome.
create function private.eva_clinic_backoffice_patient_base(
  p_empresa uuid,
  p_product uuid,
  p_pattern text,
  p_cpf text
)
returns table (client_id uuid, name text)
language sql
stable
set search_path = ''
as $$
  with ids as (
    select e.client_id as id from public.eva_clinic_entitlements e
    where e.empresa_id = p_empresa and e.product_id = p_product
    union
    select b.client_id from public.eva_clinic_provider_bindings b
    where b.empresa_id = p_empresa and b.product_id = p_product
      and b.provider_key = 'MOBIMEDICAL' and b.status <> 'REVOKED'
    union
    select k.client_id from private.eva_clinic_courtesies k
    where k.empresa_id = p_empresa and k.product_id = p_product
    union
    select d.client_id from private.eva_clinic_degustacoes d
    where d.empresa_id = p_empresa and d.product_id = p_product
    union
    select t.client_id from private.eva_clinic_trial_provisionings t
    where t.empresa_id = p_empresa and t.product_id = p_product
    union
    select r.beneficiary_client_id from public.eva_client_relationships r
    where r.empresa_id = p_empresa and r.product_id = p_product
      and r.relationship_type = 'DEPENDENT'
    union
    select c.source_lead_id from private.eva_patient_plan_subscriptions s
    join public.eva_finance_contracts c on c.id = s.contract_id
    where s.empresa_id = p_empresa and s.product_id = p_product and c.source_lead_id is not null
  )
  select l.id, l.contact_name
  from ids i
  join public.crm_leads l on l.id = i.id and l.empresa_id = p_empresa
  where l.lifecycle_status is distinct from 'archived'
    and (p_cpf is not null or p_pattern is null or l.contact_name ilike p_pattern)
    and (p_cpf is null or private.eva_clinic_backoffice_cpf_digits(p_empresa, l.id) = p_cpf);
$$;

revoke all on function private.eva_clinic_backoffice_patient_base(uuid, uuid, text, text)
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- RPCs.
-- ---------------------------------------------------------------------------

-- SECURITY DEFINER (justificativa): lê tabelas do schema private (sincronização e importação da
-- LSX, pacotes de sessão) que o authenticated não alcança. Exige a Diretoria da empresa em
-- private.eva_clinic_backoffice_require antes de qualquer leitura e devolve só título, valor,
-- idade e nome: a evidência da pendência nunca sai daqui.
--
-- Fontes: eva_data_quality_issues OPEN/ACKNOWLEDGED do catálogo acima; sync UNKNOWN em
-- private.eva_clinic_financial_syncs; duplicados em private.eva_clinic_lsx_import_patients.
-- Ordem: severidade, valor (maior primeiro, sem valor por último), idade (mais antiga primeiro).
-- BLOCKING = critical, ERROR = high, o resto = medium. total e by_severity contam tudo; só items
-- obedece ao limite.
create function public.eva_clinic_backoffice_pendencies(p_empresa uuid, p_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 200);
  v_product uuid;
  v_total integer;
  v_by_severity jsonb;
  v_items jsonb;
begin
  perform private.eva_clinic_backoffice_require(p_empresa);
  v_product := private.eva_clinic_backoffice_product(p_empresa);

  with pending as materialized (
    select
      i.id,
      i.issue_code as code,
      c.title,
      c.action_href,
      case i.severity when 'BLOCKING' then 'critical' when 'ERROR' then 'high' else 'medium' end as severity,
      private.eva_clinic_backoffice_issue_cents(i.evidence) as amount_cents,
      i.detected_at as opened_at,
      i.entity_type,
      i.entity_id,
      i.evidence,
      null::uuid as client_id
    from public.eva_data_quality_issues i
    join private.eva_clinic_backoffice_issue_catalog() c on c.issue_code = i.issue_code
    where i.empresa_id = p_empresa
      and i.status in ('OPEN', 'ACKNOWLEDGED')
      and (i.product_id is null or i.product_id is not distinct from v_product)
      and (not c.plan_contract or exists (
        select 1 from private.eva_patient_plan_subscriptions s
        where s.empresa_id = p_empresa and s.product_id = v_product
          and s.contract_id = private.eva_clinic_backoffice_uuid(i.evidence ->> 'contractId')))
    union all
    select
      s.id,
      'lsx_financial_sync_unknown',
      'Atualização na LSX sem resposta',
      '/clinica/lsx',
      'high',
      null::bigint,
      s.created_at,
      'clinic.financial_sync',
      s.id,
      '{}'::jsonb,
      s.client_id
    from private.eva_clinic_financial_syncs s
    where s.empresa_id = p_empresa and s.status = 'UNKNOWN'
    union all
    select
      p.id,
      'lsx_import_duplicate',
      'Cadastro duplicado na LSX',
      '/clinica/lsx',
      'medium',
      null::bigint,
      p.created_at,
      'clinic.lsx_import_patient',
      p.id,
      '{}'::jsonb,
      p.client_id
    from private.eva_clinic_lsx_import_patients p
    where p.empresa_id = p_empresa and p.status = 'CONFLICT'
      and p.conflict_code = any(private.eva_clinic_backoffice_lsx_duplicate_codes())
  ), ranked as (
    select
      r.*,
      row_number() over (
        order by case r.severity when 'critical' then 1 when 'high' then 2 else 3 end,
                 r.amount_cents desc nulls last,
                 r.opened_at,
                 r.id) as rank_no
    from pending r
  )
  select
    count(*)::integer,
    jsonb_build_object(
      'critical', count(*) filter (where r.severity = 'critical'),
      'high', count(*) filter (where r.severity = 'high'),
      'medium', count(*) filter (where r.severity = 'medium')),
    (select coalesce(jsonb_agg(jsonb_build_object(
        'id', p.id,
        'code', p.code,
        'title', p.title,
        'severity', p.severity,
        'client_id', l.id,
        'client_label', case when l.id is not null
          then coalesce(private.eva_clinic_backoffice_label(l.contact_name), 'Paciente') end,
        'amount_cents', p.amount_cents,
        'opened_at', p.opened_at,
        'age_hours', greatest(floor(extract(epoch from now() - p.opened_at) / 3600), 0)::integer,
        'action_href', coalesce(p.action_href,
          case when l.id is not null then '/crm/clientes/' || l.id::text end)
      ) order by p.rank_no), '[]'::jsonb)
     from ranked p
     cross join lateral (
       select coalesce(p.client_id, private.eva_clinic_backoffice_issue_client(
         p_empresa, p.entity_type, p.entity_id, p.evidence)) as id
     ) k
     left join public.crm_leads l on l.id = k.id and l.empresa_id = p_empresa
     where p.rank_no <= v_limit)
  into v_total, v_by_severity, v_items
  from pending r;

  return jsonb_build_object(
    'generated_at', now(),
    'total', v_total,
    'by_severity', v_by_severity,
    'items', v_items
  );
end;
$$;

revoke all on function public.eva_clinic_backoffice_pendencies(uuid, integer) from public, anon;
grant execute on function public.eva_clinic_backoffice_pendencies(uuid, integer) to authenticated;

-- SECURITY DEFINER (justificativa): cruza cortesia, degustação, plano e recibos de consulta do
-- schema private e o CPF da conta do portal, que o authenticated não alcança. Exige a Diretoria
-- da empresa antes de qualquer leitura e devolve só dado operacional, com CPF mascarado e sem
-- telefone.
--
-- Desempenho: public.eva_client_status custa uma leitura financeira por cliente, então a página
-- sai da base barata (ordem por nome) e o status é pedido só para ela, com p_client_ids. Duas
-- exceções, que precisam do status de todos, numa passada só:
--   * p_status: o filtro é exato, sem cortar a base; base muito grande pode estourar o tempo
--     limite e cair no estado de erro da tela, nunca numa lista incompleta;
--   * counts, quando a base tem até 1000 clientes. Acima disso counts sai vazio ({}).
-- total conta a base depois do filtro; counts ignora p_status, para os chips não sumirem.
-- p_search: nome, ou CPF exato quando tem 11 dígitos. Telefone não é chave de busca.
-- paid_until: cobertura paga do estado financeiro; cortesia e degustação não são pagas (null).
-- last_consultation_at: recibo de consulta encerrada (PA) ou de conclusão vinda da LSX.
create function public.eva_clinic_backoffice_patients(
  p_empresa uuid,
  p_search text default null,
  p_status text default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '20s'
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_offset integer := least(greatest(coalesce(p_offset, 0), 0), 1000000);
  v_status text := nullif(upper(btrim(coalesce(p_status, ''))), '');
  v_search text := nullif(btrim(coalesce(p_search, '')), '');
  v_cpf text;
  v_pattern text;
  v_product uuid;
  v_ids uuid[];
  v_page uuid[];
  v_total integer;
  v_statuses jsonb;
  v_counts jsonb := '{}'::jsonb;
  v_items jsonb;
begin
  perform private.eva_clinic_backoffice_require(p_empresa);
  v_product := private.eva_clinic_backoffice_product(p_empresa);

  if v_product is null then
    return jsonb_build_object('generated_at', now(), 'total', 0, 'counts', v_counts, 'items', '[]'::jsonb);
  end if;

  if regexp_replace(v_search, '[^0-9]', '', 'g') ~ '^[0-9]{11}$' then
    v_cpf := regexp_replace(v_search, '[^0-9]', '', 'g');
  end if;
  v_pattern := '%' || regexp_replace(v_search, '([\\%_])', '\\\1', 'g') || '%';

  select coalesce(array_agg(b.client_id order by b.name, b.client_id), '{}'::uuid[])
  into v_ids
  from private.eva_clinic_backoffice_patient_base(p_empresa, v_product, v_pattern, v_cpf) b;
  v_total := cardinality(v_ids);

  if v_status is not null or v_total <= 1000 then
    select coalesce(jsonb_object_agg(s.client_id::text,
             jsonb_build_object('status', s.status, 'detail', s.detail)), '{}'::jsonb)
    into v_statuses
    from public.eva_client_status(p_empresa, v_ids) s;

    select coalesce(jsonb_object_agg(c.status, c.clients), '{}'::jsonb)
    into v_counts
    from (
      select coalesce(e.value ->> 'status', 'SEM_STATUS') as status, count(*) as clients
      from jsonb_each(v_statuses) e
      group by 1
    ) c;
  end if;

  if v_status is not null then
    select coalesce(array_agg(t.id order by t.ord), '{}'::uuid[])
    into v_ids
    from unnest(v_ids) with ordinality as t(id, ord)
    where coalesce(v_statuses -> t.id::text ->> 'status', 'SEM_STATUS') = v_status;
    v_total := cardinality(v_ids);
  end if;

  v_page := v_ids[v_offset + 1 : v_offset + v_limit];

  if v_statuses is null then
    select coalesce(jsonb_object_agg(s.client_id::text,
             jsonb_build_object('status', s.status, 'detail', s.detail)), '{}'::jsonb)
    into v_statuses
    from public.eva_client_status(p_empresa, v_page) s;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'client_id', l.id,
      'name', coalesce(private.eva_clinic_backoffice_label(l.contact_name), 'Paciente'),
      'cpf_masked', private.eva_clinic_backoffice_cpf_masked(p_empresa, l.id),
      'status', coalesce(v_statuses -> l.id::text ->> 'status', 'SEM_STATUS'),
      'plan_label', coalesce(f.state ->> 'planLabel', o.name),
      'role', case when h.holder_id is not null or f.state ->> 'role' = 'dependent' then 'DEPENDENTE'
                   when c.id is not null then 'TITULAR' end,
      'holder_client_id', coalesce(
        private.eva_clinic_backoffice_uuid(v_statuses -> l.id::text -> 'detail' ->> 'holder_client_id'),
        h.holder_id),
      'dependents_count', dep.dependents,
      'lsx_linked', exists (
        select 1 from public.eva_clinic_provider_bindings b
        where b.empresa_id = p_empresa and b.product_id = v_product and b.client_id = l.id
          and b.provider_key = 'MOBIMEDICAL' and b.status = 'ACTIVE'),
      'last_consultation_at', greatest(
        (select max(r.ended_at) from private.eva_clinic_consultation_terminal_receipts r
         where r.empresa_id = p_empresa and r.client_id = l.id and r.status = 'FINISHED'),
        (select max(x.completed_at) from private.eva_clinic_provider_completion_receipts x
         join public.eva_clinic_appointment_requests q on q.id = x.appointment_request_id
         where x.empresa_id = p_empresa and q.beneficiary_client_id = l.id)),
      'paid_until', case when coalesce(f.state ->> 'billingMode', '') not in ('COURTESY', 'TRIAL')
                         then f.state -> 'coverageUntil' end
    ) order by t.ord), '[]'::jsonb)
  into v_items
  from unnest(v_page) with ordinality as t(id, ord)
  join public.crm_leads l on l.id = t.id and l.empresa_id = p_empresa
  cross join lateral (
    select private.eva_patient_plan_financial_state(p_empresa, v_product, l.id) as state
  ) f
  left join public.eva_finance_contracts c
    on c.id = private.eva_clinic_backoffice_uuid(f.state ->> 'contractId') and c.empresa_id = p_empresa
  left join public.eva_finance_offers o on o.id = c.offer_id
  left join lateral (
    select r.responsible_client_id as holder_id
    from public.eva_client_relationships r
    where r.empresa_id = p_empresa and r.product_id = v_product and r.beneficiary_client_id = l.id
      and r.relationship_type = 'DEPENDENT' and r.status = 'ACTIVE'
    order by r.valid_from desc
    limit 1
  ) h on true
  cross join lateral (
    select count(*)::integer as dependents
    from public.eva_client_relationships r
    where r.empresa_id = p_empresa and r.product_id = v_product and r.responsible_client_id = l.id
      and r.relationship_type = 'DEPENDENT' and r.status = 'ACTIVE'
  ) dep;

  return jsonb_build_object(
    'generated_at', now(),
    'total', v_total,
    'counts', v_counts,
    'items', v_items
  );
end;
$$;

revoke all on function public.eva_clinic_backoffice_patients(uuid, text, text, integer, integer) from public, anon;
grant execute on function public.eva_clinic_backoffice_patients(uuid, text, text, integer, integer) to authenticated;

-- SECURITY DEFINER (justificativa): lê PA, consulta paga e sessões no schema private, que o
-- authenticated não alcança. Exige a Diretoria da empresa antes de qualquer leitura e devolve só
-- tipo, especialidade, horário e situação: sem médico, link, código da consulta ou erro do
-- provedor.
--
-- Uma linha por atendimento pedido no período (created_at, de p_days dias até hoje, 1 a 365):
--   PA        private.eva_clinic_emergency_sessions
--   SESSAO    public.eva_clinic_appointment_requests com crédito de pacote
--   PAGA      public.eva_clinic_appointment_requests com consulta paga
--   AGENDADA  o demais pedido de agenda
-- status vem normalizado nas chaves de summary (requested, confirmed, cancelled, unknown, failed),
-- e é por ele que p_status filtra. summary ignora p_status; total conta depois do filtro.
-- Consulta paga vencida conta como cancelled; em revisão, como failed.
-- specialty: nome da consulta paga ou do pacote, ou o pedido quando é nome. O pedido às vezes
-- guarda só o código da LSX: aí fica null.
create function public.eva_clinic_backoffice_consultations(
  p_empresa uuid,
  p_status text default null,
  p_days integer default 30,
  p_limit integer default 50,
  p_offset integer default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_offset integer := least(greatest(coalesce(p_offset, 0), 0), 1000000);
  v_days integer := least(greatest(coalesce(p_days, 30), 1), 365);
  v_status text := nullif(lower(btrim(coalesce(p_status, ''))), '');
  v_since timestamptz;
  v_product uuid;
  v_total integer;
  v_summary jsonb;
  v_items jsonb;
begin
  perform private.eva_clinic_backoffice_require(p_empresa);
  v_product := private.eva_clinic_backoffice_product(p_empresa);
  v_since := ((now() at time zone 'America/Sao_Paulo')::date - (v_days - 1))::timestamp
    at time zone 'America/Sao_Paulo';

  with attendances as materialized (
    select
      s.id,
      'PA' as kind,
      null::text as specialty,
      s.beneficiary_client_id as client_id,
      null::timestamptz as scheduled_for,
      case s.status
        when 'COMMIT_PENDING' then 'requested'
        when 'ACTIVE' then 'confirmed'
        when 'FINISHED' then 'confirmed'
        when 'CANCELED' then 'cancelled'
        when 'EXPIRED' then 'cancelled'
        else 'unknown'
      end as status,
      s.created_at
    from private.eva_clinic_emergency_sessions s
    where s.empresa_id = p_empresa and s.product_id = v_product and s.created_at >= v_since
    union all
    select
      r.id,
      case when su.package_id is not null then 'SESSAO'
           when pc.status is not null then 'PAGA'
           else 'AGENDADA' end,
      coalesce(pc.specialty_name, pk.specialty_name,
        case when r.requested_specialty ~ '[[:alpha:]]' then r.requested_specialty end),
      r.beneficiary_client_id,
      coalesce(su.scheduled_at,
        private.eva_clinic_backoffice_scheduled_for(r.requested_date, r.requested_time)),
      case
        when pc.status = 'EXPIRED' then 'cancelled'
        when pc.status = 'REVIEW' then 'failed'
        when r.status in ('AWAITING_PROVIDER_RECHECK', 'AVAILABILITY_CONFIRMED', 'COMMIT_PENDING') then 'requested'
        when r.status = 'CONFIRMED' then 'confirmed'
        when r.status = 'CANCELLED' then 'cancelled'
        when r.status = 'REJECTED' then 'failed'
        else 'unknown'
      end,
      r.created_at
    from public.eva_clinic_appointment_requests r
    left join private.eva_clinic_session_uses su on su.request_id = r.id
    left join private.eva_clinic_session_packages pk on pk.id = su.package_id
    left join lateral (
      select k.status, k.specialty_name
      from private.eva_clinic_paid_consultations k
      where k.request_id = r.id
      order by k.created_at desc
      limit 1
    ) pc on true
    where r.empresa_id = p_empresa and r.product_id = v_product and r.created_at >= v_since
  ), listed as (
    select
      a.*,
      row_number() over (order by a.created_at desc, a.id) as rank_no,
      count(*) over () as matches
    from attendances a
    where v_status is null or a.status = v_status
  )
  select
    (select coalesce(max(x.matches), 0)::integer from listed x),
    jsonb_build_object(
      'requested', count(*) filter (where a.status = 'requested'),
      'confirmed', count(*) filter (where a.status = 'confirmed'),
      'cancelled', count(*) filter (where a.status = 'cancelled'),
      'unknown', count(*) filter (where a.status = 'unknown'),
      'failed', count(*) filter (where a.status = 'failed')),
    (select coalesce(jsonb_agg(jsonb_build_object(
        'id', p.id,
        'kind', p.kind,
        'specialty', p.specialty,
        'client_id', l.id,
        'client_label', case when l.id is not null
          then coalesce(private.eva_clinic_backoffice_label(l.contact_name), 'Paciente') end,
        'scheduled_for', p.scheduled_for,
        'status', p.status,
        'created_at', p.created_at
      ) order by p.rank_no), '[]'::jsonb)
     from listed p
     left join public.crm_leads l on l.id = p.client_id and l.empresa_id = p_empresa
     where p.rank_no > v_offset and p.rank_no <= v_offset + v_limit)
  into v_total, v_summary, v_items
  from attendances a;

  return jsonb_build_object(
    'generated_at', now(),
    'total', v_total,
    'summary', v_summary,
    'items', v_items
  );
end;
$$;

revoke all on function public.eva_clinic_backoffice_consultations(uuid, text, integer, integer, integer) from public, anon;
grant execute on function public.eva_clinic_backoffice_consultations(uuid, text, integer, integer, integer) to authenticated;

-- SECURITY DEFINER (justificativa): as filas e a importação da LSX ficam no schema private, que
-- o authenticated não alcança. Exige a Diretoria da empresa antes de qualquer leitura e devolve
-- só contagens, datas e a situação da rodada.
--
-- import: última rodada APPLY (DRY_RUN não importa nada). imported conta os recibos IMPORTED;
-- failed soma ERROR e CONFLICT da rodada; pending fica null, porque a rodada não guarda quantos
-- faltam. Sem rodada, import é null.
-- Filas: pendente = aberto; falha = mesma janela de public.eva_lsx_supplier_status (7 dias para
-- perfil e cadastro; FAILED ou REVIEW em aberto para cortesia).
-- last_webhook_at: último aviso de consulta concluída recebido da LSX.
create function public.eva_clinic_backoffice_lsx_health(p_empresa uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_run private.eva_clinic_lsx_import_runs;
  v_import jsonb;
begin
  perform private.eva_clinic_backoffice_require(p_empresa);

  select r.* into v_run
  from private.eva_clinic_lsx_import_runs r
  where r.empresa_id = p_empresa and r.mode = 'APPLY'
  order by r.started_at desc
  limit 1;

  if v_run.id is not null then
    v_import := jsonb_build_object(
      'last_run_at', coalesce(v_run.finished_at, v_run.updated_at),
      'status', v_run.status,
      'imported', (select count(*) from private.eva_clinic_lsx_import_patients p
                   where p.empresa_id = p_empresa and p.status = 'IMPORTED'),
      'pending', null::integer,
      'failed', coalesce((v_run.counters ->> 'ERROR')::integer, 0)
              + coalesce((v_run.counters ->> 'CONFLICT')::integer, 0));
  end if;

  return jsonb_build_object(
    'generated_at', now(),
    'import', v_import,
    'profile_mirror', (
      select jsonb_build_object(
        'pending', count(*) filter (where j.status in ('PENDING', 'RUNNING')),
        'failed', count(*) filter (where j.status = 'FAILED' and j.finished_at > now() - interval '7 days'))
      from private.eva_clinic_lsx_profile_mirror_jobs j
      where j.empresa_id = p_empresa),
    'cadastro', (
      select jsonb_build_object(
        'pending', count(*) filter (where j.status in ('PENDING', 'RUNNING')),
        'failed', count(*) filter (where j.status = 'FAILED' and j.finished_at > now() - interval '7 days'))
      from private.eva_clinic_lsx_cadastro_jobs j
      where j.empresa_id = p_empresa),
    'courtesy', (
      select jsonb_build_object(
        'pending', count(*) filter (where j.status in ('READY', 'CLAIMED')),
        'failed', count(*) filter (where j.status in ('FAILED', 'REVIEW')))
      from private.eva_clinic_courtesy_lsx_jobs j
      where j.empresa_id = p_empresa),
    'financial_syncs', (
      select jsonb_build_object('unknown', count(*), 'oldest_unknown_at', min(s.created_at))
      from private.eva_clinic_financial_syncs s
      where s.empresa_id = p_empresa and s.status = 'UNKNOWN'),
    'duplicates', (
      select count(*) from private.eva_clinic_lsx_import_patients p
      where p.empresa_id = p_empresa and p.status = 'CONFLICT'
        and p.conflict_code = any(private.eva_clinic_backoffice_lsx_duplicate_codes())),
    'last_webhook_at', (
      select max(w.received_at)
      from private.eva_clinic_provider_completion_webhook_events w
      join public.eva_clinic_appointment_requests q on q.id = w.appointment_request_id
      where q.empresa_id = p_empresa)
  );
end;
$$;

revoke all on function public.eva_clinic_backoffice_lsx_health(uuid) from public, anon;
grant execute on function public.eva_clinic_backoffice_lsx_health(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;
