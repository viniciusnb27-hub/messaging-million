-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200220_luto_importar_carteira.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente H25 / L25 (Cruzeiro do Sul): gravar no banco a carteira atual da Luto
-- a partir das planilhas da L10 (templates/imports/luto).
--
-- Fluxo (nada é gravado sem aprovação de um administrador):
--   1. simulação no navegador (L10, apps/web/src/components/imports/luto);
--   2. a Edge Function luto-import confere de novo cada família, calcula o
--      resumo do CPF com o pepper e a cópia cifrada (L17, _shared/person-cpf.ts)
--      e chama gestor.command_stage_luto_portfolio_import: o lote fica
--      PREPARADO (STAGED), sem criar família, contrato nem mensalidade;
--   3. um administrador (admin.full) aprova o lote:
--      gestor.command_approve_luto_portfolio_import (opções desligadas por
--      padrão: criar o acordo das mensalidades futuras e liberar a cobrança
--      das mensalidades em aberto importadas);
--   4. gravação em lote, numa transação só:
--      gestor.command_commit_luto_portfolio_import. Um conflito para o lote
--      inteiro e nada é gravado.
--   5. depois: gestor.command_release_luto_portfolio_billing (liberar a
--      cobrança) e gestor.command_rollback_luto_portfolio_import (desfazer o
--      lote pelo import_job_id, como no import do Celomar).
--
-- O que a gravação cria, por família:
--   * pessoas (titular e dependentes) com cpf_hash (pepper), cpf_last4 e a
--     cópia cifrada em encrypted_private_data. O CPF aberto nunca chega ao
--     banco: a função recebe só o resumo e a cópia cifrada;
--   * família (households, household_members), conta do cliente
--     (customer_accounts) e membros, endereço e contatos cifrados;
--   * por contrato: pedido (source IMPORT), item, contrato (legacy_source),
--     assinatura FUNERAL já no estado da planilha (ATIVO = ACTIVE), com a data
--     original de adesão e a carência da planilha (carencia_dias do plano; sem
--     ela, a do catálogo), beneficiários (subscription_members e
--     contract_parties) e coberturas (funeral_coverages);
--   * mensalidades da planilha num acordo MIGRATION em DRAFT (sem
--     subscription_id): pagas = PAID, pagas fora do sistema e marcadas como
--     importadas; em aberto = OPEN/OVERDUE, importadas e fora da cobrança. Com
--     o acordo em DRAFT, nem a segunda via nem command_create_universal_charge
--     enxergam essas mensalidades (os dois exigem acordo ACTIVE ou SUSPENDED):
--     nada vai para o Asaas. Só quando o administrador libera, o acordo vira
--     ACTIVE e as em aberto podem ser cobradas. As pagas nunca são cobradas;
--   * vínculo com o vendedor da planilha: procura o vendedor pelo código de
--     indicação (sellers.referral_code); sem ele, cria o vendedor (sem CPF);
--   * opcional (desligado por padrão): acordo SUBSCRIPTION das mensalidades
--     futuras, começando no mês seguinte à última competência importada.
--
-- O que a gravação NÃO faz (sem ativar nada sozinho): não cria cobrança,
-- fatura nem evento de integração; não cria a assinatura de telemedicina nem
-- ativa vida na LSX/MobiMedical (fica anotado no snapshot para a frente da
-- telemedicina); não gera comissão; não dispara os gatilhos de assinatura do
-- G15 (eles só agem quando a assinatura passa para PENDING_PAYMENT). Assinatura
-- ATIVA sem acordo não é cobrada sozinha (regra do G15).
--
-- Idempotência (luto_portfolio_import_links): reenviar a mesma família ou o
-- mesmo contrato com os mesmos dados não duplica nada; dados diferentes param
-- o lote inteiro sem alterar nada.
--
-- Desfazer: nada é apagado. Contratos, assinaturas, pedidos e acordos ficam
-- CANCELLED, pessoas e famílias INACTIVE, e o número do contrato ganha o
-- sufixo "(desfeito ...)" para poder ser importado de novo. Recusado quando já
-- há cobrança emitida, pagamento ou atendimento ligado ao lote.
--
-- Formato da carteira: segue os modelos da L10. O arquivo real da Luto ainda
-- não chegou (PENDENTE_CLIENTE): quando chegar, ajustar os modelos e a
-- simulação; o formato gravado aqui (payload por família) não muda.
--
-- Isolamento: só empresa de planos (gestor_private.tenant_uses_plan_jobs). O Celomar e
-- as empresas de veículos não usam nada daqui; a lista de tipos de import_jobs
-- é repetida inteira, com CELOMAR_CONTRACTS.

-- ---------------------------------------------------------------------------
-- 0. Tipo de lote
-- ---------------------------------------------------------------------------
alter table gestor.import_jobs
  drop constraint if exists import_jobs_import_type_check;
alter table gestor.import_jobs
  add constraint import_jobs_import_type_check
  check (import_type in (
    'CUSTOMERS',
    'DEPENDENTS',
    'LEGACY_CONTRACTS',
    'OPEN_BALANCES',
    'SELLERS',
    'CELOMAR_CONTRACTS',
    'LUTO_PORTFOLIO'
  ));

-- ---------------------------------------------------------------------------
-- 1. Tabelas do lote
-- ---------------------------------------------------------------------------

-- Situação do lote. A aprovação fica aqui (e não em import_jobs.report, que
-- quem tem customers.write consegue alterar pela API).
create table if not exists gestor.luto_portfolio_imports (
  import_job_id uuid primary key references gestor.import_jobs(id),
  organization_id uuid not null references gestor.organizations(id),
  status text not null default 'STAGED'
    check (status in ('STAGED', 'APPROVED', 'COMMITTED', 'ROLLED_BACK')),
  families integer not null default 0,
  contracts integer not null default 0,
  conflicts integer not null default 0,
  options jsonb not null default '{}'::jsonb,
  summary jsonb not null default '{}'::jsonb,
  staged_by uuid references gestor.profiles(id),
  staged_at timestamptz,
  approved_by uuid references gestor.profiles(id),
  approved_at timestamptz,
  committed_by uuid references gestor.profiles(id),
  committed_at timestamptz,
  rolled_back_by uuid references gestor.profiles(id),
  rolled_back_at timestamptz,
  rollback_reason text,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create index if not exists luto_portfolio_imports_org_idx
  on gestor.luto_portfolio_imports(organization_id, status, created_at desc);

-- Famílias preparadas. payload tem só dados protegidos (resumo do CPF com
-- pepper, cópia cifrada, contatos cifrados); nunca o CPF aberto. Depois da
-- gravação o payload é limpo (fica só a impressão digital). Sem acesso direto:
-- só pelas funções abaixo.
create table if not exists gestor.luto_portfolio_import_families (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  import_job_id uuid not null references gestor.import_jobs(id),
  family_code text not null check (char_length(family_code) between 1 and 60),
  row_number integer not null check (row_number > 0),
  payload jsonb,
  family_fingerprint text not null,
  holder_cpf_hash text,
  contract_numbers text[] not null default '{}'::text[],
  stage_status text not null default 'NEW'
    check (stage_status in ('NEW', 'ALREADY_IMPORTED', 'CONFLICT')),
  commit_status text not null default 'PENDING'
    check (commit_status in ('PENDING', 'IMPORTED', 'SKIPPED')),
  check_result jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (import_job_id, family_code)
);

-- Livro da importação: o que já foi gravado (família, contrato, vendedor),
-- com a impressão digital dos dados. É a base da idempotência.
create table if not exists gestor.luto_portfolio_import_links (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  entity_kind text not null check (entity_kind in ('FAMILY', 'CONTRACT', 'SELLER')),
  external_code text not null check (char_length(external_code) between 1 and 60),
  fingerprint text not null,
  entity_id uuid not null,
  import_job_id uuid not null references gestor.import_jobs(id),
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'ROLLED_BACK')),
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create unique index if not exists luto_portfolio_import_links_active_unique
  on gestor.luto_portfolio_import_links(organization_id, entity_kind, external_code)
  where status = 'ACTIVE';
create index if not exists luto_portfolio_import_families_contracts_idx
  on gestor.luto_portfolio_import_families using gin (contract_numbers);
create index if not exists luto_portfolio_import_families_holder_idx
  on gestor.luto_portfolio_import_families(import_job_id, holder_cpf_hash);
create index if not exists luto_portfolio_import_links_job_idx
  on gestor.luto_portfolio_import_links(import_job_id, entity_kind);
create index if not exists import_rollback_entries_job_idx
  on gestor.import_rollback_entries(import_job_id, entity_type);

drop trigger if exists luto_portfolio_imports_touch_updated_at on gestor.luto_portfolio_imports;
create trigger luto_portfolio_imports_touch_updated_at
before update on gestor.luto_portfolio_imports
for each row execute function gestor_private.touch_updated_at();
drop trigger if exists luto_portfolio_import_families_touch_updated_at on gestor.luto_portfolio_import_families;
create trigger luto_portfolio_import_families_touch_updated_at
before update on gestor.luto_portfolio_import_families
for each row execute function gestor_private.touch_updated_at();
drop trigger if exists luto_portfolio_import_links_touch_updated_at on gestor.luto_portfolio_import_links;
create trigger luto_portfolio_import_links_touch_updated_at
before update on gestor.luto_portfolio_import_links
for each row execute function gestor_private.touch_updated_at();

alter table gestor.luto_portfolio_imports enable row level security;
alter table gestor.luto_portfolio_import_families enable row level security;
alter table gestor.luto_portfolio_import_links enable row level security;

-- Leitura sem dado pessoal para quem é membro; escrita só pelas funções.
drop policy if exists luto_portfolio_imports_member_read on gestor.luto_portfolio_imports;
create policy luto_portfolio_imports_member_read
on gestor.luto_portfolio_imports for select to authenticated
using (gestor_private.is_active_member(organization_id));
drop policy if exists luto_portfolio_import_links_member_read on gestor.luto_portfolio_import_links;
create policy luto_portfolio_import_links_member_read
on gestor.luto_portfolio_import_links for select to authenticated
using (gestor_private.is_active_member(organization_id));
-- luto_portfolio_import_families: sem política (nenhum acesso direto).

revoke all on table gestor.luto_portfolio_imports from public, anon, authenticated;
revoke all on table gestor.luto_portfolio_import_families from public, anon, authenticated;
revoke all on table gestor.luto_portfolio_import_links from public, anon, authenticated;
grant select on table gestor.luto_portfolio_imports to authenticated;
grant select on table gestor.luto_portfolio_import_links to authenticated;
grant all on table gestor.luto_portfolio_imports to service_role;
grant all on table gestor.luto_portfolio_import_families to service_role;
grant all on table gestor.luto_portfolio_import_links to service_role;

-- ---------------------------------------------------------------------------
-- 2. Funções de apoio (internas)
-- ---------------------------------------------------------------------------

-- Tira as cópias cifradas (o IV muda a cada envio) antes da impressão digital.
create or replace function gestor_private.luto_import_strip_secrets(value jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if value is null then
    return null;
  end if;
  if jsonb_typeof(value) = 'object' then
    select coalesce(jsonb_object_agg(e.key, gestor_private.luto_import_strip_secrets(e.value)), '{}'::jsonb)
    into v_result
    from jsonb_each(value) e
    where e.key !~ 'Ciphertext$';
  elsif jsonb_typeof(value) = 'array' then
    select coalesce(jsonb_agg(gestor_private.luto_import_strip_secrets(a.value) order by a.ordinality), '[]'::jsonb)
    into v_result
    from jsonb_array_elements(value) with ordinality as a(value, ordinality);
  else
    v_result := value;
  end if;
  return v_result;
end;
$$;

create or replace function gestor_private.luto_import_fingerprint(value jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
begin
  return encode(extensions.digest(gestor_private.luto_import_strip_secrets(value)::text, 'sha256'), 'hex');
end;
$$;

-- Família: titular, dependentes e endereço (sem contratos e sem linha).
create or replace function gestor_private.luto_import_family_fingerprint(payload jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select gestor_private.luto_import_fingerprint(payload - 'contracts' - 'sourceLine');
$$;

-- Contrato: dados do contrato, plano, vendedor e mensalidades, com a família.
create or replace function gestor_private.luto_import_contract_fingerprint(family_code text, contract jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select gestor_private.luto_import_fingerprint(
    (contract - 'sourceLine') || jsonb_build_object('familyCode', family_code)
  );
$$;

-- Só o service_role (Edge Function luto-import) chama os comandos, com o
-- usuário do JWT em actorProfileId, que precisa da permissão pedida.
create or replace function gestor_private.luto_import_guard(
  target_org_id uuid,
  actor_profile_id uuid,
  permission_code text
)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is not null and coalesce(auth.role(), '') <> 'service_role' then
    raise exception using errcode = '42501',
      message = 'A importação da carteira passa pela função luto-import.';
  end if;
  if target_org_id is null or not exists (
    select 1 from gestor.organizations o where o.id = target_org_id
  ) then
    raise exception using errcode = '22023', message = 'Empresa não encontrada.';
  end if;
  if not gestor_private.tenant_uses_plan_jobs(target_org_id) then
    raise exception using errcode = '42501',
      message = 'A importação da carteira é só para empresa de planos.';
  end if;
  if actor_profile_id is null
     or not gestor_private.profile_has_permission(actor_profile_id, target_org_id, permission_code) then
    raise exception using errcode = '42501', message = case permission_code
      when 'admin.full' then 'Só um administrador da empresa pode aprovar, gravar ou desfazer a carteira.'
      else 'Sem permissão para preparar a importação da carteira.'
    end;
  end if;
end;
$$;

create or replace function gestor_private.luto_import_uuid(input jsonb, field text)
returns uuid
language plpgsql
immutable
set search_path = ''
as $$
begin
  return nullif(btrim(coalesce(input->>field, '')), '')::uuid;
exception when invalid_text_representation then
  raise exception 'Identificador inválido em %.', field using errcode = '22023';
end;
$$;

-- Data ISO (aaaa-mm-dd) ou null; texto inválido vira erro com o rótulo.
create or replace function gestor_private.luto_import_date(value text, label text)
returns date
language plpgsql
immutable
set search_path = ''
as $$
begin
  if nullif(btrim(coalesce(value, '')), '') is null then
    return null;
  end if;
  if value !~ '^\d{4}-\d{2}-\d{2}$' then
    raise exception '% inválida.', label using errcode = '22023';
  end if;
  return value::date;
exception when datetime_field_overflow or invalid_datetime_format then
  raise exception '% inválida.', label using errcode = '22023';
end;
$$;

-- Inteiro não negativo (centavos, dias) ou null.
create or replace function gestor_private.luto_import_int(value jsonb, label text)
returns bigint
language plpgsql
immutable
set search_path = ''
as $$
begin
  if value is null or jsonb_typeof(value) = 'null' then
    return null;
  end if;
  if jsonb_typeof(value) <> 'number' or (value #>> '{}') !~ '^[0-9]{1,15}$' then
    raise exception '% inválido.', label using errcode = '22023';
  end if;
  return (value #>> '{}')::bigint;
end;
$$;

-- Confere a estrutura de uma família antes de qualquer gravação. As mensagens
-- citam só o código da família e o número do contrato (nunca CPF).
create or replace function gestor_private.luto_import_validate_family(payload jsonb, today date)
returns void
language plpgsql
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_code text := nullif(btrim(coalesce(payload->>'familyCode', '')), '');
  v_holder jsonb := payload->'holder';
  v_item jsonb;
  v_contract jsonb;
  v_installment jsonb;
  v_number text;
  v_status text;
  v_adhesion date;
  v_cancel date;
  v_paid bigint;
  v_amount bigint;
  v_paid_at date;
  v_where text;
begin
  if jsonb_typeof(payload) is distinct from 'object' then
    raise exception 'Família inválida.' using errcode = '22023';
  end if;
  if v_code is null or char_length(v_code) > 60 then
    raise exception 'Código da família obrigatório (até 60 caracteres).' using errcode = '22023';
  end if;
  v_where := 'Família ' || v_code || ': ';

  if jsonb_typeof(v_holder) is distinct from 'object'
     or char_length(btrim(coalesce(v_holder->>'fullName', ''))) not between 2 and 160 then
    raise exception '%nome do titular inválido.', v_where using errcode = '22023';
  end if;
  if coalesce(v_holder->>'cpfHash', '') !~ '^[0-9a-f]{64}$'
     or coalesce(v_holder->>'cpfCiphertext', '') !~ '^v1\.[^.]+\.[^.]+$'
     or coalesce(v_holder->>'cpfLast4', '') !~ '^[0-9]{4}$' then
    raise exception '%CPF do titular sem resumo protegido ou sem cópia cifrada.', v_where
      using errcode = '22023';
  end if;
  if gestor_private.luto_import_date(v_holder->>'birthDate', v_where || 'data de nascimento do titular') > today then
    raise exception '%data de nascimento do titular no futuro.', v_where using errcode = '22023';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(v_holder->'contacts', '[]'::jsonb)) loop
    if coalesce(v_item->>'kind', '') not in ('EMAIL', 'PHONE', 'WHATSAPP')
       or coalesce(v_item->>'valueCiphertext', '') !~ '^v1\.[^.]+\.[^.]+$'
       or nullif(v_item->>'valueMasked', '') is null then
      raise exception '%contato do titular inválido.', v_where using errcode = '22023';
    end if;
  end loop;

  if jsonb_typeof(payload->'address') = 'object' then
    if nullif(btrim(coalesce(payload->'address'->>'street', '')), '') is null
       or nullif(btrim(coalesce(payload->'address'->>'city', '')), '') is null
       or coalesce(payload->'address'->>'state', '') !~ '^[A-Z]{2}$' then
      raise exception '%endereço incompleto (rua, cidade e UF).', v_where using errcode = '22023';
    end if;
  end if;

  if jsonb_typeof(coalesce(payload->'dependents', '[]'::jsonb)) <> 'array'
     or jsonb_array_length(coalesce(payload->'dependents', '[]'::jsonb)) > 50 then
    raise exception '%lista de dependentes inválida.', v_where using errcode = '22023';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(payload->'dependents', '[]'::jsonb)) loop
    if char_length(btrim(coalesce(v_item->>'fullName', ''))) not between 2 and 160
       or char_length(btrim(coalesce(v_item->>'relationship', ''))) not between 1 and 40
       or gestor_private.luto_import_date(v_item->>'birthDate', v_where || 'data de nascimento do dependente') is null
       or (v_item->>'birthDate')::date > today then
      raise exception '%dependente com nome, parentesco ou nascimento inválido.', v_where
        using errcode = '22023';
    end if;
    if nullif(v_item->>'cpfHash', '') is not null and (
         v_item->>'cpfHash' !~ '^[0-9a-f]{64}$'
         or coalesce(v_item->>'cpfCiphertext', '') !~ '^v1\.[^.]+\.[^.]+$'
         or coalesce(v_item->>'cpfLast4', '') !~ '^[0-9]{4}$'
       ) then
      raise exception '%CPF de dependente sem resumo protegido ou sem cópia cifrada.', v_where
        using errcode = '22023';
    end if;
  end loop;
  if (
    select count(*) from jsonb_array_elements(coalesce(payload->'dependents', '[]'::jsonb)) d
    where nullif(d.value->>'cpfHash', '') is not null
  ) <> (
    select count(distinct d.value->>'cpfHash') from jsonb_array_elements(coalesce(payload->'dependents', '[]'::jsonb)) d
    where nullif(d.value->>'cpfHash', '') is not null
  ) or exists (
    select 1 from jsonb_array_elements(coalesce(payload->'dependents', '[]'::jsonb)) d
    where d.value->>'cpfHash' = v_holder->>'cpfHash'
  ) then
    raise exception '%dependente repetido ou com o mesmo CPF do titular.', v_where using errcode = '22023';
  end if;

  if jsonb_typeof(coalesce(payload->'contracts', '[]'::jsonb)) <> 'array'
     or jsonb_array_length(coalesce(payload->'contracts', '[]'::jsonb)) > 20 then
    raise exception '%lista de contratos inválida.', v_where using errcode = '22023';
  end if;
  for v_contract in select value from jsonb_array_elements(coalesce(payload->'contracts', '[]'::jsonb)) loop
    v_number := nullif(btrim(coalesce(v_contract->>'number', '')), '');
    if v_number is null or char_length(v_number) > 60 then
      raise exception '%número do contrato obrigatório (até 60 caracteres).', v_where using errcode = '22023';
    end if;
    v_where := 'Família ' || v_code || ', contrato ' || v_number || ': ';
    v_status := v_contract->>'status';
    if v_status is null or v_status not in ('ATIVO', 'SUSPENSO', 'CANCELADO') then
      raise exception '%situação inválida (ATIVO, SUSPENSO ou CANCELADO).', v_where using errcode = '22023';
    end if;
    v_adhesion := gestor_private.luto_import_date(v_contract->>'adhesionDate', v_where || 'data de adesão');
    if v_adhesion is null or v_adhesion > today then
      raise exception '%data de adesão ausente ou no futuro.', v_where using errcode = '22023';
    end if;
    v_cancel := gestor_private.luto_import_date(v_contract->>'cancellationDate', v_where || 'data de cancelamento');
    if v_status = 'CANCELADO' and (v_cancel is null or v_cancel < v_adhesion) then
      raise exception '%contrato cancelado precisa de data de cancelamento depois da adesão.', v_where
        using errcode = '22023';
    end if;
    if coalesce(gestor_private.luto_import_int(v_contract->'dueDay', v_where || 'dia de vencimento'), 0) not between 1 and 31 then
      raise exception '%dia de vencimento entre 1 e 31.', v_where using errcode = '22023';
    end if;
    if gestor_private.luto_import_int(v_contract->'monthlyCents', v_where || 'valor mensal') is null then
      raise exception '%valor mensal obrigatório.', v_where using errcode = '22023';
    end if;
    if jsonb_typeof(v_contract->'plan') is distinct from 'object'
       or nullif(btrim(coalesce(v_contract->'plan'->>'code', '')), '') is null
       or nullif(btrim(coalesce(v_contract->'plan'->>'name', '')), '') is null then
      raise exception '%plano ausente.', v_where using errcode = '22023';
    end if;
    if coalesce(gestor_private.luto_import_int(v_contract->'plan'->'graceDays', v_where || 'carência'), 0) > 3650 then
      raise exception '%carência acima de 3650 dias.', v_where using errcode = '22023';
    end if;
    if coalesce(gestor_private.luto_import_int(v_contract->'lateFeeBasisPoints', v_where || 'multa'), 0) > 200 then
      raise exception '%multa acima de 2%% (limite do CDC).', v_where using errcode = '22023';
    end if;
    if coalesce(gestor_private.luto_import_int(v_contract->'lateInterestMonthlyBasisPoints', v_where || 'juros'), 0) > 2000 then
      raise exception '%juros de mora fora do limite.', v_where using errcode = '22023';
    end if;
    if jsonb_typeof(v_contract->'seller') = 'object' and (
         char_length(btrim(coalesce(v_contract->'seller'->>'code', ''))) not between 1 and 60
         or char_length(btrim(coalesce(v_contract->'seller'->>'name', ''))) not between 2 and 120
       ) then
      raise exception '%vendedor sem código ou nome.', v_where using errcode = '22023';
    end if;
    if jsonb_typeof(coalesce(v_contract->'installments', '[]'::jsonb)) <> 'array'
       or jsonb_array_length(coalesce(v_contract->'installments', '[]'::jsonb)) > 600 then
      raise exception '%lista de mensalidades inválida.', v_where using errcode = '22023';
    end if;
    for v_installment in select value from jsonb_array_elements(coalesce(v_contract->'installments', '[]'::jsonb)) loop
      v_amount := gestor_private.luto_import_int(v_installment->'amountCents', v_where || 'valor da mensalidade');
      v_paid := coalesce(gestor_private.luto_import_int(v_installment->'paidCents', v_where || 'valor pago'), 0);
      v_paid_at := gestor_private.luto_import_date(v_installment->>'paidAt', v_where || 'data de pagamento');
      if coalesce(v_installment->>'competence', '') !~ '^\d{4}-(0[1-9]|1[0-2])$'
         or gestor_private.luto_import_date(v_installment->>'dueDate', v_where || 'vencimento') is null
         or v_amount is null
         or v_paid > v_amount
         or (v_paid > 0 and v_paid_at is null)
         or v_paid_at > today then
        raise exception '%mensalidade inválida (competência, vencimento, valor ou pagamento).', v_where
          using errcode = '22023';
      end if;
    end loop;
    if exists (
      select 1 from jsonb_array_elements(coalesce(v_contract->'installments', '[]'::jsonb)) i
      group by i.value->>'competence' having count(*) > 1
    ) then
      raise exception '%mensalidade repetida na mesma competência.', v_where using errcode = '22023';
    end if;
    v_where := 'Família ' || v_code || ': ';
  end loop;
  if (
    select count(*) from jsonb_array_elements(coalesce(payload->'contracts', '[]'::jsonb))
  ) <> (
    select count(distinct c.value->>'number') from jsonb_array_elements(coalesce(payload->'contracts', '[]'::jsonb)) c
  ) then
    raise exception '%número de contrato repetido.', v_where using errcode = '22023';
  end if;
end;
$$;

-- De onde veio a pessoa: criada por esta importação (ainda valendo), desfeita
-- por ela, ou outra origem (cadastro manual, venda, outro sistema).
create or replace function gestor_private.luto_import_person_origin(target_org_id uuid, target_person_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (
      select 1 from gestor.import_rollback_entries r
      join gestor.import_jobs j on j.id = r.import_job_id and j.import_type = 'LUTO_PORTFOLIO'
      where r.organization_id = target_org_id and r.entity_type = 'person'
        and r.entity_id = target_person_id and r.operation in ('INSERT', 'UPDATE')
        and r.rolled_back_at is null
    ) then 'IMPORTED'
    when exists (
      select 1 from gestor.import_rollback_entries r
      join gestor.import_jobs j on j.id = r.import_job_id and j.import_type = 'LUTO_PORTFOLIO'
      where r.organization_id = target_org_id and r.entity_type = 'person'
        and r.entity_id = target_person_id and r.operation in ('INSERT', 'UPDATE')
        and r.rolled_back_at is not null
    ) then 'ROLLED_BACK'
    else 'OTHER'
  end;
$$;

-- Confere uma família contra o que já está no banco, sem gravar nada.
-- Devolve {status: NEW | ALREADY_IMPORTED | CONFLICT, familyStatus,
-- familyFingerprint, contracts: [{number, fingerprint, status}], messages}.
create or replace function gestor_private.luto_import_check_family(
  target_org_id uuid,
  target_job_id uuid,
  payload jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_code text := btrim(payload->>'familyCode');
  v_ffp text := gestor_private.luto_import_family_fingerprint(payload);
  v_link gestor.luto_portfolio_import_links%rowtype;
  v_family_status text := 'NEW';
  v_messages jsonb := '[]'::jsonb;
  v_contracts jsonb := '[]'::jsonb;
  v_contract jsonb;
  v_number text;
  v_cfp text;
  v_cstatus text;
  v_person gestor.people%rowtype;
  v_dependent jsonb;
  v_origin text;
  v_conflict boolean := false;
  v_all_already boolean := true;
begin
  select * into v_link
  from gestor.luto_portfolio_import_links l
  where l.organization_id = target_org_id and l.entity_kind = 'FAMILY'
    and l.external_code = v_code and l.status = 'ACTIVE';

  if v_link.id is not null then
    if v_link.fingerprint = v_ffp then
      v_family_status := 'ALREADY_IMPORTED';
    else
      v_family_status := 'CONFLICT';
      v_messages := v_messages || to_jsonb(format(
        'A família %s já foi gravada com outros dados (titular, dependentes ou endereço). Nada foi alterado.', v_code));
    end if;
  else
    v_all_already := false;
    select * into v_person
    from gestor.people p
    where p.organization_id = target_org_id
      and p.cpf_hash = payload->'holder'->>'cpfHash'
      and p.status <> 'MERGED';
    if v_person.id is not null then
      v_origin := gestor_private.luto_import_person_origin(target_org_id, v_person.id);
      if v_person.status = 'ACTIVE' and exists (
        select 1 from gestor.households h
        where h.organization_id = target_org_id and h.primary_person_id = v_person.id and h.status = 'ACTIVE'
      ) then
        v_family_status := 'CONFLICT';
        v_messages := v_messages || to_jsonb(format(
          'O titular da família %s já é titular de outra família no sistema.', v_code));
      elsif not (
        (v_person.status = 'ACTIVE' and v_origin = 'IMPORTED')
        or (v_person.status = 'INACTIVE' and v_origin = 'ROLLED_BACK')
      ) then
        v_family_status := 'CONFLICT';
        v_messages := v_messages || to_jsonb(format(
          'O CPF do titular da família %s já está cadastrado no sistema (fora desta importação).', v_code));
      end if;
    end if;

    for v_dependent in select value from jsonb_array_elements(coalesce(payload->'dependents', '[]'::jsonb)) loop
      continue when nullif(v_dependent->>'cpfHash', '') is null;
      v_person := null;
      select * into v_person
      from gestor.people p
      where p.organization_id = target_org_id
        and p.cpf_hash = v_dependent->>'cpfHash'
        and p.status <> 'MERGED';
      if v_person.id is not null and v_person.status <> 'ACTIVE' and not (
        v_person.status = 'INACTIVE'
        and gestor_private.luto_import_person_origin(target_org_id, v_person.id) = 'ROLLED_BACK'
      ) then
        v_family_status := 'CONFLICT';
        v_messages := v_messages || to_jsonb(format(
          'Um dependente da família %s está com cadastro inativo ou falecido no sistema.', v_code));
      end if;
    end loop;
  end if;
  v_conflict := v_family_status = 'CONFLICT';

  for v_contract in select value from jsonb_array_elements(coalesce(payload->'contracts', '[]'::jsonb)) loop
    v_number := btrim(v_contract->>'number');
    v_cfp := gestor_private.luto_import_contract_fingerprint(v_code, v_contract);
    v_link := null;
    select * into v_link
    from gestor.luto_portfolio_import_links l
    where l.organization_id = target_org_id and l.entity_kind = 'CONTRACT'
      and l.external_code = v_number and l.status = 'ACTIVE';
    if v_link.id is not null then
      if v_link.fingerprint = v_cfp then
        v_cstatus := 'ALREADY_IMPORTED';
      else
        v_cstatus := 'CONFLICT';
        v_messages := v_messages || to_jsonb(format(
          'O contrato %s já foi gravado com outros dados. Nada foi alterado.', v_number));
      end if;
    elsif exists (
      select 1 from gestor.contracts c where c.organization_id = target_org_id and c.number = v_number
    ) then
      v_cstatus := 'CONFLICT';
      v_messages := v_messages || to_jsonb(format(
        'Já existe um contrato %s cadastrado no sistema (fora desta importação).', v_number));
    elsif target_job_id is not null and exists (
      select 1 from gestor.luto_portfolio_import_families f
      where f.import_job_id = target_job_id and f.family_code <> v_code
        and f.contract_numbers @> array[v_number]
    ) then
      v_cstatus := 'CONFLICT';
      v_messages := v_messages || to_jsonb(format(
        'O contrato %s aparece em mais de uma família deste lote.', v_number));
    else
      v_cstatus := 'NEW';
    end if;
    v_conflict := v_conflict or v_cstatus = 'CONFLICT';
    v_all_already := v_all_already and v_cstatus = 'ALREADY_IMPORTED';
    v_contracts := v_contracts || jsonb_build_array(jsonb_build_object(
      'number', v_number, 'fingerprint', v_cfp, 'status', v_cstatus));
  end loop;

  if target_job_id is not null and v_family_status = 'NEW' and exists (
    select 1 from gestor.luto_portfolio_import_families f
    where f.import_job_id = target_job_id and f.family_code <> v_code
      and f.holder_cpf_hash = payload->'holder'->>'cpfHash'
  ) then
    v_conflict := true;
    v_messages := v_messages || to_jsonb(format(
      'O titular da família %s também é titular de outra família deste lote.', v_code));
  end if;

  return jsonb_build_object(
    'familyCode', v_code,
    'status', case when v_conflict then 'CONFLICT' when v_all_already then 'ALREADY_IMPORTED' else 'NEW' end,
    'familyStatus', v_family_status,
    'familyFingerprint', v_ffp,
    'contracts', v_contracts,
    'messages', v_messages
  );
end;
$$;

-- Catálogo do plano funerário da empresa (produto, versão, preço e oferta).
create or replace function gestor_private.luto_import_catalog(target_org_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product uuid;
  v_version gestor.product_versions%rowtype;
  v_rule uuid;
  v_offer uuid;
begin
  select p.id into v_product
  from gestor.products p
  where p.organization_id = target_org_id and p.product_type = 'FUNERAL' and p.status = 'ACTIVE'
  order by (p.code::text = 'FUNERAL') desc, p.created_at
  limit 1;

  select * into v_version
  from gestor.product_versions pv
  where pv.product_id = v_product and pv.organization_id = target_org_id and pv.status = 'ACTIVE'
  order by pv.version desc
  limit 1;

  select pr.id into v_rule
  from gestor.pricing_rules pr
  where pr.product_version_id = v_version.id and pr.organization_id = target_org_id and pr.status = 'ACTIVE'
  order by pr.version desc
  limit 1;

  select o.id into v_offer
  from gestor.offers o
  join gestor.offer_items oi on oi.offer_id = o.id and oi.product_version_id = v_version.id
  where o.organization_id = target_org_id and o.status = 'ACTIVE'
  order by (o.code::text = 'FUNERAL_ONLY') desc, o.created_at
  limit 1;

  if v_product is null or v_version.id is null or v_rule is null or v_offer is null then
    raise exception using errcode = '22023',
      message = 'Catálogo do plano funerário não encontrado nesta empresa (produto, versão, preço ou oferta).';
  end if;

  return jsonb_build_object(
    'productId', v_product,
    'productVersionId', v_version.id,
    'pricingRuleId', v_rule,
    'offerId', v_offer,
    'waitingPeriodDays', coalesce(v_version.waiting_period_days, 0)
  );
end;
$$;

create or replace function gestor_private.luto_import_rollback_entry(
  target_org_id uuid,
  target_job_id uuid,
  entity_type text,
  entity_id uuid,
  operation text,
  before_snapshot jsonb default null,
  after_snapshot jsonb default null
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into gestor.import_rollback_entries (
    organization_id, import_job_id, entity_type, entity_id, operation, before_snapshot, after_snapshot
  ) values (
    target_org_id, target_job_id, entity_type, entity_id, operation, before_snapshot, after_snapshot
  );
$$;

-- Pessoa do lote. Com CPF: reaproveita quem já existe (dependente em dois
-- planos, ou pessoa de um lote desfeito, que volta a ACTIVE). Sem CPF
-- (criança): sempre uma pessoa nova. Devolve {personId, operation}.
create or replace function gestor_private.luto_import_person(
  target_org_id uuid,
  target_job_id uuid,
  person jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_hash text := nullif(person->>'cpfHash', '');
  v_existing gestor.people%rowtype;
  v_id uuid;
begin
  if v_hash is not null then
    select * into v_existing
    from gestor.people p
    where p.organization_id = target_org_id and p.cpf_hash = v_hash and p.status <> 'MERGED'
    for update;
  end if;

  if v_existing.id is null then
    insert into gestor.people (
      organization_id, full_name, birth_date, cpf_hash, cpf_last4,
      encrypted_private_data, source, status
    ) values (
      target_org_id,
      btrim(person->>'fullName'),
      nullif(person->>'birthDate', '')::date,
      v_hash,
      case when v_hash is not null then person->>'cpfLast4' end,
      case when v_hash is not null then person->>'cpfCiphertext' end,
      'IMPORT',
      'ACTIVE'
    ) returning id into v_id;
    perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'person', v_id, 'INSERT');
    return jsonb_build_object('personId', v_id, 'operation', 'INSERT');
  end if;

  if v_existing.status = 'ACTIVE' then
    perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'person', v_existing.id, 'LINK');
    return jsonb_build_object('personId', v_existing.id, 'operation', 'LINK');
  end if;

  if v_existing.status = 'INACTIVE'
     and gestor_private.luto_import_person_origin(target_org_id, v_existing.id) = 'ROLLED_BACK' then
    update gestor.people
    set status = 'ACTIVE',
        full_name = btrim(person->>'fullName'),
        birth_date = coalesce(nullif(person->>'birthDate', '')::date, birth_date),
        encrypted_private_data = coalesce(nullif(person->>'cpfCiphertext', ''), encrypted_private_data),
        updated_at = timezone('utc', now())
    where id = v_existing.id;
    perform gestor_private.luto_import_rollback_entry(
      target_org_id, target_job_id, 'person', v_existing.id, 'UPDATE',
      jsonb_build_object('status', v_existing.status), jsonb_build_object('status', 'ACTIVE')
    );
    return jsonb_build_object('personId', v_existing.id, 'operation', 'UPDATE');
  end if;

  raise exception using errcode = '23505',
    message = 'Pessoa da carteira com cadastro inativo ou falecido no sistema.';
end;
$$;

-- Vendedor da planilha: pelo código de indicação; sem ele, cria o vendedor
-- (pessoa sem CPF, funcionário e vendedor), como o command_create_seller.
create or replace function gestor_private.luto_import_seller(
  target_org_id uuid,
  target_job_id uuid,
  seller jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_code text := upper(btrim(seller->>'code'));
  v_link gestor.luto_portfolio_import_links%rowtype;
  v_seller uuid;
  v_person uuid;
  v_employee uuid;
  v_referral text;
  v_active boolean := coalesce((seller->>'active')::boolean, true);
begin
  if jsonb_typeof(seller) is distinct from 'object' or nullif(v_code, '') is null then
    return null;
  end if;

  select * into v_link
  from gestor.luto_portfolio_import_links l
  where l.organization_id = target_org_id and l.entity_kind = 'SELLER'
    and l.external_code = v_code and l.status = 'ACTIVE';
  if v_link.id is not null then
    return v_link.entity_id;
  end if;

  select s.id into v_seller
  from gestor.sellers s
  where s.organization_id = target_org_id and upper(s.referral_code::text) = v_code
  limit 1;

  if v_seller is null then
    v_referral := case
      when v_code ~ '^[A-Z0-9_-]{3,30}$' then v_code
      else gestor_private.sales_team_next_referral_code(target_org_id)
    end;
    insert into gestor.people (organization_id, full_name, source, status)
    values (target_org_id, btrim(seller->>'name'), 'IMPORT', 'ACTIVE')
    returning id into v_person;
    insert into gestor.employees (organization_id, person_id, employee_number, department, title, status)
    values (
      target_org_id, v_person,
      case when char_length(v_code) <= 30 and not exists (
        select 1 from gestor.employees e where e.organization_id = target_org_id and e.employee_number = v_code
      ) then v_code end,
      'Comercial', 'Vendedor', case when v_active then 'ACTIVE' else 'INACTIVE' end
    ) returning id into v_employee;
    insert into gestor.sellers (
      organization_id, employee_id, referral_code, status, team_role, status_changed_at
    ) values (
      target_org_id, v_employee, v_referral,
      case when v_active then 'ACTIVE' else 'INACTIVE' end,
      'SELLER', timezone('utc', now())
    ) returning id into v_seller;
    perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'seller', v_seller, 'INSERT',
      null, jsonb_build_object('code', v_code, 'referralCode', v_referral));
  else
    perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'seller', v_seller, 'LINK');
  end if;

  insert into gestor.luto_portfolio_import_links (
    organization_id, entity_kind, external_code, fingerprint, entity_id, import_job_id, details
  ) values (
    target_org_id, 'SELLER', v_code, gestor_private.luto_import_fingerprint(seller), v_seller, target_job_id,
    jsonb_build_object('created', v_person is not null)
  );
  return v_seller;
end;
$$;

-- Família nova: pessoas, contatos, endereço, família, conta e membros.
-- Devolve o contexto usado pelos contratos.
create or replace function gestor_private.luto_import_create_family(
  target_org_id uuid,
  target_job_id uuid,
  actor_profile_id uuid,
  payload jsonb,
  family_fingerprint text,
  owner_seller_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_code text := btrim(payload->>'familyCode');
  v_holder jsonb := payload->'holder';
  v_name text := btrim(v_holder->>'fullName');
  v_result jsonb;
  v_holder_id uuid;
  v_household uuid;
  v_account uuid;
  v_address uuid;
  v_joined date;
  v_dep jsonb;
  v_dep_id uuid;
  v_dependents jsonb := '[]'::jsonb;
  v_contact jsonb;
  v_contract_status text;
begin
  select coalesce(min((c.value->>'adhesionDate')::date), gestor_private.organization_today(target_org_id))
  into v_joined
  from jsonb_array_elements(coalesce(payload->'contracts', '[]'::jsonb)) c;

  v_result := gestor_private.luto_import_person(target_org_id, target_job_id, v_holder);
  v_holder_id := (v_result->>'personId')::uuid;

  -- Contatos e endereço só para pessoa nova (não mexe em cadastro existente).
  if v_result->>'operation' = 'INSERT' then
    for v_contact in select value from jsonb_array_elements(coalesce(v_holder->'contacts', '[]'::jsonb)) loop
      insert into gestor.person_contacts (
        organization_id, person_id, kind, value_ciphertext, value_hash, value_masked, is_primary
      ) values (
        target_org_id, v_holder_id, v_contact->>'kind', v_contact->>'valueCiphertext',
        nullif(v_contact->>'valueHash', ''), v_contact->>'valueMasked',
        coalesce((v_contact->>'isPrimary')::boolean, false)
      );
    end loop;
    if jsonb_typeof(payload->'address') = 'object' then
      insert into gestor.addresses (
        organization_id, person_id, street, number, complement, neighborhood, city, state, postal_code
      ) values (
        target_org_id, v_holder_id, btrim(payload->'address'->>'street'),
        nullif(btrim(coalesce(payload->'address'->>'number', '')), ''),
        nullif(btrim(coalesce(payload->'address'->>'complement', '')), ''),
        nullif(btrim(coalesce(payload->'address'->>'neighborhood', '')), ''),
        btrim(payload->'address'->>'city'), upper(payload->'address'->>'state'),
        nullif(regexp_replace(coalesce(payload->'address'->>'postalCode', ''), '\D', '', 'g'), '')
      ) returning id into v_address;
    end if;
  end if;

  insert into gestor.households (organization_id, display_name, primary_person_id, primary_address_id, status)
  values (target_org_id, 'Família de ' || v_name, v_holder_id, v_address, 'ACTIVE')
  returning id into v_household;
  perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'household', v_household, 'INSERT',
    null, jsonb_build_object('familyCode', v_code));

  insert into gestor.household_members (household_id, person_id, relationship, joined_at, is_primary)
  values (v_household, v_holder_id, 'TITULAR', v_joined, true);

  for v_dep in select value from jsonb_array_elements(coalesce(payload->'dependents', '[]'::jsonb)) loop
    v_result := gestor_private.luto_import_person(target_org_id, target_job_id, v_dep);
    v_dep_id := (v_result->>'personId')::uuid;
    insert into gestor.household_members (household_id, person_id, relationship, joined_at, is_primary)
    values (
      v_household, v_dep_id, upper(btrim(v_dep->>'relationship')),
      coalesce(nullif(v_dep->>'includedAt', '')::date, v_joined), false
    )
    on conflict (household_id, person_id) do nothing;
    v_dependents := v_dependents || jsonb_build_array(jsonb_build_object(
      'personId', v_dep_id,
      'relationship', upper(btrim(v_dep->>'relationship')),
      'funeralCovered', coalesce((v_dep->>'funeralCovered')::boolean, true),
      'telemedicineCovered', v_dep->'telemedicineCovered',
      'includedAt', nullif(v_dep->>'includedAt', '')
    ));
  end loop;

  select case
    when bool_or(c.value->>'status' = 'ATIVO') then 'ACTIVE'
    when bool_or(c.value->>'status' = 'SUSPENSO') then 'SUSPENDED'
    when count(*) > 0 then 'TERMINATED'
    else 'NOT_CONTRACTED'
  end into v_contract_status
  from jsonb_array_elements(coalesce(payload->'contracts', '[]'::jsonb)) c;

  insert into gestor.customer_accounts (
    organization_id, account_kind, household_id, display_name, owner_seller_id,
    customer_origin, registration_status, contract_status, access_status, benefit_status,
    identifier_last4, metadata
  ) values (
    target_org_id, 'HOUSEHOLD', v_household, 'Família de ' || v_name, owner_seller_id,
    'PREEXISTING', 'REGISTERED', v_contract_status, 'NOT_STARTED',
    case v_contract_status when 'ACTIVE' then 'ACTIVE' when 'SUSPENDED' then 'SUSPENDED' else 'NOT_ACTIVATED' end,
    v_holder->>'cpfLast4',
    jsonb_build_object('importSource', 'LUTO_PORTFOLIO', 'importJobId', target_job_id, 'familyCode', v_code)
  ) returning id into v_account;
  perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'customer_account', v_account, 'INSERT');

  insert into gestor.customer_account_members (
    organization_id, customer_account_id, person_id, role, relationship, is_primary, starts_at
  ) values (target_org_id, v_account, v_holder_id, 'TITULAR', 'TITULAR', true, v_joined);
  insert into gestor.customer_account_members (
    organization_id, customer_account_id, person_id, role, relationship, starts_at
  )
  select target_org_id, v_account, hm.person_id, 'MEMBER', hm.relationship, hm.joined_at
  from gestor.household_members hm
  where hm.household_id = v_household and hm.person_id <> v_holder_id;

  insert into gestor.customer_timeline_events (
    organization_id, customer_account_id, event_type, title, description, source, actor_profile_id,
    related_entity_type, related_entity_id, metadata
  ) values (
    target_org_id, v_account, 'CUSTOMER_IMPORTED', 'Carteira importada',
    'Família trazida da carteira da Luto pela importação aprovada.', 'LUTO_IMPORT', actor_profile_id,
    'import_job', target_job_id, jsonb_build_object('familyCode', v_code)
  );

  v_result := jsonb_build_object(
    'householdId', v_household,
    'customerAccountId', v_account,
    'holderPersonId', v_holder_id,
    'dependents', v_dependents
  );

  insert into gestor.luto_portfolio_import_links (
    organization_id, entity_kind, external_code, fingerprint, entity_id, import_job_id, details
  ) values (
    target_org_id, 'FAMILY', v_code, family_fingerprint, v_household, target_job_id, v_result
  );

  return v_result;
end;
$$;

-- Contrato já existente na Luto: pedido, item, contrato, assinatura FUNERAL no
-- estado da planilha, beneficiários, coberturas e mensalidades importadas.
create or replace function gestor_private.luto_import_create_contract(
  target_org_id uuid,
  target_job_id uuid,
  actor_profile_id uuid,
  family jsonb,
  family_code text,
  contract jsonb,
  contract_fingerprint text,
  catalog jsonb,
  seller_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_today date := gestor_private.organization_today(target_org_id);
  v_number text := btrim(contract->>'number');
  v_sheet_status text := contract->>'status';
  v_adhesion date := (contract->>'adhesionDate')::date;
  v_cancel date := case when contract->>'status' = 'CANCELADO' then nullif(contract->>'cancellationDate', '')::date end;
  v_due_day integer := (contract->>'dueDay')::integer;
  v_billing_day integer := least((contract->>'dueDay')::integer, 28);
  v_monthly bigint := (contract->>'monthlyCents')::bigint;
  v_plan jsonb := contract->'plan';
  v_grace integer;
  v_grace_source text;
  v_wait_end date;
  v_status text;
  v_order_status text;
  v_item_status text;
  v_member_status text;
  v_coverage_status text;
  v_household uuid := (family->>'householdId')::uuid;
  v_account uuid := (family->>'customerAccountId')::uuid;
  v_holder uuid := (family->>'holderPersonId')::uuid;
  v_telemedicine boolean := coalesce((contract->'plan'->>'includesTelemedicine')::boolean, false);
  v_order uuid;
  v_item uuid;
  v_contract uuid;
  v_sub uuid;
  v_agreement uuid;
  v_dep jsonb;
  v_import jsonb;
  v_benefits jsonb;
  v_pricing jsonb;
  v_terms jsonb := gestor_private.plan_late_terms(target_org_id);
  v_late_fee integer;
  v_late_interest integer;
  v_paid integer := 0;
  v_open integer := 0;
  v_overdue integer := 0;
  v_cancelled integer := 0;
  v_installments integer;
begin
  if gestor_private.luto_import_int(v_plan->'graceDays', 'carência') is not null then
    v_grace := (v_plan->>'graceDays')::integer;
    v_grace_source := 'PLANILHA';
  else
    v_grace := coalesce((catalog->>'waitingPeriodDays')::integer, 0);
    v_grace_source := 'CATALOGO';
  end if;
  v_wait_end := v_adhesion + v_grace;

  v_status := case v_sheet_status when 'ATIVO' then 'ACTIVE' when 'SUSPENSO' then 'SUSPENDED' else 'CANCELLED' end;
  v_order_status := case v_sheet_status when 'CANCELADO' then 'CANCELLED' else 'ACTIVE' end;
  v_item_status := v_status;
  v_member_status := v_status;
  v_coverage_status := v_status;
  v_late_fee := coalesce(
    nullif(contract->>'lateFeeBasisPoints', '')::integer,
    (v_terms->>'lateFeeBasisPoints')::integer, 0);
  v_late_interest := coalesce(
    nullif(contract->>'lateInterestMonthlyBasisPoints', '')::integer,
    (v_terms->>'lateInterestMonthlyBasisPoints')::integer, 0);

  v_import := jsonb_build_object(
    'source', 'LUTO_PORTFOLIO',
    'importJobId', target_job_id,
    'familyCode', family_code,
    'contractNumber', v_number,
    'sheetStatus', v_sheet_status,
    'importedAt', timezone('utc', now())
  );
  v_pricing := jsonb_build_object(
    'source', 'LUTO_PORTFOLIO',
    'monthlyCents', v_monthly,
    'planCode', v_plan->>'code',
    'planName', v_plan->>'name',
    'planMonthlyCents', v_plan->'monthlyCents',
    'adhesionCents', v_plan->'adhesionCents',
    'adhesionInstallments', v_plan->'adhesionInstallments',
    'paymentMethod', contract->'paymentMethod',
    'lateFeeBasisPoints', v_late_fee,
    'lateInterestMonthlyBasisPoints', v_late_interest,
    'lateTermsSource', case
      when contract ? 'lateFeeBasisPoints' or contract ? 'lateInterestMonthlyBasisPoints' then 'PLANILHA'
      else coalesce(v_terms->>'source', 'PENDENTE_CLIENTE')
    end
  );

  select coalesce(jsonb_agg(jsonb_build_object(
      'benefitCode', b.code::text,
      'name', b.name,
      'included', pvb.included,
      'waitingPeriodDays', case when v_grace_source = 'PLANILHA' then v_grace
        else coalesce(pvb.waiting_period_days, v_grace) end,
      'waitingPeriodEndsAt', v_adhesion + case when v_grace_source = 'PLANILHA' then v_grace
        else coalesce(pvb.waiting_period_days, v_grace) end
    ) order by b.code::text), '[]'::jsonb)
  into v_benefits
  from gestor.product_version_benefits pvb
  join gestor.benefits b on b.id = pvb.benefit_id and b.organization_id = target_org_id
  where pvb.product_version_id = (catalog->>'productVersionId')::uuid;

  insert into gestor.orders (
    organization_id, household_id, seller_id, offer_id, number, status, source,
    pricing_snapshot, total_first_cycle_cents, recurring_total_cents, customer_account_id
  ) values (
    target_org_id, v_household, seller_id, (catalog->>'offerId')::uuid,
    gestor_private.next_number(target_org_id, 'ORDER'), v_order_status, 'IMPORT',
    v_pricing || jsonb_build_object('import', v_import), 0, v_monthly, v_account
  ) returning id into v_order;
  perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'order', v_order, 'INSERT');

  insert into gestor.order_items (
    organization_id, order_id, product_id, product_version_id, pricing_rule_id, product_code,
    status, pricing_snapshot, first_cycle_cents, recurring_cents
  ) values (
    target_org_id, v_order, (catalog->>'productId')::uuid, (catalog->>'productVersionId')::uuid,
    (catalog->>'pricingRuleId')::uuid, 'FUNERAL', v_item_status, v_pricing, 0, v_monthly
  ) returning id into v_item;

  insert into gestor.contracts (
    organization_id, order_id, order_item_id, household_id, number, contract_type, status,
    template_snapshot, product_snapshot, pricing_snapshot, coverage_snapshot,
    signed_at, active_at, cancelled_at, cancellation_reason, legacy_source, customer_account_id
  ) values (
    target_org_id, v_order, v_item, v_household, v_number, 'FUNERAL', v_status,
    jsonb_build_object('legacyContract', true, 'import', v_import),
    jsonb_build_object(
      'productId', catalog->>'productId',
      'productVersionId', catalog->>'productVersionId',
      'pricingRuleId', catalog->>'pricingRuleId',
      'productCode', 'FUNERAL',
      'importedPlan', v_plan
    ),
    v_pricing,
    jsonb_build_object(
      'waitingPeriodDays', v_grace,
      'waitingPeriodBasis', 'ADHESION_DATE',
      'waitingPeriodSource', v_grace_source,
      'waitingPeriodStartsAt', v_adhesion,
      'waitingPeriodEndsAt', v_wait_end,
      'benefits', v_benefits
    ),
    (v_adhesion + time '12:00') at time zone 'America/Sao_Paulo',
    (v_adhesion + time '12:00') at time zone 'America/Sao_Paulo',
    case when v_cancel is not null then (v_cancel + time '12:00') at time zone 'America/Sao_Paulo' end,
    case when v_cancel is not null then 'Cancelado na Luto antes da importação.' end,
    true,
    v_account
  ) returning id into v_contract;
  perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'contract', v_contract, 'INSERT',
    null, jsonb_build_object('number', v_number));

  insert into gestor.subscriptions (
    organization_id, order_item_id, contract_id, household_id, product_id, product_version_id,
    product_code, status, starts_at, waiting_period_ends_at, suspended_at, suspension_reason,
    cancelled_at, cancellation_reason, billing_day, recurring_amount_cents, snapshot,
    active_at, customer_account_id
  ) values (
    target_org_id, v_item, v_contract, v_household, (catalog->>'productId')::uuid,
    (catalog->>'productVersionId')::uuid, 'FUNERAL', v_status, v_adhesion, v_wait_end,
    case when v_status = 'SUSPENDED' then timezone('utc', now()) end,
    case when v_status = 'SUSPENDED' then 'Suspenso na Luto antes da importação.' end,
    case when v_cancel is not null then (v_cancel + time '12:00') at time zone 'America/Sao_Paulo' end,
    case when v_cancel is not null then 'Cancelado na Luto antes da importação.' end,
    v_billing_day, v_monthly,
    jsonb_build_object(
      'productId', catalog->>'productId',
      'productVersionId', catalog->>'productVersionId',
      'pricingRuleId', catalog->>'pricingRuleId',
      'productCode', 'FUNERAL',
      'import', v_import,
      'importedPlan', v_plan,
      'pricing', v_pricing,
      'originalDueDay', v_due_day,
      'waitingPeriod', jsonb_build_object(
        'days', v_grace, 'basis', 'ADHESION_DATE', 'source', v_grace_source,
        'startsAt', v_adhesion, 'endsAt', v_wait_end
      ),
      -- Telemedicina: não é ativada aqui (sem LSX/MobiMedical). Fica anotada
      -- para a frente da telemedicina.
      'telemedicine', jsonb_build_object(
        'includedInPlan', v_telemedicine,
        'provisioning', case when v_telemedicine then 'PENDENTE' else 'NAO_INCLUIDA' end
      ),
      'billing', jsonb_build_object('futureAgreement', false, 'reason', 'IMPORT_DEFAULT_OFF')
    ),
    case when v_status in ('ACTIVE', 'SUSPENDED') then (v_adhesion + time '12:00') at time zone 'America/Sao_Paulo' end,
    v_account
  ) returning id into v_sub;
  perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'subscription', v_sub, 'INSERT');

  -- Titular assina e é o primeiro beneficiário.
  insert into gestor.contract_parties (
    organization_id, contract_id, person_id, role, relationship, billable, included_at
  ) values (target_org_id, v_contract, v_holder, 'CONTRACTING_PARTY', 'TITULAR', false, v_adhesion);
  insert into gestor.contract_parties (
    organization_id, contract_id, person_id, role, relationship, billable, included_at,
    excluded_at, exclusion_reason, waiting_period_starts_at, waiting_period_ends_at
  ) values (
    target_org_id, v_contract, v_holder, 'PRIMARY_HOLDER', 'TITULAR', true, v_adhesion,
    v_cancel, case when v_cancel is not null then 'Contrato cancelado' end, v_adhesion, v_wait_end
  );
  insert into gestor.subscription_members (
    organization_id, subscription_id, person_id, role, relationship, billable, status,
    starts_at, waiting_period_ends_at, ends_at
  ) values (
    target_org_id, v_sub, v_holder, 'PRIMARY_HOLDER', 'TITULAR', true, v_member_status,
    v_adhesion, v_wait_end, v_cancel
  );

  -- Dependentes com cobertura funeral (cobertura_funeral = NAO fica de fora).
  for v_dep in select value from jsonb_array_elements(coalesce(family->'dependents', '[]'::jsonb)) loop
    continue when not coalesce((v_dep->>'funeralCovered')::boolean, true);
    insert into gestor.subscription_members (
      organization_id, subscription_id, person_id, role, relationship, billable, status,
      starts_at, waiting_period_ends_at, ends_at
    ) values (
      target_org_id, v_sub, (v_dep->>'personId')::uuid, 'DEPENDENT', v_dep->>'relationship', true,
      v_member_status, greatest(v_adhesion, coalesce(nullif(v_dep->>'includedAt', '')::date, v_adhesion)),
      greatest(v_adhesion, coalesce(nullif(v_dep->>'includedAt', '')::date, v_adhesion)) + v_grace,
      v_cancel
    ) on conflict (subscription_id, person_id) do nothing;
    insert into gestor.contract_parties (
      organization_id, contract_id, person_id, role, relationship, billable, included_at,
      excluded_at, exclusion_reason, waiting_period_starts_at, waiting_period_ends_at
    ) values (
      target_org_id, v_contract, (v_dep->>'personId')::uuid, 'DEPENDENT', v_dep->>'relationship', true,
      greatest(v_adhesion, coalesce(nullif(v_dep->>'includedAt', '')::date, v_adhesion)),
      v_cancel, case when v_cancel is not null then 'Contrato cancelado' end,
      greatest(v_adhesion, coalesce(nullif(v_dep->>'includedAt', '')::date, v_adhesion)),
      greatest(v_adhesion, coalesce(nullif(v_dep->>'includedAt', '')::date, v_adhesion)) + v_grace
    ) on conflict (contract_id, person_id, role) do nothing;
  end loop;

  insert into gestor.funeral_coverages (
    organization_id, subscription_id, benefit_id, included, limits_snapshot,
    waiting_period_ends_at, provider_reference, status
  )
  select
    target_org_id, v_sub, pvb.benefit_id, pvb.included, pvb.limits,
    v_adhesion + case when v_grace_source = 'PLANILHA' then v_grace
      else coalesce(pvb.waiting_period_days, v_grace) end,
    b.provider_reference, v_coverage_status
  from gestor.product_version_benefits pvb
  join gestor.benefits b on b.id = pvb.benefit_id and b.organization_id = target_org_id
  where pvb.product_version_id = (catalog->>'productVersionId')::uuid;

  -- Mensalidades da planilha: acordo MIGRATION em DRAFT (fora da cobrança).
  v_installments := jsonb_array_length(coalesce(contract->'installments', '[]'::jsonb));
  if v_installments > 0 then
    insert into gestor.billing_agreements (
      organization_id, number, agreement_kind, source_kind, order_id, household_id,
      customer_account_id, status, starts_at, ends_at, first_due_date, due_day,
      late_fee_basis_points, daily_interest_basis_points, grace_days, terms_snapshot, metadata
    )
    select
      target_org_id, gestor_private.next_number(target_org_id, 'PLAN_BILLING'), 'RECURRING', 'MIGRATION',
      v_order, v_household, v_account, 'DRAFT', v_adhesion, v_cancel,
      min((i.value->>'dueDate')::date), v_billing_day,
      v_late_fee, 0, coalesce((v_terms->>'graceDays')::integer, 0),
      jsonb_build_object(
        'displayName', 'Mensalidades importadas',
        'productCode', 'FUNERAL',
        'lateInterestMonthlyBasisPoints', v_late_interest,
        'lateTermsSource', v_pricing->>'lateTermsSource',
        'dueDay', v_billing_day,
        'imported', true
      ),
      v_import || jsonb_build_object(
        'subscriptionId', v_sub,
        'contractId', v_contract,
        'collectionReleased', false
      )
    from jsonb_array_elements(contract->'installments') i
    returning id into v_agreement;
    perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'billing_agreement', v_agreement, 'INSERT',
      null, jsonb_build_object('sourceKind', 'MIGRATION'));

    insert into gestor.receivable_obligations (
      organization_id, billing_agreement_id, sequence, period_start, period_end, due_date,
      description, original_amount_cents, paid_amount_cents, status, source_snapshot
    )
    select
      target_org_id, v_agreement,
      row_number() over (order by i.value->>'competence')::integer,
      (i.value->>'competence' || '-01')::date,
      ((i.value->>'competence' || '-01')::date + interval '1 month - 1 day')::date,
      (i.value->>'dueDate')::date,
      'Mensalidade ' || substr(i.value->>'competence', 6, 2) || '/' || substr(i.value->>'competence', 1, 4)
        || ' (importada)',
      (i.value->>'amountCents')::bigint,
      coalesce(nullif(i.value->>'paidCents', '')::bigint, 0),
      case
        when coalesce(nullif(i.value->>'paidCents', '')::bigint, 0) >= (i.value->>'amountCents')::bigint then 'PAID'
        when v_cancel is not null and (i.value->>'dueDate')::date > v_cancel then 'CANCELLED'
        when coalesce(nullif(i.value->>'paidCents', '')::bigint, 0) > 0 then 'PARTIALLY_PAID'
        when (i.value->>'dueDate')::date < v_today then 'OVERDUE'
        else 'OPEN'
      end,
      jsonb_build_object(
        'imported', true,
        'importSource', 'LUTO_PORTFOLIO',
        'importJobId', target_job_id,
        'contractNumber', v_number,
        'competence', i.value->>'competence',
        'paidOutsideSystem', coalesce(nullif(i.value->>'paidCents', '')::bigint, 0) > 0,
        'paidAt', nullif(i.value->>'paidAt', ''),
        'paymentMethod', i.value->'paymentMethod',
        'neverSendToGateway', coalesce(nullif(i.value->>'paidCents', '')::bigint, 0) >= (i.value->>'amountCents')::bigint,
        'collectable', false
      )
    from jsonb_array_elements(contract->'installments') i;

    select
      count(*) filter (where ro.status = 'PAID'),
      count(*) filter (where ro.status in ('OPEN', 'PARTIALLY_PAID') and ro.due_date >= v_today),
      count(*) filter (where ro.status = 'OVERDUE' or (ro.status = 'PARTIALLY_PAID' and ro.due_date < v_today)),
      count(*) filter (where ro.status = 'CANCELLED')
    into v_paid, v_open, v_overdue, v_cancelled
    from gestor.receivable_obligations ro
    where ro.billing_agreement_id = v_agreement;
  end if;

  insert into gestor.luto_portfolio_import_links (
    organization_id, entity_kind, external_code, fingerprint, entity_id, import_job_id, details
  ) values (
    target_org_id, 'CONTRACT', v_number, contract_fingerprint, v_contract, target_job_id,
    jsonb_build_object(
      'familyCode', family_code,
      'orderId', v_order,
      'subscriptionId', v_sub,
      'migrationAgreementId', v_agreement,
      'sheetStatus', v_sheet_status
    )
  );

  return jsonb_build_object(
    'number', v_number,
    'status', 'IMPORTED',
    'contractId', v_contract,
    'subscriptionId', v_sub,
    'subscriptionStatus', v_status,
    'migrationAgreementId', v_agreement,
    'paidInstallments', v_paid,
    'openInstallments', v_open,
    'overdueInstallments', v_overdue,
    'cancelledInstallments', v_cancelled
  );
end;
$$;

-- Libera a cobrança das mensalidades em aberto importadas de um contrato:
-- o acordo MIGRATION sai de DRAFT para ACTIVE. As pagas continuam PAID e nunca
-- são cobradas (command_create_universal_charge só aceita em aberto).
create or replace function gestor_private.luto_import_release_open(
  target_org_id uuid,
  target_job_id uuid,
  target_agreement_id uuid,
  actor_profile_id uuid
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := gestor_private.organization_today(target_org_id);
  v_count integer := 0;
begin
  update gestor.billing_agreements ba
  set status = 'ACTIVE',
      metadata = ba.metadata || jsonb_build_object(
        'collectionReleased', true,
        'collectionReleasedAt', timezone('utc', now()),
        'collectionReleasedBy', actor_profile_id
      ),
      updated_at = timezone('utc', now())
  where ba.id = target_agreement_id and ba.organization_id = target_org_id
    and ba.source_kind = 'MIGRATION' and ba.status = 'DRAFT';
  if not found then
    return 0;
  end if;

  update gestor.receivable_obligations ro
  set status = case when ro.status = 'OPEN' and ro.due_date < v_today then 'OVERDUE' else ro.status end,
      source_snapshot = ro.source_snapshot || jsonb_build_object('collectable', true),
      updated_at = timezone('utc', now())
  where ro.billing_agreement_id = target_agreement_id
    and ro.status in ('OPEN', 'OVERDUE', 'PARTIALLY_PAID');
  get diagnostics v_count = row_count;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, new_data, metadata
  ) values (
    target_org_id, actor_profile_id, 'LUTO_IMPORT', 'billing_agreements', target_agreement_id::text,
    'STATE_TRANSITION', jsonb_build_object('status', 'ACTIVE'),
    jsonb_build_object('importJobId', target_job_id, 'openInstallmentsReleased', v_count)
  );
  return v_count;
end;
$$;

-- Acordo SUBSCRIPTION das mensalidades futuras de uma assinatura ATIVA
-- importada. Começa no mês seguinte à última competência importada (nunca
-- antes do próximo vencimento): a mesma competência não é cobrada duas vezes.
create or replace function gestor_private.luto_import_future_billing(
  target_org_id uuid,
  target_job_id uuid,
  target_subscription_id uuid,
  actor_profile_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sub gestor.subscriptions%rowtype;
  v_order uuid;
  v_today date := gestor_private.organization_today(target_org_id);
  v_day integer;
  v_first date;
  v_last_competence date;
  v_terms jsonb;
  v_agreement uuid;
  v_schedule uuid;
  v_generated integer;
begin
  select * into v_sub
  from gestor.subscriptions s
  where s.id = target_subscription_id and s.organization_id = target_org_id
  for update;
  if v_sub.id is null or v_sub.status <> 'ACTIVE' then
    return jsonb_build_object('created', false, 'skipped', 'SUBSCRIPTION_NOT_ACTIVE');
  end if;
  if exists (
    select 1 from gestor.billing_agreements ba
    where ba.subscription_id = v_sub.id and ba.status <> 'CANCELLED'
  ) then
    return jsonb_build_object('created', false, 'skipped', 'ALREADY_HAS_AGREEMENT');
  end if;
  if coalesce(v_sub.recurring_amount_cents, 0) <= 0 then
    return jsonb_build_object('created', false, 'skipped', 'NO_AMOUNT');
  end if;

  select oi.order_id into v_order from gestor.order_items oi where oi.id = v_sub.order_item_id;
  v_day := coalesce(v_sub.billing_day, least(extract(day from v_today)::integer, 28));
  v_first := gestor_private.plan_due_date(v_today, v_day, 0);
  if v_first < v_today then
    v_first := gestor_private.plan_due_date(v_today, v_day, 1);
  end if;

  select max(ro.period_start) into v_last_competence
  from gestor.receivable_obligations ro
  join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
  where ba.organization_id = target_org_id
    and ba.source_kind = 'MIGRATION'
    and ba.status <> 'CANCELLED'
    and ba.metadata->>'subscriptionId' = v_sub.id::text;
  if v_last_competence is not null and date_trunc('month', v_first) <= date_trunc('month', v_last_competence) then
    v_first := gestor_private.plan_due_date(v_last_competence, v_day, 1);
  end if;

  v_terms := coalesce(v_sub.snapshot->'pricing', '{}'::jsonb);

  insert into gestor.billing_agreements (
    organization_id, number, agreement_kind, source_kind, subscription_id, order_id,
    household_id, customer_account_id, status, starts_at, first_due_date, due_day,
    late_fee_basis_points, daily_interest_basis_points, grace_days, terms_snapshot, metadata
  ) values (
    target_org_id, gestor_private.next_number(target_org_id, 'PLAN_BILLING'), 'RECURRING', 'SUBSCRIPTION',
    v_sub.id, v_order, v_sub.household_id, v_sub.customer_account_id, 'ACTIVE', v_today, v_first, v_day,
    least(coalesce(nullif(v_terms->>'lateFeeBasisPoints', '')::integer, 0), 200), 0,
    coalesce((gestor_private.plan_late_terms(target_org_id)->>'graceDays')::integer, 0),
    jsonb_build_object(
      'displayName', 'Plano funerário',
      'productCode', 'FUNERAL',
      'lateInterestMonthlyBasisPoints', coalesce(nullif(v_terms->>'lateInterestMonthlyBasisPoints', '')::integer, 0),
      'lateTermsSource', coalesce(v_terms->>'lateTermsSource', 'PENDENTE_CLIENTE'),
      'maintenanceStartsAt', 'IMPORTED_PORTFOLIO',
      'dueDay', v_day,
      'dueDaySource', 'IMPORT',
      'startsAfterCompetence', v_last_competence
    ),
    jsonb_build_object('createdBy', 'gestor_private.luto_import_future_billing', 'importJobId', target_job_id)
  ) returning id into v_agreement;
  perform gestor_private.luto_import_rollback_entry(target_org_id, target_job_id, 'billing_agreement', v_agreement, 'INSERT',
    null, jsonb_build_object('sourceKind', 'SUBSCRIPTION'));

  insert into gestor.billing_agreement_schedules (
    organization_id, billing_agreement_id, code, frequency, first_due_date,
    generation_horizon_days, status, configuration
  ) values (
    target_org_id, v_agreement, 'MENSAL', 'MONTHLY', v_first, 62, 'ACTIVE',
    jsonb_build_object('kind', 'MONTHLY')
  ) returning id into v_schedule;

  insert into gestor.billing_components (
    organization_id, billing_agreement_id, billing_schedule_id, code, component_kind, label,
    calculation_mode, amount_cents, frequency, starts_at, priority, configuration
  ) values (
    target_org_id, v_agreement, v_schedule, 'FUNERAL_MAINTENANCE', 'RECURRING_FEE', 'Mensalidade do plano',
    'FIXED', v_sub.recurring_amount_cents, 'MONTHLY', v_first, 11,
    jsonb_build_object('cadence', 'RECURRING', 'productCode', 'FUNERAL', 'lineType', 'MAINTENANCE')
  );

  v_generated := coalesce((gestor_private.generate_billing_obligations(
    v_schedule, greatest(v_first, v_today + 62)
  )->>'generated')::integer, 0);
  perform gestor_private.open_plan_obligations(target_org_id, v_today, v_agreement);

  update gestor.subscriptions
  set snapshot = snapshot || jsonb_build_object('billing', jsonb_build_object(
        'futureAgreement', true, 'billingAgreementId', v_agreement, 'firstDueDate', v_first)),
      updated_at = timezone('utc', now())
  where id = v_sub.id;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, new_data, metadata
  ) values (
    target_org_id, actor_profile_id, 'LUTO_IMPORT', 'billing_agreements', v_agreement::text, 'INSERT',
    jsonb_build_object('subscriptionId', v_sub.id, 'firstDueDate', v_first, 'dueDay', v_day),
    jsonb_build_object('importJobId', target_job_id, 'obligationsGenerated', v_generated)
  );

  return jsonb_build_object(
    'created', true, 'billingAgreementId', v_agreement, 'firstDueDate', v_first,
    'obligationsGenerated', v_generated
  );
end;
$$;

-- Resumo do lote sem dado pessoal (códigos de família, números de contrato,
-- situações e mensagens).
create or replace function gestor_private.luto_import_job_view(target_job_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'importJobId', i.import_job_id,
    'status', i.status,
    'families', i.families,
    'contracts', i.contracts,
    'conflicts', i.conflicts,
    'options', i.options,
    'summary', i.summary,
    'stagedAt', i.staged_at,
    'approvedAt', i.approved_at,
    'approvedBy', i.approved_by,
    'committedAt', i.committed_at,
    'rolledBackAt', i.rolled_back_at,
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'familyCode', f.family_code,
        'status', f.stage_status,
        'commitStatus', f.commit_status,
        'contracts', coalesce((
          select jsonb_agg(c.value - 'fingerprint') from jsonb_array_elements(f.check_result->'contracts') c
        ), '[]'::jsonb),
        'messages', coalesce(f.check_result->'messages', '[]'::jsonb)
      ) order by f.row_number)
      from gestor.luto_portfolio_import_families f
      where f.import_job_id = i.import_job_id
    ), '[]'::jsonb)
  )
  from gestor.luto_portfolio_imports i
  where i.import_job_id = target_job_id;
$$;

-- ---------------------------------------------------------------------------
-- 3. Comandos (só service_role, pela Edge Function luto-import)
-- ---------------------------------------------------------------------------

-- Prepara (ou continua, em partes) o lote. Não cria família nem contrato.
-- input: {organizationId, actorProfileId, fileSha256, fileName, importJobId?,
--         families: [payload], report?}
create or replace function gestor.command_stage_luto_portfolio_import(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid := gestor_private.luto_import_uuid(input, 'organizationId');
  v_actor uuid := gestor_private.luto_import_uuid(input, 'actorProfileId');
  v_job_id uuid := gestor_private.luto_import_uuid(input, 'importJobId');
  v_sha text := lower(nullif(btrim(coalesce(input->>'fileSha256', '')), ''));
  v_families jsonb := coalesce(input->'families', '[]'::jsonb);
  v_today date;
  v_import gestor.luto_portfolio_imports%rowtype;
  v_family jsonb;
  v_check jsonb;
  v_row integer;
  v_results jsonb := '[]'::jsonb;
begin
  perform gestor_private.luto_import_guard(v_org, v_actor, 'customers.write');
  if jsonb_typeof(v_families) <> 'array' or jsonb_array_length(v_families) > 500 then
    raise exception 'Envie de 1 a 500 famílias por vez.' using errcode = '22023';
  end if;
  v_today := gestor_private.organization_today(v_org);

  perform pg_advisory_xact_lock(hashtextextended('luto-import:' || v_org::text, 0));

  if v_job_id is null then
    if v_sha is null or v_sha !~ '^[0-9a-f]{64}$' then
      raise exception 'fileSha256 inválido.' using errcode = '22023';
    end if;
    insert into gestor.import_jobs (
      organization_id, import_type, file_name, file_sha256, status, report, started_by, started_at
    ) values (
      v_org, 'LUTO_PORTFOLIO',
      left(coalesce(nullif(btrim(coalesce(input->>'fileName', '')), ''), 'carteira-luto.csv'), 200),
      v_sha, 'VALIDATED',
      coalesce(input->'report', '{}'::jsonb) - 'families',
      v_actor, timezone('utc', now())
    )
    on conflict (organization_id, import_type, file_sha256) do update
    set status = case
          when gestor.import_jobs.status in ('COMPLETED', 'COMPLETED_WITH_ERRORS') then gestor.import_jobs.status
          else 'VALIDATED'
        end,
        completed_at = case
          when gestor.import_jobs.status in ('COMPLETED', 'COMPLETED_WITH_ERRORS') then gestor.import_jobs.completed_at
        end
    returning id into v_job_id;
  elsif not exists (
    select 1 from gestor.import_jobs j
    where j.id = v_job_id and j.organization_id = v_org and j.import_type = 'LUTO_PORTFOLIO'
  ) then
    raise exception 'Lote de importação não encontrado.' using errcode = '22023';
  end if;

  insert into gestor.luto_portfolio_imports (import_job_id, organization_id, status, staged_by, staged_at)
  values (v_job_id, v_org, 'STAGED', v_actor, timezone('utc', now()))
  on conflict (import_job_id) do nothing;

  select * into v_import from gestor.luto_portfolio_imports where import_job_id = v_job_id for update;
  if v_import.status = 'COMMITTED' then
    -- Mesmos arquivos de um lote já gravado: nada a preparar.
    return gestor_private.luto_import_job_view(v_job_id) || jsonb_build_object('alreadyCommitted', true);
  end if;

  -- Toda parte nova invalida a aprovação anterior.
  update gestor.luto_portfolio_imports
  set status = 'STAGED', approved_by = null, approved_at = null, options = '{}'::jsonb,
      staged_by = v_actor, staged_at = timezone('utc', now()),
      rolled_back_by = null, rolled_back_at = null, rollback_reason = null
  where import_job_id = v_job_id;
  update gestor.import_jobs set status = 'VALIDATED', completed_at = null where id = v_job_id;

  for v_family in select value from jsonb_array_elements(v_families) loop
    perform gestor_private.luto_import_validate_family(v_family, v_today);
    v_row := coalesce(nullif(v_family->>'sourceLine', '')::integer, 0);
    if v_row < 1 then
      select coalesce(max(f.row_number), 0) + 1 into v_row
      from gestor.luto_portfolio_import_families f where f.import_job_id = v_job_id;
    end if;

    insert into gestor.luto_portfolio_import_families (
      organization_id, import_job_id, family_code, row_number, payload, family_fingerprint,
      holder_cpf_hash, contract_numbers, stage_status, commit_status, check_result
    ) values (
      v_org, v_job_id, btrim(v_family->>'familyCode'), v_row, v_family,
      gestor_private.luto_import_family_fingerprint(v_family),
      v_family->'holder'->>'cpfHash',
      array(select btrim(c.value->>'number') from jsonb_array_elements(coalesce(v_family->'contracts', '[]'::jsonb)) c),
      'NEW', 'PENDING', '{}'::jsonb
    )
    on conflict (import_job_id, family_code) do update
    set row_number = excluded.row_number,
        payload = excluded.payload,
        family_fingerprint = excluded.family_fingerprint,
        holder_cpf_hash = excluded.holder_cpf_hash,
        contract_numbers = excluded.contract_numbers,
        stage_status = 'NEW',
        commit_status = 'PENDING';
  end loop;

  -- Confere as famílias desta parte contra o banco e contra as outras partes
  -- do lote (contrato ou titular repetido marca a família desta parte).
  for v_family in
    select f.payload from gestor.luto_portfolio_import_families f
    where f.import_job_id = v_job_id and f.payload is not null
      and f.family_code in (
        select btrim(x.value->>'familyCode') from jsonb_array_elements(v_families) x
      )
    order by f.row_number
  loop
    v_check := gestor_private.luto_import_check_family(v_org, v_job_id, v_family);
    update gestor.luto_portfolio_import_families f
    set stage_status = v_check->>'status', check_result = v_check
    where f.import_job_id = v_job_id and f.family_code = v_check->>'familyCode';
  end loop;

  update gestor.luto_portfolio_imports i
  set families = s.families, contracts = s.contracts, conflicts = s.conflicts
  from (
    select count(*)::integer as families,
           coalesce(sum(cardinality(f.contract_numbers)), 0)::integer as contracts,
           (count(*) filter (where f.stage_status = 'CONFLICT'))::integer as conflicts
    from gestor.luto_portfolio_import_families f
    where f.import_job_id = v_job_id
  ) s
  where i.import_job_id = v_job_id;
  update gestor.import_jobs j
  set total_rows = i.families,
      valid_rows = i.families - i.conflicts,
      invalid_rows = i.conflicts
  from gestor.luto_portfolio_imports i
  where j.id = v_job_id and i.import_job_id = v_job_id;

  return gestor_private.luto_import_job_view(v_job_id);
end;
$$;

-- Aprovação do administrador (admin.full). Confere que não há conflito e que
-- o número de famílias é o que a pessoa viu na tela.
-- input: {organizationId, actorProfileId, importJobId, expectedFamilies,
--         options: {createFutureBilling?: false, releaseOpenInstallments?: false}}
create or replace function gestor.command_approve_luto_portfolio_import(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid := gestor_private.luto_import_uuid(input, 'organizationId');
  v_actor uuid := gestor_private.luto_import_uuid(input, 'actorProfileId');
  v_job_id uuid := gestor_private.luto_import_uuid(input, 'importJobId');
  v_import gestor.luto_portfolio_imports%rowtype;
  v_options jsonb;
begin
  perform gestor_private.luto_import_guard(v_org, v_actor, 'admin.full');
  select * into v_import
  from gestor.luto_portfolio_imports i
  where i.import_job_id = v_job_id and i.organization_id = v_org
  for update;
  if v_import.import_job_id is null then
    raise exception 'Lote de importação não encontrado.' using errcode = '22023';
  end if;
  if v_import.status <> 'STAGED' then
    raise exception 'Este lote não está aguardando aprovação (situação %).', v_import.status using errcode = '55000';
  end if;
  if v_import.families = 0 then
    raise exception 'Lote sem famílias.' using errcode = '22023';
  end if;
  if v_import.conflicts > 0 then
    raise exception 'O lote tem % família(s) em conflito. Corrija e prepare de novo.', v_import.conflicts
      using errcode = '23505';
  end if;
  if nullif(input->>'expectedFamilies', '') is null
     or (input->>'expectedFamilies') !~ '^[0-9]+$'
     or (input->>'expectedFamilies')::integer <> v_import.families then
    raise exception 'O número de famílias aprovado não confere com o lote preparado.' using errcode = '22023';
  end if;

  v_options := jsonb_build_object(
    'createFutureBilling', coalesce((input->'options'->>'createFutureBilling')::boolean, false),
    'releaseOpenInstallments', coalesce((input->'options'->>'releaseOpenInstallments')::boolean, false)
  );

  update gestor.luto_portfolio_imports
  set status = 'APPROVED', approved_by = v_actor, approved_at = timezone('utc', now()), options = v_options
  where import_job_id = v_job_id;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name, record_id, operation, new_data, metadata
  ) values (
    v_org, v_actor, nullif(input->>'requestId', ''), 'LUTO_IMPORT', 'luto_portfolio_imports', v_job_id::text,
    'STATE_TRANSITION', jsonb_build_object('status', 'APPROVED', 'options', v_options),
    jsonb_build_object('families', v_import.families, 'contracts', v_import.contracts)
  );

  return gestor_private.luto_import_job_view(v_job_id);
end;
$$;

-- Gravação em lote, numa transação só. Um conflito (dados diferentes do que
-- já foi gravado) para o lote inteiro e nada é gravado.
-- input: {organizationId, actorProfileId, importJobId}
create or replace function gestor.command_commit_luto_portfolio_import(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid := gestor_private.luto_import_uuid(input, 'organizationId');
  v_actor uuid := gestor_private.luto_import_uuid(input, 'actorProfileId');
  v_job_id uuid := gestor_private.luto_import_uuid(input, 'importJobId');
  v_import gestor.luto_portfolio_imports%rowtype;
  v_staged record;
  v_check jsonb;
  v_catalog jsonb;
  v_family jsonb;
  v_link gestor.luto_portfolio_import_links%rowtype;
  v_contract jsonb;
  v_ccheck jsonb;
  v_result jsonb;
  v_contract_results jsonb;
  v_owner uuid;
  v_seller uuid;
  v_future jsonb;
  v_families_imported integer := 0;
  v_families_skipped integer := 0;
  v_contracts_imported integer := 0;
  v_contracts_skipped integer := 0;
  v_paid integer := 0;
  v_open integer := 0;
  v_overdue integer := 0;
  v_future_created integer := 0;
  v_released integer := 0;
  v_summary jsonb;
begin
  perform gestor_private.luto_import_guard(v_org, v_actor, 'admin.full');
  perform pg_advisory_xact_lock(hashtextextended('luto-import:' || v_org::text, 0));

  select * into v_import
  from gestor.luto_portfolio_imports i
  where i.import_job_id = v_job_id and i.organization_id = v_org
  for update;
  if v_import.import_job_id is null then
    raise exception 'Lote de importação não encontrado.' using errcode = '22023';
  end if;
  if v_import.status = 'COMMITTED' then
    return gestor_private.luto_import_job_view(v_job_id) || jsonb_build_object('alreadyCommitted', true);
  end if;
  if v_import.status <> 'APPROVED' then
    raise exception 'O lote precisa ser aprovado por um administrador antes de gravar.' using errcode = '55000';
  end if;

  v_catalog := gestor_private.luto_import_catalog(v_org);
  perform set_config('gestor_private.audit_source', 'LUTO_IMPORT', true);

  for v_staged in
    select f.* from gestor.luto_portfolio_import_families f
    where f.import_job_id = v_job_id
    order by f.row_number
  loop
    if v_staged.payload is null then
      raise exception 'Família % sem dados preparados. Prepare o lote de novo.', v_staged.family_code
        using errcode = '55000';
    end if;
    v_check := gestor_private.luto_import_check_family(v_org, v_job_id, v_staged.payload);
    if v_check->>'status' = 'CONFLICT' then
      raise exception using errcode = '23505', message = format(
        'Lote parado na família %s: %s Nada foi gravado.',
        v_staged.family_code, coalesce(v_check->'messages'->>0, 'dados diferentes do que já foi gravado.'));
    end if;

    -- Vendedores dos contratos (o do 1º contrato ativo vira o responsável).
    v_owner := null;
    for v_contract in select value from jsonb_array_elements(coalesce(v_staged.payload->'contracts', '[]'::jsonb))
      order by (value->>'status' = 'ATIVO') desc
    loop
      v_seller := gestor_private.luto_import_seller(v_org, v_job_id, v_contract->'seller');
      v_owner := coalesce(v_owner, v_seller);
    end loop;

    if v_check->>'familyStatus' = 'ALREADY_IMPORTED' then
      select * into v_link
      from gestor.luto_portfolio_import_links l
      where l.organization_id = v_org and l.entity_kind = 'FAMILY'
        and l.external_code = v_staged.family_code and l.status = 'ACTIVE';
      v_family := v_link.details;
    else
      v_family := gestor_private.luto_import_create_family(
        v_org, v_job_id, v_actor, v_staged.payload, v_check->>'familyFingerprint', v_owner);
    end if;

    v_contract_results := '[]'::jsonb;
    for v_contract in select value from jsonb_array_elements(coalesce(v_staged.payload->'contracts', '[]'::jsonb)) loop
      select c.value into v_ccheck
      from jsonb_array_elements(v_check->'contracts') c
      where c.value->>'number' = btrim(v_contract->>'number');
      if v_ccheck->>'status' = 'ALREADY_IMPORTED' then
        v_contracts_skipped := v_contracts_skipped + 1;
        v_contract_results := v_contract_results || jsonb_build_array(jsonb_build_object(
          'number', btrim(v_contract->>'number'), 'status', 'ALREADY_IMPORTED'));
        continue;
      end if;
      v_seller := null;
      if jsonb_typeof(v_contract->'seller') = 'object' then
        select l.entity_id into v_seller
        from gestor.luto_portfolio_import_links l
        where l.organization_id = v_org and l.entity_kind = 'SELLER'
          and l.external_code = upper(btrim(v_contract->'seller'->>'code')) and l.status = 'ACTIVE';
      end if;
      v_result := gestor_private.luto_import_create_contract(
        v_org, v_job_id, v_actor, v_family, v_staged.family_code, v_contract,
        v_ccheck->>'fingerprint', v_catalog, v_seller);
      v_contracts_imported := v_contracts_imported + 1;
      v_paid := v_paid + (v_result->>'paidInstallments')::integer;
      v_open := v_open + (v_result->>'openInstallments')::integer;
      v_overdue := v_overdue + (v_result->>'overdueInstallments')::integer;

      if coalesce((v_import.options->>'releaseOpenInstallments')::boolean, false)
         and v_result->>'migrationAgreementId' is not null then
        v_released := v_released + gestor_private.luto_import_release_open(
          v_org, v_job_id, (v_result->>'migrationAgreementId')::uuid, v_actor);
      end if;
      if coalesce((v_import.options->>'createFutureBilling')::boolean, false)
         and v_result->>'subscriptionStatus' = 'ACTIVE' then
        v_future := gestor_private.luto_import_future_billing(v_org, v_job_id, (v_result->>'subscriptionId')::uuid, v_actor);
        if coalesce((v_future->>'created')::boolean, false) then
          v_future_created := v_future_created + 1;
        end if;
      end if;
      v_contract_results := v_contract_results || jsonb_build_array(v_result - 'contractId' - 'subscriptionId' - 'migrationAgreementId');
    end loop;

    if v_check->>'familyStatus' = 'ALREADY_IMPORTED' then
      v_families_skipped := v_families_skipped + 1;
    else
      v_families_imported := v_families_imported + 1;
    end if;

    insert into gestor.import_rows (
      organization_id, import_job_id, row_number, raw_data, normalized_data, status, errors,
      target_entity_type, target_entity_id
    ) values (
      v_org, v_job_id, v_staged.row_number,
      jsonb_build_object('familyCode', v_staged.family_code, 'contracts', to_jsonb(v_staged.contract_numbers)),
      jsonb_build_object('familyStatus', v_check->>'familyStatus', 'contracts', v_contract_results),
      case when v_check->>'status' = 'ALREADY_IMPORTED' then 'SKIPPED' else 'IMPORTED' end,
      '[]'::jsonb, 'HOUSEHOLD', (v_family->>'householdId')::uuid
    )
    on conflict (import_job_id, row_number) do update
    set raw_data = excluded.raw_data, normalized_data = excluded.normalized_data,
        status = excluded.status, errors = excluded.errors,
        target_entity_type = excluded.target_entity_type, target_entity_id = excluded.target_entity_id;

    -- Dados protegidos saem da área de preparo; fica só a impressão digital.
    update gestor.luto_portfolio_import_families
    set payload = null,
        commit_status = case when v_check->>'status' = 'ALREADY_IMPORTED' then 'SKIPPED' else 'IMPORTED' end,
        stage_status = v_check->>'status',
        check_result = v_check
    where id = v_staged.id;
  end loop;

  v_summary := jsonb_build_object(
    'familiesImported', v_families_imported,
    'familiesAlreadyImported', v_families_skipped,
    'contractsImported', v_contracts_imported,
    'contractsAlreadyImported', v_contracts_skipped,
    'paidInstallments', v_paid,
    'openInstallments', v_open,
    'overdueInstallments', v_overdue,
    'openInstallmentsReleased', v_released,
    'futureAgreementsCreated', v_future_created
  );

  update gestor.luto_portfolio_imports
  set status = 'COMMITTED', committed_by = v_actor, committed_at = timezone('utc', now()), summary = v_summary
  where import_job_id = v_job_id;
  update gestor.import_jobs
  set status = 'COMPLETED',
      imported_rows = v_families_imported + v_families_skipped,
      completed_at = timezone('utc', now()),
      report = report || v_summary
  where id = v_job_id;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name, record_id, operation, new_data, metadata
  ) values (
    v_org, v_actor, nullif(input->>'requestId', ''), 'LUTO_IMPORT', 'luto_portfolio_imports', v_job_id::text,
    'STATE_TRANSITION', jsonb_build_object('status', 'COMMITTED'), v_summary
  );

  return gestor_private.luto_import_job_view(v_job_id);
end;
$$;

-- Depois da gravação: liberar a cobrança das em aberto importadas e/ou criar o
-- acordo das mensalidades futuras. Só administrador.
-- input: {organizationId, actorProfileId, importJobId, openInstallments?,
--         futureBilling?, contractNumbers?: [..]}
create or replace function gestor.command_release_luto_portfolio_billing(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid := gestor_private.luto_import_uuid(input, 'organizationId');
  v_actor uuid := gestor_private.luto_import_uuid(input, 'actorProfileId');
  v_job_id uuid := gestor_private.luto_import_uuid(input, 'importJobId');
  v_open boolean := coalesce((input->>'openInstallments')::boolean, false);
  v_future boolean := coalesce((input->>'futureBilling')::boolean, false);
  v_numbers text[];
  v_link record;
  v_released integer := 0;
  v_created integer := 0;
  v_result jsonb;
begin
  perform gestor_private.luto_import_guard(v_org, v_actor, 'admin.full');
  if not v_open and not v_future then
    raise exception 'Escolha liberar as mensalidades em aberto, as futuras ou as duas.' using errcode = '22023';
  end if;
  if not exists (
    select 1 from gestor.luto_portfolio_imports i
    where i.import_job_id = v_job_id and i.organization_id = v_org and i.status = 'COMMITTED'
  ) then
    raise exception 'Lote gravado não encontrado.' using errcode = '22023';
  end if;
  if jsonb_typeof(input->'contractNumbers') = 'array' then
    v_numbers := array(select btrim(x.value) from jsonb_array_elements_text(input->'contractNumbers') x);
  end if;

  perform pg_advisory_xact_lock(hashtextextended('luto-import:' || v_org::text, 0));

  for v_link in
    select l.* from gestor.luto_portfolio_import_links l
    where l.organization_id = v_org and l.import_job_id = v_job_id
      and l.entity_kind = 'CONTRACT' and l.status = 'ACTIVE'
      and (v_numbers is null or l.external_code = any (v_numbers))
    order by l.external_code
  loop
    if v_open and nullif(v_link.details->>'migrationAgreementId', '') is not null then
      v_released := v_released + gestor_private.luto_import_release_open(
        v_org, v_job_id, (v_link.details->>'migrationAgreementId')::uuid, v_actor);
    end if;
    if v_future then
      v_result := gestor_private.luto_import_future_billing(v_org, v_job_id, (v_link.details->>'subscriptionId')::uuid, v_actor);
      if coalesce((v_result->>'created')::boolean, false) then
        v_created := v_created + 1;
      end if;
    end if;
  end loop;

  update gestor.luto_portfolio_imports
  set summary = summary || jsonb_build_object(
        'openInstallmentsReleased', coalesce((summary->>'openInstallmentsReleased')::integer, 0) + v_released,
        'futureAgreementsCreated', coalesce((summary->>'futureAgreementsCreated')::integer, 0) + v_created
      )
  where import_job_id = v_job_id;

  return jsonb_build_object(
    'importJobId', v_job_id,
    'openInstallmentsReleased', v_released,
    'futureAgreementsCreated', v_created
  );
end;
$$;

-- Desfaz o lote pelo import_job_id. Nada é apagado: tudo vira CANCELLED ou
-- INACTIVE. Recusa se já houver cobrança emitida, pagamento ou atendimento.
-- input: {organizationId, actorProfileId, importJobId, reason}
create or replace function gestor.command_rollback_luto_portfolio_import(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid := gestor_private.luto_import_uuid(input, 'organizationId');
  v_actor uuid := gestor_private.luto_import_uuid(input, 'actorProfileId');
  v_job_id uuid := gestor_private.luto_import_uuid(input, 'importJobId');
  v_reason text := left(nullif(btrim(coalesce(input->>'reason', '')), ''), 500);
  v_import gestor.luto_portfolio_imports%rowtype;
  v_stamp text := to_char(timezone('America/Sao_Paulo', now()), 'YYYY-MM-DD HH24:MI:SS');
  v_counts jsonb;
begin
  perform gestor_private.luto_import_guard(v_org, v_actor, 'admin.full');
  if v_reason is null or char_length(v_reason) < 5 then
    raise exception 'Informe o motivo para desfazer o lote.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('luto-import:' || v_org::text, 0));

  select * into v_import
  from gestor.luto_portfolio_imports i
  where i.import_job_id = v_job_id and i.organization_id = v_org
  for update;
  if v_import.import_job_id is null then
    raise exception 'Lote de importação não encontrado.' using errcode = '22023';
  end if;
  if v_import.status <> 'COMMITTED' then
    raise exception 'Só um lote gravado pode ser desfeito (situação %).', v_import.status using errcode = '55000';
  end if;

  -- Com cobrança emitida, pagamento novo ou atendimento, desfazer à mão.
  if exists (
    select 1
    from gestor.import_rollback_entries r
    join gestor.receivable_obligations ro on ro.billing_agreement_id = r.entity_id
    where r.import_job_id = v_job_id and r.entity_type = 'billing_agreement' and r.rolled_back_at is null
      and (ro.invoice_id is not null or exists (
        select 1 from gestor.payment_allocations pa where pa.receivable_obligation_id = ro.id
      ))
  ) or exists (
    select 1
    from gestor.import_rollback_entries r
    join gestor.assistance_requests ar on ar.subscription_id = r.entity_id
    where r.import_job_id = v_job_id and r.entity_type = 'subscription' and r.rolled_back_at is null
  ) or exists (
    select 1
    from gestor.import_rollback_entries r
    join gestor.subscription_members sm on sm.subscription_id = r.entity_id
    join gestor.telemedicine_enrollments te on te.subscription_member_id = sm.id
    where r.import_job_id = v_job_id and r.entity_type = 'subscription' and r.rolled_back_at is null
  ) or exists (
    select 1
    from gestor.import_rollback_entries r
    join gestor.invoices inv on inv.order_id = r.entity_id
    where r.import_job_id = v_job_id and r.entity_type = 'order' and r.rolled_back_at is null
  ) then
    raise exception using errcode = '55000',
      message = 'Este lote já tem cobrança emitida, pagamento ou atendimento. Desfaça esses itens à mão antes.';
  end if;

  perform set_config('gestor_private.audit_source', 'LUTO_IMPORT_ROLLBACK', true);

  -- Acordos (MIGRATION e SUBSCRIPTION futuros) e mensalidades não pagas.
  update gestor.receivable_obligations ro
  set status = 'CANCELLED',
      source_snapshot = ro.source_snapshot || jsonb_build_object('rolledBack', true, 'importJobId', v_job_id),
      updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'billing_agreement' and r.rolled_back_at is null
    and ro.billing_agreement_id = r.entity_id and ro.status not in ('PAID', 'CANCELLED');
  update gestor.billing_agreement_schedules s
  set status = 'CANCELLED', updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'billing_agreement' and r.rolled_back_at is null
    and s.billing_agreement_id = r.entity_id;
  update gestor.billing_agreements ba
  set status = 'CANCELLED',
      metadata = ba.metadata || jsonb_build_object('rolledBack', true, 'rollbackReason', v_reason),
      updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'billing_agreement' and r.rolled_back_at is null
    and ba.id = r.entity_id;

  -- Assinaturas, beneficiários e coberturas.
  update gestor.subscription_members sm
  set status = 'CANCELLED', ends_at = coalesce(sm.ends_at, gestor_private.organization_today(v_org)),
      updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'subscription' and r.rolled_back_at is null
    and sm.subscription_id = r.entity_id;
  update gestor.funeral_coverages fc
  set status = 'CANCELLED'
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'subscription' and r.rolled_back_at is null
    and fc.subscription_id = r.entity_id;
  update gestor.subscriptions s
  set status = 'CANCELLED',
      cancelled_at = coalesce(s.cancelled_at, timezone('utc', now())),
      cancellation_reason = 'Importação desfeita: ' || v_reason,
      updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'subscription' and r.rolled_back_at is null
    and s.id = r.entity_id;

  -- Contratos: CANCELLED e número com sufixo, para poder importar de novo.
  update gestor.contracts c
  set status = 'CANCELLED',
      number = left(c.number || ' (desfeito ' || v_stamp || ')', 200),
      cancelled_at = coalesce(c.cancelled_at, timezone('utc', now())),
      cancellation_reason = 'Importação desfeita: ' || v_reason,
      updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'contract' and r.rolled_back_at is null
    and c.id = r.entity_id;

  update gestor.order_items oi
  set status = 'CANCELLED'
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'order' and r.rolled_back_at is null
    and oi.order_id = r.entity_id;
  update gestor.orders o
  set status = 'CANCELLED', updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'order' and r.rolled_back_at is null
    and o.id = r.entity_id;

  -- Famílias, contas e pessoas criadas (ou reativadas) pelo lote.
  update gestor.customer_accounts ca
  set status = 'CLOSED', contract_status = 'TERMINATED',
      benefit_status = case when ca.benefit_status = 'NOT_ACTIVATED' then ca.benefit_status else 'INELIGIBLE' end,
      metadata = ca.metadata || jsonb_build_object('rolledBack', true, 'rollbackReason', v_reason),
      updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'customer_account' and r.rolled_back_at is null
    and ca.id = r.entity_id;
  update gestor.households h
  set status = 'INACTIVE', updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'household' and r.rolled_back_at is null
    and h.id = r.entity_id;
  -- Pessoa só fica INACTIVE se não estiver em outra família ativa.
  update gestor.people p
  set status = 'INACTIVE', updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'person' and r.rolled_back_at is null
    and r.operation in ('INSERT', 'UPDATE')
    and p.id = r.entity_id and p.status = 'ACTIVE'
    and not exists (
      select 1 from gestor.household_members hm
      join gestor.households h on h.id = hm.household_id
      where hm.person_id = p.id and h.status = 'ACTIVE' and hm.left_at is null
    );

  -- Vendedor criado pelo lote: INACTIVE, se nenhum pedido de fora do lote usa.
  update gestor.sellers s
  set status = 'INACTIVE', status_changed_at = timezone('utc', now()), updated_at = timezone('utc', now())
  from gestor.import_rollback_entries r
  where r.import_job_id = v_job_id and r.entity_type = 'seller' and r.rolled_back_at is null
    and r.operation = 'INSERT' and s.id = r.entity_id
    and not exists (
      select 1 from gestor.orders o
      where o.seller_id = s.id and o.status <> 'CANCELLED'
    );

  update gestor.luto_portfolio_import_links
  set status = 'ROLLED_BACK'
  where import_job_id = v_job_id and status = 'ACTIVE';

  select jsonb_object_agg(x.entity_type, x.n) into v_counts
  from (
    select r.entity_type::text as entity_type, count(*) as n
    from gestor.import_rollback_entries r
    where r.import_job_id = v_job_id and r.rolled_back_at is null
    group by r.entity_type
  ) x;

  update gestor.import_rollback_entries
  set rolled_back_at = timezone('utc', now()), rolled_back_by = v_actor
  where import_job_id = v_job_id and rolled_back_at is null;

  update gestor.luto_portfolio_imports
  set status = 'ROLLED_BACK', rolled_back_by = v_actor, rolled_back_at = timezone('utc', now()),
      rollback_reason = v_reason
  where import_job_id = v_job_id;
  update gestor.import_jobs
  set status = 'CANCELLED', report = report || jsonb_build_object('rolledBack', v_counts)
  where id = v_job_id;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name, record_id, operation, new_data, metadata
  ) values (
    v_org, v_actor, nullif(input->>'requestId', ''), 'LUTO_IMPORT', 'luto_portfolio_imports', v_job_id::text,
    'STATE_TRANSITION', jsonb_build_object('status', 'ROLLED_BACK'),
    jsonb_build_object('reason', v_reason, 'entities', coalesce(v_counts, '{}'::jsonb))
  );

  return gestor_private.luto_import_job_view(v_job_id) || jsonb_build_object('rolledBackEntities', coalesce(v_counts, '{}'::jsonb));
end;
$$;

-- Situação do lote para a tela (sem dado pessoal).
-- input: {organizationId, actorProfileId, importJobId}
create or replace function gestor.luto_portfolio_import_status(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid := gestor_private.luto_import_uuid(input, 'organizationId');
  v_actor uuid := gestor_private.luto_import_uuid(input, 'actorProfileId');
  v_job_id uuid := gestor_private.luto_import_uuid(input, 'importJobId');
  v_view jsonb;
begin
  perform gestor_private.luto_import_guard(v_org, v_actor, 'customers.read');
  if not exists (
    select 1 from gestor.luto_portfolio_imports i where i.import_job_id = v_job_id and i.organization_id = v_org
  ) then
    raise exception 'Lote de importação não encontrado.' using errcode = '22023';
  end if;
  v_view := gestor_private.luto_import_job_view(v_job_id);
  return v_view || jsonb_build_object(
    'canApprove', gestor_private.profile_has_permission(v_actor, v_org, 'admin.full')
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Permissões de execução
-- ---------------------------------------------------------------------------
revoke all on function gestor_private.luto_import_strip_secrets(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_fingerprint(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_family_fingerprint(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_contract_fingerprint(text, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_guard(uuid, uuid, text) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_uuid(jsonb, text) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_date(text, text) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_int(jsonb, text) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_validate_family(jsonb, date) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_person_origin(uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_check_family(uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_catalog(uuid) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_rollback_entry(uuid, uuid, text, uuid, text, jsonb, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_person(uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_seller(uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_create_family(uuid, uuid, uuid, jsonb, text, uuid) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_create_contract(uuid, uuid, uuid, jsonb, text, jsonb, text, jsonb, uuid) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_release_open(uuid, uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_future_billing(uuid, uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.luto_import_job_view(uuid) from public, anon, authenticated;

revoke all on function gestor.command_stage_luto_portfolio_import(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_approve_luto_portfolio_import(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_commit_luto_portfolio_import(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_release_luto_portfolio_billing(jsonb) from public, anon, authenticated;
revoke all on function gestor.command_rollback_luto_portfolio_import(jsonb) from public, anon, authenticated;
revoke all on function gestor.luto_portfolio_import_status(jsonb) from public, anon, authenticated;
grant execute on function gestor.command_stage_luto_portfolio_import(jsonb) to service_role;
grant execute on function gestor.command_approve_luto_portfolio_import(jsonb) to service_role;
grant execute on function gestor.command_commit_luto_portfolio_import(jsonb) to service_role;
grant execute on function gestor.command_release_luto_portfolio_billing(jsonb) to service_role;
grant execute on function gestor.command_rollback_luto_portfolio_import(jsonb) to service_role;
grant execute on function gestor.luto_portfolio_import_status(jsonb) to service_role;

commit;

reset search_path;
