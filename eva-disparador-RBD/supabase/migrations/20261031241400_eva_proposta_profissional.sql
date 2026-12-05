-- eva_proposta_profissional (F50-P, Trem 49): proposta bonita no portal, com link próprio e aceite
-- explícito gravado como prova de contratação. Tudo atrás da flag eva.proposta_profissional
-- (desligada). Com a flag desligada nada muda: o vendedor manda o texto de hoje e o portal mostra a
-- proposta só na aba Financeiro.
--
-- O que entra:
--   1. Link da proposta (private.eva_sales_proposal_links): token aleatório e opaco (32 bytes),
--      válido até o fim do dia da validade da proposta (São Paulo), revogável. Proposta alterada
--      depois do envio: o link antigo mostra "proposta atualizada" e aponta para o novo.
--   2. Conteúdo exibido (private.eva_sales_proposal_content): o valor é recalculado NO SERVIDOR a
--      partir do plano e das vidas gravados (private.eva_sales_proposal_price, a mesma tabela de
--      preços da vendedora). "O que está incluso" vem de public.eva_product_plans (descrição e
--      metadata.included do plano MobiMedical) ou de eva_products.metadata; sem cadastro, a seção
--      não aparece (nenhum texto de cobertura no código). As regras de cobrança saem de UM lugar,
--      private.eva_sales_proposal_rules, espelho do manual docs/empresa/financeiro.md §4 e dos
--      números já aplicados pelo banco (fidelidade de 12 meses e multa de 30% de
--      eva_finance_contract_fidelity_quote; PIX em D+1 da régua do dono).
--   3. Aceite (public.eva_patient_proposal_link_accept): a pessoa confirma a identidade com o login
--      que o portal já tem (CPF + código pelo WhatsApp ou PIN), marca "Li e aceito os termos" e o
--      aceite segue pelo fluxo EXISTENTE public.eva_patient_sales_proposal_accept (contrato e
--      cobrança de sempre; nenhuma cobrança nova por fora). A prova fica em
--      private.eva_sales_proposal_acceptances: proposta, hash do conteúdo exibido (valores +
--      regras + versão dos termos), o próprio conteúdo, data/hora, digest do IP (HMAC, como o
--      aceite da Política e dos Termos), user-agent e canal.
--   4. Envio único (public.eva_sales_proposal_send): a vendedora (authenticated) e a Eva
--      (service_role, quando a IA fecha a venda no chat) usam a MESMA RPC; o link, o conteúdo e a
--      mensagem do WhatsApp saem do mesmo núcleo private.eva_sales_proposal_publish. A mensagem da
--      vendedora sai pela faixa transacional da F7 (motivo flow_crm, origem sistema) pelo worker
--      eva-whatsapp-avisos; a da Eva vai na própria resposta do chat.
--   5. Status no painel do lead (public.eva_sales_proposal_link_status) e revogação
--      (public.eva_sales_proposal_link_revoke).
--
-- Não chama provedor, não cria cobrança, não muda dado existente. Migration só aditiva.

begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
-- dono: a Diretoria (dono da Eva) liga eva.proposta_profissional por empresa depois de conferir a
-- página da proposta no portal de homologação; desligar volta ao texto antigo na hora.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.proposta_profissional',
  false,
  jsonb_build_object(
    'description', 'Proposta profissional no portal (/proposta/:token), aceite explícito com prova e link no WhatsApp.',
    'release', 'eva_trem_49_20261029'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Proposta: origem (vendedora ou Eva) ───────────────────────────────────────────────
alter table private.eva_sales_proposals
  add column if not exists origin_channel text not null default 'SELLER';
do $do$
begin
  if not exists (select 1 from pg_constraint where conname = 'eva_sales_proposals_origin_channel_chk') then
    alter table private.eva_sales_proposals
      add constraint eva_sales_proposals_origin_channel_chk
      check (origin_channel in ('SELLER', 'EVA'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'eva_sales_proposals_seller_required_chk') then
    alter table private.eva_sales_proposals
      add constraint eva_sales_proposals_seller_required_chk
      check (origin_channel = 'EVA' or seller_user_id is not null);
  end if;
end;
$do$;
-- A Eva vende sozinha quando o lead ainda não tem vendedor: só nesse caso o vendedor fica vazio
-- (a checagem acima mantém o vendedor obrigatório nas propostas da vendedora).
alter table private.eva_sales_proposals alter column seller_user_id drop not null;

-- Proposta da Eva que a vendedora editou (eva_seller_proposal_save, como usuária logada) passa a
-- ser da vendedora: a Eva nunca mais a sobrescreve. Só em rascunho/enviada (o aceite do paciente
-- muda o status e não conta). A Eva grava como service_role, sem auth.uid().
create or replace function private.eva_sales_proposal_seller_takes_over()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.origin_channel = 'EVA' and new.origin_channel = 'EVA'
     and auth.uid() is not null and auth.role() is distinct from 'service_role'
     and new.status in ('DRAFT', 'SENT') and new.seller_user_id is not null
     and exists (select 1 from public.crm_empresa_members member
                  where member.empresa_id = new.empresa_id and member.user_id = auth.uid()
                    and member.active) then
    new.origin_channel := 'SELLER';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_sales_proposal_seller_takes_over() from public, anon, authenticated, service_role;
drop trigger if exists trg_eva_sales_proposal_seller_takes_over on private.eva_sales_proposals;
create trigger trg_eva_sales_proposal_seller_takes_over
  before update on private.eva_sales_proposals
  for each row execute function private.eva_sales_proposal_seller_takes_over();

-- ── 3. Links ─────────────────────────────────────────────────────────────────────────────
create table if not exists private.eva_sales_proposal_links (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  proposal_id uuid not null references private.eva_sales_proposals(id) on delete cascade,
  token text not null unique check (token ~ '^[A-Za-z0-9_-]{43}$'),
  commercial_sha256 text not null check (commercial_sha256 ~ '^[0-9a-f]{64}$'),
  channel text not null check (channel in ('SELLER', 'EVA')),
  created_by uuid,
  conversation_id uuid,
  expires_at timestamptz not null,
  revoked_at timestamptz,
  revoked_reason text check (revoked_reason is null or revoked_reason in ('SUPERSEDED', 'MANUAL')),
  superseded_by uuid references private.eva_sales_proposal_links(id),
  first_viewed_at timestamptz,
  last_viewed_at timestamptz,
  view_count integer not null default 0 check (view_count >= 0),
  delivery_status text not null default 'PENDING' check (delivery_status in
    ('PENDING', 'CLAIMED', 'SENT', 'DEFERRED', 'REFUSED', 'FAILED', 'IN_CHAT', 'NOT_REQUESTED')),
  delivery_code text check (delivery_code is null or char_length(delivery_code) <= 120),
  delivery_attempts integer not null default 0 check (delivery_attempts between 0 and 20),
  delivery_retry_at timestamptz,
  created_at timestamptz not null default now(),
  check ((revoked_at is null) = (revoked_reason is null))
);
create index if not exists eva_sales_proposal_links_proposal_idx
  on private.eva_sales_proposal_links (proposal_id, created_at desc);
create index if not exists eva_sales_proposal_links_delivery_idx
  on private.eva_sales_proposal_links (delivery_status, delivery_retry_at)
  where delivery_status in ('PENDING', 'DEFERRED');
alter table private.eva_sales_proposal_links enable row level security;
drop policy if exists eva_sales_proposal_links_deny on private.eva_sales_proposal_links;
create policy eva_sales_proposal_links_deny on private.eva_sales_proposal_links using (false);
revoke all on table private.eva_sales_proposal_links from public, anon, authenticated, service_role;
comment on table private.eva_sales_proposal_links is
  'Link /proposta/:token de uma proposta (F50-P). Token opaco, validade = validade da proposta, revogável. Só funções DEFINER leem.';

-- ── 4. Prova de aceite (append-only) ─────────────────────────────────────────────────────
create table if not exists private.eva_sales_proposal_acceptances (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  proposal_id uuid not null unique references private.eva_sales_proposals(id) on delete restrict,
  link_id uuid not null references private.eva_sales_proposal_links(id) on delete restrict,
  -- Sem FK para auth.users: a prova sustenta um contrato e sobrevive à remoção da identidade.
  patient_user_id uuid not null,
  contract_id uuid,
  content_sha256 text not null check (content_sha256 ~ '^[0-9a-f]{64}$'),
  content jsonb not null check (jsonb_typeof(content) = 'object'),
  monthly_amount_cents bigint not null check (monthly_amount_cents > 0),
  terms_version_id text not null,
  channel text not null check (channel in ('PROPOSAL_LINK')),
  origin_channel text not null check (origin_channel in ('SELLER', 'EVA')),
  ip_hash text check (ip_hash is null or ip_hash ~ '^[0-9a-f]{64}$'),
  user_agent text check (user_agent is null or char_length(user_agent) <= 512),
  accepted_at timestamptz not null default now()
);
alter table private.eva_sales_proposal_acceptances enable row level security;
drop policy if exists eva_sales_proposal_acceptances_deny on private.eva_sales_proposal_acceptances;
create policy eva_sales_proposal_acceptances_deny on private.eva_sales_proposal_acceptances using (false);
revoke all on table private.eva_sales_proposal_acceptances from public, anon, authenticated, service_role;
comment on table private.eva_sales_proposal_acceptances is
  'Prova do aceite da proposta pelo link (F50-P): hash e conteúdo exibido, data/hora, digest do IP, user-agent e canal. Nunca é alterada.';

create or replace function private.eva_sales_proposal_acceptances_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'sales_proposal_acceptance_immutable' using errcode = '42501';
end;
$$;
revoke all on function private.eva_sales_proposal_acceptances_immutable() from public, anon, authenticated, service_role;
drop trigger if exists eva_sales_proposal_acceptances_immutable on private.eva_sales_proposal_acceptances;
create trigger eva_sales_proposal_acceptances_immutable
  before update or delete on private.eva_sales_proposal_acceptances
  for each row execute function private.eva_sales_proposal_acceptances_immutable();

-- ── 5. Núcleo de conteúdo ────────────────────────────────────────────────────────────────
create or replace function private.eva_sales_proposal_today()
returns date
language sql
stable
set search_path = ''
as $$
  select (now() at time zone 'America/Sao_Paulo')::date;
$$;
revoke all on function private.eva_sales_proposal_today() from public, anon, authenticated, service_role;

create or replace function private.eva_sales_proposal_brl(p_cents bigint)
returns text
language sql
immutable
set search_path = ''
as $$
  select 'R$ ' || translate(to_char(coalesce(p_cents, 0) / 100.0, 'FM999G999G990D00'), ',.', '.,');
$$;
revoke all on function private.eva_sales_proposal_brl(bigint) from public, anon, authenticated, service_role;

create or replace function private.eva_sales_proposal_cnpj_format(p_digits text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when p_digits ~ '^[0-9]{14}$' then
    substr(p_digits, 1, 2) || '.' || substr(p_digits, 3, 3) || '.' || substr(p_digits, 6, 3) || '/'
      || substr(p_digits, 9, 4) || '-' || substr(p_digits, 13, 2) end;
$$;
revoke all on function private.eva_sales_proposal_cnpj_format(text) from public, anon, authenticated, service_role;

-- O que a vendedora ofereceu, sem status: muda só quando a proposta muda de verdade.
create or replace function private.eva_sales_proposal_commercial_sha256(p private.eva_sales_proposals)
returns text
language sql
immutable
set search_path = ''
as $$
  select encode(extensions.digest(jsonb_build_object(
    'customerKind', p.customer_kind, 'planCode', p.plan_code, 'lives', p.lives,
    'unitAmountCents', p.unit_amount_cents, 'monthlyAmountCents', p.monthly_amount_cents,
    'billingMode', p.billing_mode, 'holderCpf', p.holder_cpf_digits, 'companyCnpj', p.company_cnpj_digits,
    'companyLegalName', p.company_legal_name, 'validUntil', p.valid_until)::text, 'sha256'), 'hex');
$$;
revoke all on function private.eva_sales_proposal_commercial_sha256(private.eva_sales_proposals)
  from public, anon, authenticated, service_role;

-- Regras de cobrança do dono, num lugar só (docs/empresa/financeiro.md §4; fidelidade e multa
-- iguais a eva_finance_contract_fidelity_quote; PIX D+1 igual à régua eva.cobranca_regras_dono).
-- A página, o hash do aceite e a mensagem usam este texto; mudar a regra é mudar aqui.
create or replace function private.eva_sales_proposal_rules(p_billing_mode text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'fidelityMonths', 12,
    'fineBps', 3000,
    'setupFeeCents', 0,
    'firstConsultationFree', true,
    'pixMinDays', 1,
    'items', jsonb_build_array(
      jsonb_build_object('key', 'first_consultation',
        'text', 'A primeira consulta é grátis, antes de contratar (uma por CPF, só para o titular).'),
      jsonb_build_object('key', 'setup_fee', 'text', 'Sem taxa de adesão.'),
      jsonb_build_object('key', 'fidelity',
        'text', 'Fidelidade de 12 meses. Se cancelar antes, a multa é de 30% da mensalidade por mês que falta (período não usado).'),
      case when p_billing_mode = 'POSTPAID' then
        jsonb_build_object('key', 'payment',
          'text', 'Fatura mensal (faturamento autorizado), com vencimento no 5º dia útil. O primeiro mês é proporcional.')
      else
        jsonb_build_object('key', 'payment',
          'text', 'Pagamento por PIX, com vencimento no mínimo no dia seguinte (D+1), ou no cartão pela fatura do Asaas. O plano é liberado no primeiro pagamento, e essa data vira o vencimento mensal.')
      end,
      jsonb_build_object('key', 'overdue',
        'text', 'Com 3 dias de atraso o plano fica suspenso até o pagamento; com 30 dias, é cancelado.')
    )
  );
$$;
revoke all on function private.eva_sales_proposal_rules(text) from public, anon, authenticated, service_role;

-- Conteúdo exibido na página. Determinístico: o mesmo conteúdo dá o mesmo hash.
-- SECURITY DEFINER (justificativa): lê tabelas private (proposta, preços, contas de cobrança,
-- termos) e de outras áreas; fica em private, sem GRANT; só devolve primeiro nome, plano, vidas,
-- valores e CPF/CNPJ mascarados.
create or replace function private.eva_sales_proposal_content(p private.eva_sales_proposals)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_lead public.crm_leads;
  v_price jsonb;
  v_plan record;
  v_product public.eva_products;
  v_included jsonb := '[]'::jsonb;
  v_description text;
  v_label text;
  v_seller text;
  v_account_name text;
  v_account_doc text;
  v_lives jsonb;
  v_terms text;
begin
  select * into v_lead from public.crm_leads where id = p.lead_id;
  begin
    v_price := private.eva_sales_proposal_price(p.empresa_id, p.customer_kind, p.plan_code, p.lives);
  exception when others then
    v_price := null;
  end;

  select * into v_product from public.eva_products where code = 'MOBIMEDICAL';
  select pp.name, pp.description, pp.metadata into v_plan
    from public.eva_product_plans pp
   where pp.product_id = v_product.id and pp.code = p.plan_code and pp.status <> 'retired'
   order by (pp.status = 'approved') desc, pp.updated_at desc
   limit 1;
  if found then
    v_description := nullif(btrim(coalesce(v_plan.description, '')), '');
    if jsonb_typeof(v_plan.metadata -> 'included') = 'array' then
      v_included := v_plan.metadata -> 'included';
    end if;
    v_label := nullif(btrim(coalesce(v_plan.name, '')), '');
  end if;
  if v_description is null then
    v_description := nullif(btrim(coalesce(v_product.metadata ->> 'description', '')), '');
  end if;
  if v_included = '[]'::jsonb and jsonb_typeof(v_product.metadata -> 'included') = 'array' then
    v_included := v_product.metadata -> 'included';
  end if;
  select coalesce(jsonb_agg(item order by ord), '[]'::jsonb) into v_included
    from jsonb_array_elements(v_included) with ordinality as e(item, ord)
   where jsonb_typeof(item) = 'string' and char_length(item #>> '{}') between 1 and 300;

  v_label := coalesce(v_label, case p.plan_code
    when 'INDIVIDUAL' then 'Individual' when 'DUAL' then 'Dual'
    when 'FAMILY' then 'Familiar' else 'Empresa' end);

  if p.origin_channel = 'EVA' then
    v_seller := 'Eva';
  else
    select nullif(split_part(btrim(coalesce(pr.name, '')), ' ', 1), '') into v_seller
      from public.profiles pr where pr.id = p.seller_user_id;
  end if;

  select a.legal_name, a.legal_document into v_account_name, v_account_doc
    from private.eva_billing_accounts a
   where a.empresa_id = p.empresa_id and a.status = 'active' and a.environment = 'production'
   order by a.updated_at desc
   limit 1;
  if v_account_doc is null then
    select coalesce(nullif(btrim(l.legal_name), ''), e.name), l.cnpj into v_account_name, v_account_doc
      from public.eva_finance_tenant_legal_identities l
      join public.crm_empresas e on e.id = l.empresa_id
     where l.empresa_id = p.empresa_id;
  end if;

  -- Titular + dependentes já cadastrados (só o primeiro nome).
  select jsonb_build_array(jsonb_build_object('role', 'Titular',
      'firstName', nullif(split_part(btrim(coalesce(v_lead.contact_name, '')), ' ', 1), '')))
    || coalesce((
      select jsonb_agg(jsonb_build_object('role', 'Dependente',
          'firstName', nullif(split_part(btrim(coalesce(dep.contact_name, '')), ' ', 1), ''))
        order by r.valid_from, r.id)
        from public.eva_client_relationships r
        join public.crm_leads dep on dep.id = r.beneficiary_client_id
       where r.empresa_id = p.empresa_id and r.responsible_client_id = p.lead_id
         and r.beneficiary_client_id <> p.lead_id and r.status = 'ACTIVE'
         and r.relationship_type in ('DEPENDENT', 'BENEFICIARY')), '[]'::jsonb)
    into v_lives;

  v_terms := (private.eva_patient_terms_current()).version_id;

  return jsonb_build_object(
    'proposalId', p.id,
    'firstName', nullif(split_part(btrim(coalesce(v_lead.contact_name, '')), ' ', 1), ''),
    'customerKind', p.customer_kind,
    'planCode', p.plan_code,
    'planLabel', v_label,
    'lives', p.lives,
    'livesList', v_lives,
    'unitAmountCents', (v_price ->> 'unitAmountCents')::bigint,
    'monthlyAmountCents', (v_price ->> 'monthlyAmountCents')::bigint,
    'priceMatches', v_price is not null
      and (v_price ->> 'monthlyAmountCents')::bigint = p.monthly_amount_cents
      and (v_price ->> 'lives')::integer = p.lives,
    'billingMode', p.billing_mode,
    'included', jsonb_build_object('description', v_description, 'items', v_included),
    'rules', private.eva_sales_proposal_rules(p.billing_mode),
    'validUntil', p.valid_until,
    'attendedBy', jsonb_build_object('kind', p.origin_channel, 'firstName', v_seller),
    'billingAccount', case when v_account_doc is not null then jsonb_build_object(
      'legalName', v_account_name, 'cnpj', private.eva_sales_proposal_cnpj_format(v_account_doc)) end,
    'holderCpfMasked', private.eva_sales_proposal_mask(p.holder_cpf_digits),
    'company', case when p.customer_kind = 'COMPANY' then jsonb_build_object(
      'legalName', p.company_legal_name,
      'cnpjMasked', private.eva_sales_proposal_mask(p.company_cnpj_digits)) end,
    'termsVersionId', v_terms,
    'termsPath', '/termos',
    'privacyPath', '/privacidade'
  );
end;
$$;
revoke all on function private.eva_sales_proposal_content(private.eva_sales_proposals)
  from public, anon, authenticated, service_role;

create or replace function private.eva_sales_proposal_content_sha256(p_content jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select encode(extensions.digest(p_content::text, 'sha256'), 'hex');
$$;
revoke all on function private.eva_sales_proposal_content_sha256(jsonb) from public, anon, authenticated, service_role;

-- Mensagem curta do WhatsApp (resumo + link). {{link}} é trocado por quem envia, que conhece o
-- host do portal (configuredPatientOrigin). Texto único para a vendedora e a Eva.
create or replace function private.eva_sales_proposal_whatsapp_text(p_content jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select concat_ws(E'\n',
    case when p_content ->> 'firstName' is not null
      then 'Olá, ' || (p_content ->> 'firstName') || '! Sua proposta da MobiMedical está pronta.'
      else 'Olá! Sua proposta da MobiMedical está pronta.' end,
    '',
    '• Plano ' || (p_content ->> 'planLabel') || ' · ' || (p_content ->> 'lives')
      || case when (p_content ->> 'lives')::integer = 1 then ' vida' else ' vidas' end,
    '• ' || private.eva_sales_proposal_brl((p_content ->> 'monthlyAmountCents')::bigint)
      || ' por mês, sem taxa de adesão',
    '• Válida até ' || to_char((p_content ->> 'validUntil')::date, 'DD/MM/YYYY'),
    '',
    'Veja todos os detalhes e aceite por aqui:',
    '{{link}}',
    '',
    'Ficou com dúvida? É só responder esta mensagem. Se não quiser mais mensagens, responda SAIR.');
$$;
revoke all on function private.eva_sales_proposal_whatsapp_text(jsonb) from public, anon, authenticated, service_role;

-- Estado do link para a página: REVOKED, SUPERSEDED, PAID, ACCEPTED, EXPIRED ou OPEN.
create or replace function private.eva_sales_proposal_link_state(
  l private.eva_sales_proposal_links, p private.eva_sales_proposals
)
returns text
language sql
stable
set search_path = ''
as $$
  select case
    when p.status = 'CANCELLED' or l.revoked_reason = 'MANUAL' then 'REVOKED'
    when p.status = 'CONFIRMED' then 'PAID'
    when p.status = 'ACCEPTED' then 'ACCEPTED'
    when l.superseded_by is not null or p.status = 'DRAFT'
      or l.commercial_sha256 <> private.eva_sales_proposal_commercial_sha256(p) then 'SUPERSEDED'
    when l.expires_at <= now() or p.valid_until < private.eva_sales_proposal_today() then 'EXPIRED'
    else 'OPEN'
  end;
$$;
revoke all on function private.eva_sales_proposal_link_state(private.eva_sales_proposal_links, private.eva_sales_proposals)
  from public, anon, authenticated, service_role;

-- Núcleo único do envio: emite o link (o anterior vira "atualizada"), monta conteúdo e mensagem.
-- SECURITY DEFINER (justificativa): grava em private; chamado só pela RPC de envio, sem GRANT.
create or replace function private.eva_sales_proposal_publish(
  p_proposal_id uuid, p_channel text, p_actor uuid, p_conversation_id uuid, p_delivery text
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  p private.eva_sales_proposals;
  v_link private.eva_sales_proposal_links;
  v_id uuid := gen_random_uuid();
  v_content jsonb;
begin
  select * into p from private.eva_sales_proposals where id = p_proposal_id for update;
  if not found or p.status <> 'SENT' or p.valid_until < private.eva_sales_proposal_today() then
    raise exception 'sales_proposal_not_sent' using errcode = '55000';
  end if;
  v_content := private.eva_sales_proposal_content(p);
  if coalesce((v_content ->> 'priceMatches')::boolean, false) is not true then
    raise exception 'sales_proposal_price_mismatch' using errcode = '22023';
  end if;

  insert into private.eva_sales_proposal_links (
    id, empresa_id, proposal_id, token, commercial_sha256, channel, created_by, conversation_id,
    expires_at, delivery_status)
  values (
    v_id, p.empresa_id, p.id,
    rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '='),
    private.eva_sales_proposal_commercial_sha256(p), p_channel, p_actor, p_conversation_id,
    ((p.valid_until + 1)::timestamp at time zone 'America/Sao_Paulo'), p_delivery)
  returning * into v_link;

  update private.eva_sales_proposal_links
     set revoked_at = now(), revoked_reason = 'SUPERSEDED', superseded_by = v_id,
         delivery_status = case when delivery_status in ('PENDING', 'DEFERRED') then 'NOT_REQUESTED'
                                else delivery_status end
   where proposal_id = p.id and id <> v_id and revoked_at is null;

  insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (p.empresa_id, p.lead_id, p_actor, 'eva_v11', 'lead_proposal_link_issued',
    jsonb_build_object('proposalId', p.id, 'linkId', v_id, 'channel', p_channel, 'revision', p.revision));

  return jsonb_build_object(
    'enabled', true,
    'ready', true,
    'proposalId', p.id,
    'linkId', v_id,
    'token', v_link.token,
    'path', '/proposta/' || v_link.token,
    'expiresAt', v_link.expires_at,
    'deliveryStatus', v_link.delivery_status,
    'messageTemplate', private.eva_sales_proposal_whatsapp_text(v_content),
    'summary', jsonb_build_object(
      'planLabel', v_content ->> 'planLabel', 'lives', p.lives,
      'monthlyAmountCents', (v_content ->> 'monthlyAmountCents')::bigint, 'validUntil', p.valid_until)
  );
end;
$$;
revoke all on function private.eva_sales_proposal_publish(uuid, text, uuid, uuid, text)
  from public, anon, authenticated, service_role;

-- ── 6. Envio: vendedora e Eva pela mesma RPC ─────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): a proposta e os links ficam em private. Duas portas, cada uma
-- conferida no corpo: authenticated = vendedora/dono com o lead (private.eva_sales_proposal_actor_lead,
-- mesma regra da eva_seller_proposal_save); service_role = a Eva no chat (process-message), presa à
-- conversa e à empresa informadas. anon nunca.
create or replace function public.eva_sales_proposal_send(p_empresa_id uuid, p_input jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_lead public.crm_leads;
  p private.eva_sales_proposals;
  v_conversation public.conversations;
  v_plan text;
  v_cpf text;
  v_price jsonb;
  v_today date := private.eva_sales_proposal_today();
  v_active private.eva_sales_proposal_links;
  v_has boolean;
begin
  if jsonb_typeof(p_input) is distinct from 'object' then
    raise exception 'sales_proposal_unknown_fields' using errcode = '22023';
  end if;

  if auth.role() = 'service_role' then
    -- A Eva fechou a venda no chat.
    if p_input - array['conversationId', 'planCode', 'holderCpf'] <> '{}'::jsonb then
      raise exception 'sales_proposal_unknown_fields' using errcode = '22023';
    end if;
    select * into v_conversation from public.conversations
     where id = (p_input ->> 'conversationId')::uuid and empresa_id = p_empresa_id;
    if not found then
      raise exception 'sales_proposal_lead_not_found' using errcode = '42501';
    end if;
    if not private.eva_chips_flag(p_empresa_id, 'eva.proposta_profissional') then
      return jsonb_build_object('enabled', false);
    end if;
    select * into v_lead from public.crm_leads
     where conversation_id = v_conversation.id and empresa_id = p_empresa_id
       and lifecycle_status = 'active'
     order by updated_at desc nulls last limit 1;
    if not found then
      return jsonb_build_object('enabled', true, 'ready', false, 'code', 'lead_missing');
    end if;
    v_plan := upper(coalesce(p_input ->> 'planCode', ''));
    if v_plan not in ('INDIVIDUAL', 'DUAL', 'FAMILY') then
      return jsonb_build_object('enabled', true, 'ready', false, 'code', 'plan_missing');
    end if;
    v_cpf := regexp_replace(coalesce(p_input ->> 'holderCpf', ''), '[^0-9]', '', 'g');
    if not private.eva_clinic_valid_cpf(v_cpf) then
      select ip.cpf_digits into v_cpf
        from public.eva_client_auth_links al
        join public.eva_identity_profiles ip on ip.user_id = al.user_id
       where al.client_id = v_lead.id and al.status = 'ACTIVE'
       limit 1;
    end if;
    if v_cpf is null or not private.eva_clinic_valid_cpf(v_cpf) then
      return jsonb_build_object('enabled', true, 'ready', false, 'code', 'holder_cpf_missing');
    end if;
    perform pg_advisory_xact_lock(hashtextextended('sales.proposal:' || v_lead.id::text, 0));
    select * into p from private.eva_sales_proposals
     where lead_id = v_lead.id and status in ('DRAFT', 'SENT', 'ACCEPTED') for update;
    v_has := found;
    if v_has and p.status = 'ACCEPTED' then
      return jsonb_build_object('enabled', true, 'ready', false, 'code', 'already_accepted');
    end if;
    -- A Eva só reaproveita proposta dela (origem EVA) ou ainda sem vendedor. Proposta da
    -- vendedora, em rascunho ou enviada, nunca é sobrescrita pela Eva.
    if v_has and p.origin_channel is distinct from 'EVA' and p.seller_user_id is not null then
      return jsonb_build_object('enabled', true, 'ready', false, 'code', 'seller_proposal_open');
    end if;
    -- Preço sempre da cotação oficial do servidor. Sem preço cadastrado para o plano, a Eva não
    -- monta proposta (resposta ready:false no chat, sem derrubar a conversa).
    begin
      v_price := private.eva_sales_proposal_price(p_empresa_id, 'PERSON', v_plan, null);
    exception when sqlstate '22023' then
      return jsonb_build_object('enabled', true, 'ready', false, 'code', 'price_unavailable');
    end;
    -- Mesma proposta ainda aberta: reaproveita o link ativo em vez de criar outro.
    if v_has and p.status = 'SENT' and p.valid_until >= v_today and p.plan_code = v_plan
       and p.holder_cpf_digits = v_cpf then
      select l.* into v_active from private.eva_sales_proposal_links l
       where l.proposal_id = p.id and l.revoked_at is null and l.expires_at > now()
         and l.commercial_sha256 = private.eva_sales_proposal_commercial_sha256(p)
       order by l.created_at desc limit 1;
      if found then
        return jsonb_build_object('enabled', true, 'ready', true, 'reused', true,
          'proposalId', p.id, 'linkId', v_active.id, 'token', v_active.token,
          'path', '/proposta/' || v_active.token, 'expiresAt', v_active.expires_at,
          'deliveryStatus', v_active.delivery_status,
          'messageTemplate', private.eva_sales_proposal_whatsapp_text(private.eva_sales_proposal_content(p)));
      end if;
    end if;
    if v_has then
      update private.eva_sales_proposals
         set customer_kind = 'PERSON', plan_code = v_plan, lives = (v_price ->> 'lives')::integer,
             unit_amount_cents = (v_price ->> 'unitAmountCents')::integer,
             monthly_amount_cents = (v_price ->> 'monthlyAmountCents')::bigint,
             price_tier = v_price -> 'tier', billing_mode = 'PREPAID', holder_cpf_digits = v_cpf,
             company_cnpj_digits = null, company_legal_name = null, status = 'SENT', sent_at = now(),
             valid_until = v_today + 7, revision = revision + 1, updated_at = now()
       where id = p.id
       returning * into p;
    else
      insert into private.eva_sales_proposals (
        empresa_id, lead_id, seller_user_id, customer_kind, plan_code, lives, unit_amount_cents,
        monthly_amount_cents, price_tier, billing_mode, holder_cpf_digits, status, sent_at, valid_until,
        origin_channel)
      values (
        p_empresa_id, v_lead.id, v_lead.assigned_seller_id, 'PERSON', v_plan, (v_price ->> 'lives')::integer,
        (v_price ->> 'unitAmountCents')::integer, (v_price ->> 'monthlyAmountCents')::bigint,
        v_price -> 'tier', 'PREPAID', v_cpf, 'SENT', now(), v_today + 7, 'EVA')
      returning * into p;
    end if;
    insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
    values (p_empresa_id, v_lead.id, null, 'eva_ai', 'lead_proposal_sent',
      jsonb_build_object('proposalId', p.id, 'revision', p.revision, 'planCode', p.plan_code,
        'lives', p.lives, 'monthlyAmountCents', p.monthly_amount_cents, 'origin', 'EVA'));
    return private.eva_sales_proposal_publish(p.id, 'EVA', null, v_conversation.id, 'IN_CHAT');
  end if;

  -- Vendedora (ou dono) no painel do lead.
  if v_user is null then
    raise exception 'sales_proposal_session_required' using errcode = '42501';
  end if;
  if p_input - array['proposalId'] <> '{}'::jsonb then
    raise exception 'sales_proposal_unknown_fields' using errcode = '22023';
  end if;
  select * into p from private.eva_sales_proposals
   where id = (p_input ->> 'proposalId')::uuid and empresa_id = p_empresa_id;
  if not found then
    raise exception 'sales_proposal_not_found' using errcode = '42501';
  end if;
  v_lead := private.eva_sales_proposal_actor_lead(p_empresa_id, p.lead_id);
  if not private.eva_chips_flag(p_empresa_id, 'eva.proposta_profissional') then
    return jsonb_build_object('enabled', false);
  end if;
  return private.eva_sales_proposal_publish(p.id, 'SELLER', v_user, v_lead.conversation_id,
    case when nullif(btrim(coalesce(v_lead.contact_number, '')), '') is null then 'NOT_REQUESTED' else 'PENDING' end);
end;
$$;
revoke all on function public.eva_sales_proposal_send(uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_sales_proposal_send(uuid, jsonb) to authenticated, service_role;

-- ── 7. Página pública (servidor do portal) ───────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê links e propostas em private. EXECUTE só para service_role:
-- quem chama é o servidor do portal (/api/patient-public/proposal), com limite por IP; o navegador
-- nunca chama. Devolve só primeiro nome, plano, vidas, valores e documentos mascarados.
create or replace function public.eva_sales_proposal_link_view(p_token text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  l private.eva_sales_proposal_links;
  p private.eva_sales_proposals;
  v_state text;
  v_next text;
  v_content jsonb;
  v_support text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'sales_proposal_link_denied' using errcode = '42501';
  end if;
  if p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    return jsonb_build_object('state', 'NOT_FOUND');
  end if;
  select * into l from private.eva_sales_proposal_links where token = p_token;
  if not found or not private.eva_chips_flag(l.empresa_id, 'eva.proposta_profissional') then
    return jsonb_build_object('state', 'NOT_FOUND');
  end if;
  select * into p from private.eva_sales_proposals where id = l.proposal_id;
  v_state := private.eva_sales_proposal_link_state(l, p);

  if v_state = 'SUPERSEDED' then
    select n.token into v_next from private.eva_sales_proposal_links n
     where n.proposal_id = p.id and n.revoked_at is null and n.id <> l.id
       and n.expires_at > now() and n.commercial_sha256 = private.eva_sales_proposal_commercial_sha256(p)
     order by n.created_at desc limit 1;
  end if;

  update private.eva_sales_proposal_links
     set first_viewed_at = coalesce(first_viewed_at, now()), last_viewed_at = now(),
         view_count = least(view_count + 1, 1000000)
   where id = l.id;

  -- "Tenho dúvidas": o WhatsApp do chip da conversa (só o número da empresa, nunca o do cliente).
  select nullif(regexp_replace(coalesce(d.phone_number, ''), '\D', '', 'g'), '') into v_support
    from public.crm_leads lead
    join public.conversations c on c.id = coalesce(l.conversation_id, lead.conversation_id)
    join public.devices d on d.id = c.device_id
   where lead.id = p.lead_id;

  v_content := private.eva_sales_proposal_content(p);
  return jsonb_build_object(
    'state', v_state,
    'nextToken', v_next,
    'content', v_content,
    'contentSha256', private.eva_sales_proposal_content_sha256(v_content),
    'acceptedAt', p.accepted_at,
    'supportWhatsapp', v_support
  );
end;
$$;
revoke all on function public.eva_sales_proposal_link_view(text) from public, anon, authenticated, service_role;
grant execute on function public.eva_sales_proposal_link_view(text) to service_role;

-- ── 8. Aceite pelo link ──────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê o link em private e grava a prova em private. Só o paciente
-- logado no portal (sessão nativa + prova do dispositivo, conferidas por
-- public.eva_patient_sales_proposal_accept, que também exige o CPF do titular e os Termos aceitos)
-- consegue aceitar. User-agent e digest do IP vêm do servidor do portal, nunca do navegador.
create or replace function public.eva_patient_proposal_link_accept(
  p_token text, p_content_sha256 text, p_terms_version_id text, p_user_agent text, p_ip_hash text
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  l private.eva_sales_proposal_links;
  p private.eva_sales_proposals;
  v_state text;
  v_content jsonb;
  v_sha text;
  v_result jsonb;
  v_proof private.eva_sales_proposal_acceptances;
begin
  if v_user is null or p_token is null or p_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception 'sales_proposal_link_unavailable' using errcode = '42501';
  end if;
  select * into l from private.eva_sales_proposal_links where token = p_token;
  if not found or not private.eva_chips_flag(l.empresa_id, 'eva.proposta_profissional') then
    raise exception 'sales_proposal_link_unavailable' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('sales.proposal.link.accept:' || l.proposal_id::text, 0));
  select * into p from private.eva_sales_proposals where id = l.proposal_id;
  v_state := private.eva_sales_proposal_link_state(l, p);

  -- Repetição do mesmo aceite: devolve o contrato de antes (o fluxo existente faz o replay).
  select * into v_proof from private.eva_sales_proposal_acceptances where proposal_id = p.id;
  if v_state in ('ACCEPTED', 'PAID') then
    if v_proof.id is null or v_proof.patient_user_id is distinct from v_user then
      raise exception 'sales_proposal_link_accepted' using errcode = '55000';
    end if;
    return public.eva_patient_sales_proposal_accept(p.id, v_proof.terms_version_id)
      || jsonb_build_object('acceptanceId', v_proof.id, 'acceptedAt', v_proof.accepted_at,
           'contentSha256', v_proof.content_sha256);
  end if;
  if v_state <> 'OPEN' then
    raise exception 'sales_proposal_link_%', lower(v_state) using errcode = '55000';
  end if;

  v_content := private.eva_sales_proposal_content(p);
  v_sha := private.eva_sales_proposal_content_sha256(v_content);
  if p_content_sha256 is distinct from v_sha then
    raise exception 'sales_proposal_content_changed' using errcode = '22023';
  end if;
  if coalesce((v_content ->> 'priceMatches')::boolean, false) is not true then
    raise exception 'sales_proposal_price_mismatch' using errcode = '22023';
  end if;
  if p_terms_version_id is distinct from v_content ->> 'termsVersionId' then
    raise exception 'patient_terms_version_mismatch' using errcode = '22023';
  end if;

  -- O fluxo de sempre: sessão do portal, CPF do titular, Termos, contrato e cobrança existentes.
  v_result := public.eva_patient_sales_proposal_accept(p.id, p_terms_version_id);

  insert into private.eva_sales_proposal_acceptances (
    empresa_id, proposal_id, link_id, patient_user_id, contract_id, content_sha256, content,
    monthly_amount_cents, terms_version_id, channel, origin_channel, ip_hash, user_agent)
  values (
    p.empresa_id, p.id, l.id, v_user, (v_result ->> 'contractId')::uuid, v_sha, v_content,
    (v_content ->> 'monthlyAmountCents')::bigint, p_terms_version_id, 'PROPOSAL_LINK', l.channel,
    case when p_ip_hash ~ '^[0-9a-f]{64}$' then p_ip_hash end, left(nullif(p_user_agent, ''), 512))
  returning * into v_proof;

  insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (p.empresa_id, p.lead_id, v_user, 'patient_portal', 'lead_proposal_accepted_link',
    jsonb_build_object('proposalId', p.id, 'linkId', l.id, 'acceptanceId', v_proof.id,
      'contentSha256', v_sha, 'contractId', v_result ->> 'contractId'));

  return v_result || jsonb_build_object('acceptanceId', v_proof.id, 'acceptedAt', v_proof.accepted_at,
    'contentSha256', v_sha);
end;
$$;
revoke all on function public.eva_patient_proposal_link_accept(text, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_patient_proposal_link_accept(text, text, text, text, text) to authenticated;

-- ── 9. Painel do lead: status e revogação ────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê propostas e links em private; confere o ator com
-- private.eva_sales_proposal_actor_lead (vendedora com o lead, ou dono), como a lista de propostas.
create or replace function public.eva_sales_proposal_link_status(p_empresa_id uuid, p_lead_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_lead public.crm_leads;
  p private.eva_sales_proposals;
  l private.eva_sales_proposal_links;
  v_state text;
  v_paid boolean := false;
begin
  v_lead := private.eva_sales_proposal_actor_lead(p_empresa_id, p_lead_id);
  if not private.eva_chips_flag(p_empresa_id, 'eva.proposta_profissional') then
    return jsonb_build_object('enabled', false);
  end if;
  select * into p from private.eva_sales_proposals
   where lead_id = v_lead.id and empresa_id = p_empresa_id
   order by created_at desc, id limit 1;
  if not found then
    return jsonb_build_object('enabled', true, 'status', 'NONE');
  end if;
  select * into l from private.eva_sales_proposal_links
   where proposal_id = p.id order by created_at desc limit 1;
  if not found then
    return jsonb_build_object('enabled', true, 'status', 'NONE', 'proposalId', p.id);
  end if;
  v_state := private.eva_sales_proposal_link_state(l, p);
  if v_state = 'ACCEPTED' and p.contract_id is not null then
    select exists (select 1 from public.eva_finance_installments i
                    where i.contract_id = p.contract_id and i.status = 'paid') into v_paid;
  end if;
  return jsonb_build_object(
    'enabled', true,
    'proposalId', p.id,
    'status', case
      when v_state = 'PAID' or v_paid then 'PAID'
      when v_state = 'OPEN' and l.first_viewed_at is not null then 'VIEWED'
      when v_state = 'OPEN' then 'SENT'
      else v_state end,
    'sentAt', l.created_at,
    'viewedAt', l.first_viewed_at,
    'viewCount', l.view_count,
    'acceptedAt', p.accepted_at,
    'expiresAt', l.expires_at,
    'deliveryStatus', l.delivery_status,
    'channel', l.channel,
    'path', case when v_state in ('OPEN', 'ACCEPTED', 'PAID') then '/proposta/' || l.token end
  );
end;
$$;
revoke all on function public.eva_sales_proposal_link_status(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_sales_proposal_link_status(uuid, uuid) to authenticated;

-- SECURITY DEFINER (justificativa): grava em private; mesmo ator da lista de propostas.
create or replace function public.eva_sales_proposal_link_revoke(p_empresa_id uuid, p_proposal_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  p private.eva_sales_proposals;
  v_lead public.crm_leads;
  v_count integer;
begin
  select * into p from private.eva_sales_proposals where id = p_proposal_id and empresa_id = p_empresa_id;
  if not found then
    raise exception 'sales_proposal_not_found' using errcode = '42501';
  end if;
  v_lead := private.eva_sales_proposal_actor_lead(p_empresa_id, p.lead_id);
  update private.eva_sales_proposal_links
     set revoked_at = now(), revoked_reason = 'MANUAL',
         delivery_status = case when delivery_status in ('PENDING', 'DEFERRED') then 'NOT_REQUESTED'
                                else delivery_status end
   where proposal_id = p.id and revoked_at is null;
  get diagnostics v_count = row_count;
  insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (p_empresa_id, v_lead.id, auth.uid(), 'eva_v11', 'lead_proposal_link_revoked',
    jsonb_build_object('proposalId', p.id, 'revoked', v_count));
  return jsonb_build_object('revoked', v_count);
end;
$$;
revoke all on function public.eva_sales_proposal_link_revoke(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_sales_proposal_link_revoke(uuid, uuid) to authenticated;

-- ── 10. Entrega pela faixa transacional (worker eva-whatsapp-avisos) ─────────────────────
-- Núcleo com p_at (os testes passam outro horário). Pega cada link da vendedora UMA vez, só de
-- empresa com eva.proposta_profissional e eva.whatsapp_transacional ligadas, das 8h às 20h de São
-- Paulo. O resto do portão (SAIR, blacklist, número que já escreveu, limites) é da própria faixa.
-- SECURITY DEFINER (justificativa): lê leads e grava a trava em private; sem GRANT.
create or replace function private.eva_sales_proposal_deliveries_claim_at(p_limit integer, p_at timestamptz)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  if (p_at at time zone 'America/Sao_Paulo')::time < time '08:00'
     or (p_at at time zone 'America/Sao_Paulo')::time >= time '20:00' then
    return '[]'::jsonb;
  end if;
  with candidates as (
    select l.id
      from private.eva_sales_proposal_links l
      join private.eva_sales_proposals p on p.id = l.proposal_id
     where l.channel = 'SELLER' and l.revoked_at is null
       and (l.delivery_status = 'PENDING'
         or (l.delivery_status = 'DEFERRED' and l.delivery_retry_at <= p_at and l.delivery_attempts < 20))
       and private.eva_sales_proposal_link_state(l, p) = 'OPEN'
       and l.created_at > p_at - interval '48 hours'
       and private.eva_chips_flag(l.empresa_id, 'eva.proposta_profissional')
       and private.eva_chips_flag(l.empresa_id, 'eva.whatsapp_transacional')
     order by l.created_at
     limit greatest(1, least(coalesce(p_limit, 20), 100))
     for update of l skip locked
  ), claimed as (
    update private.eva_sales_proposal_links l
       set delivery_status = 'CLAIMED', delivery_attempts = l.delivery_attempts + 1, delivery_retry_at = null
      from candidates c
     where l.id = c.id
    returning l.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'linkId', claimed.id, 'empresaId', claimed.empresa_id, 'leadId', proposal.lead_id,
      'attempt', claimed.delivery_attempts, 'destino', lead.contact_number,
      'conversationId', claimed.conversation_id, 'path', '/proposta/' || claimed.token,
      'messageTemplate', private.eva_sales_proposal_whatsapp_text(private.eva_sales_proposal_content(proposal))
    )), '[]'::jsonb)
    into v_rows
    from claimed
    join private.eva_sales_proposals proposal on proposal.id = claimed.proposal_id
    left join public.crm_leads lead on lead.id = proposal.lead_id;
  return v_rows;
end;
$$;
revoke all on function private.eva_sales_proposal_deliveries_claim_at(integer, timestamptz)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): chama o núcleo private com now(); só service_role.
create or replace function public.eva_sales_proposal_deliveries_claim(p_limit integer default 20)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_transactional_denied' using errcode = '42501';
  end if;
  return private.eva_sales_proposal_deliveries_claim_at(p_limit, now());
end;
$$;
revoke all on function public.eva_sales_proposal_deliveries_claim(integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_sales_proposal_deliveries_claim(integer) to service_role;

-- SECURITY DEFINER (justificativa): atualiza a trava em private; só service_role.
create or replace function public.eva_sales_proposal_delivery_mark(p_link_id uuid, p_status text, p_code text default null)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_transactional_denied' using errcode = '42501';
  end if;
  if p_status not in ('SENT', 'DEFERRED', 'REFUSED', 'FAILED') then
    raise exception 'invalid proposal delivery status' using errcode = '22023';
  end if;
  update private.eva_sales_proposal_links
     set delivery_status = p_status, delivery_code = left(p_code, 120),
         delivery_retry_at = case when p_status = 'DEFERRED' then now() + interval '30 minutes' end
   where id = p_link_id and delivery_status = 'CLAIMED';
  return found;
end;
$$;
revoke all on function public.eva_sales_proposal_delivery_mark(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_sales_proposal_delivery_mark(uuid, text, text) to service_role;

-- ── 11. Familiar com pessoas a mais (F50-J, flag eva.proposta_familiar_vidas) ────────────
-- A proposta grava Familiar + vidas (4 vidas = R$ 108,90). Na contratação do portal o plano do
-- catálogo é FAMILY_PLUS_1 (4 vidas) ou FAMILY_PLUS_2 (5 vidas); 3 vidas continua FAMILY; acima de 5
-- o catálogo não tem plano e o aceite recusa com erro claro. Vale para o aceite pelo link e para a
-- aba Financeiro, porque os dois usam public.eva_patient_sales_proposal_accept. O valor continua
-- conferido contra o da proposta (sales_proposal_price_mismatch).
-- Troca por fragmento exato (mesma técnica de 20261023110000): OID, dono, grants, DEFINER,
-- search_path e volatilidade conferidos; definição inesperada faz a migration falhar fechada.
create function private.eva_proposal_accept_patch_20261031(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path = '' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid = p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old) = 0 or (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'proposal_accept_definition_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid = p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
    or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
    or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'proposal_accept_security_changed: %', p_target;
  end if;
end; $$;
revoke all on function private.eva_proposal_accept_patch_20261031(regprocedure, text, text)
  from public, anon, authenticated, service_role;

select private.eva_proposal_accept_patch_20261031('public.eva_patient_sales_proposal_accept(uuid,text)',
$old$  if not v_company or (p.billing_mode='PREPAID' and p.lives between 1 and 4 and p.unit_amount_cents=3990) then
    prepared:=public.eva_patient_plan_prepare(jsonb_build_object(
      'plan_code',case when v_company then 'COMPANY_'||p.lives else p.plan_code end,$old$,
$new$  -- Familiar com pessoas a mais (20261031241400): o catálogo vai até 5 vidas.
  if not v_company and p.plan_code='FAMILY' and p.lives>5 then
    raise exception 'sales_proposal_family_lives_unavailable' using errcode='22023',
      detail='O plano Familiar do portal vai até 5 vidas (FAMILY_PLUS_2).';
  end if;
  if not v_company or (p.billing_mode='PREPAID' and p.lives between 1 and 4 and p.unit_amount_cents=3990) then
    prepared:=public.eva_patient_plan_prepare(jsonb_build_object(
      'plan_code',case when v_company then 'COMPANY_'||p.lives
        when p.plan_code='FAMILY' and p.lives=4 then 'FAMILY_PLUS_1'
        when p.plan_code='FAMILY' and p.lives=5 then 'FAMILY_PLUS_2'
        else p.plan_code end,$new$);

drop function private.eva_proposal_accept_patch_20261031(regprocedure, text, text);

notify pgrst, 'reload schema';
commit;
