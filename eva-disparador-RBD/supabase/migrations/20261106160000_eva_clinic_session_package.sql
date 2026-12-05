-- Trem 2 de Saúde Mental: pacote pré-pago de sessões de toda a área Saúde mental (Psicologia,
-- Psiquiatria e as demais de isMentalHealthSpecialty). Carrinho, regra do dono: o paciente escolhe a
-- especialidade, a quantidade (1 a 12, valor por sessão vezes quantidade, sem desconto) e um horário
-- para cada sessão, e só então paga um PIX só. As demais especialidades seguem avulsas pelo PIX da
-- consulta paga (20261027200000).
--
-- O horário não fica preso enquanto o PIX não cai: a LSX não tem reserva. Por isso o pedido só nasce
-- depois do pagamento (eva_clinic_session_slot_request), um por horário do carrinho, e a confirmação
-- segue a mesma de sempre. Horário que sumiu vira REJECTED e o crédito fica no saldo para marcar
-- outro, sem cobrar de novo e sem pendência manual. Carrinho abandonado ou PIX vencido não deixa
-- pedido solto na lista do paciente.
--
-- Tudo DESLIGADO: flag NOVA eva.clinic_session_package nasce OFF e depende de
-- eva.clinic_paid_consultation (o portão só existe com ela). A flag bloqueia só a COMPRA: sem pacote
-- comprado nada muda. Quem já pagou mantém saldo, uso, cancelamento, reembolso e expiração mesmo com
-- a flag desligada depois. O PIX só sai com a permissão de efeitos do checkout que já existe
-- (EVA_ASAAS_CHECKOUT_*). Nenhuma chamada a provedor nesta migration.
--
-- Regras do dono:
--  * Preço congelado na compra: N × preço da tabela única naquele dia, gravado no pacote.
--  * O crédito vale para a regra de preço comprada: crédito de Psicologia não paga Psiquiatria.
--  * Crédito vale 12 meses a partir do pagamento; o horário marcado precisa cair dentro da validade.
--  * Dependente cadastrado no mesmo titular usa o crédito do titular.
--  * Crédito só é gasto quando a LSX confirma. O portão só escolhe o pacote (SELECTED); ao reservar
--    a confirmação (COMMIT_PENDING) o crédito fica preso (HELD); CONFIRMED gasta (CONSUMED);
--    REJECTED devolve (RELEASED); UNKNOWN segue preso até a conciliação.
--  * Reembolso em dinheiro só de sessão não agendada: tira o crédito do saldo e abre pendência de
--    estorno manual (clinic_session_refund_required), como a consulta paga.
--  * Sessão agendada nunca devolve dinheiro: cancelar com 24 h de antecedência gera crédito para
--    remarcar (mesma validade), que fica marcado no extrato (from_restored) e nunca vira reembolso;
--    a próxima sessão gasta ele primeiro. Com menos de 24 h a RPC recusa e o crédito fica gasto.
--  * Falta sem aviso consome o crédito: nada a fazer, ele já foi gasto no CONFIRMED.
--
-- A LSX não tem cancelamento de consulta agendada (só do pronto atendimento). O cancelamento aqui
-- marca o pedido como CANCELLED (status novo, só deste caminho), cancela o agendamento local (sem
-- lembrete), libera as chaves do pedido, devolve o crédito NA HORA (uso RESTORED, extrato RESTORE)
-- e abre a pendência clinic_session_lsx_cancel_required só para a equipe tirar a sessão da agenda
-- da clínica. Decisão (revisão de 04/11): a regra do dono é "cancelar com 24 h gera crédito", e
-- tirar da agenda da LSX é tarefa interna que não depende do paciente; prender o crédito até uma
-- conciliação sem tela deixava o paciente sem a sessão que pagou. A baixa da pendência
-- (eva_clinic_session_reconcile, LSX_CANCELLED) é só operacional e não mexe no saldo.
--
-- Resultado incerto: UNKNOWN, ou COMMIT_PENDING parado há mais de 1 h, abre
-- clinic_session_reconcile_required e o crédito segue preso até a equipe conciliar
-- (eva_clinic_session_reconcile, CONFIRMED ou REJECTED). Só a LSX sabe o resultado, por isso
-- não há conclusão automática; a lista de pendências mostra o pedido e a RPC fecha.
--
-- Estorno do pagamento (parcela paga que vira refunded ou cancelled, ou evento de estorno ou
-- chargeback do Asaas): o pacote vai para REVISÃO, o crédito livre sai do extrato (REVERSAL) e a
-- pendência clinic_session_payment_reversed mostra o que já foi usado. Estorno que chega ANTES de
-- o worker dar a parcela como paga (webhook de estorno entre o de recebimento e a rodada da fila):
-- o gatilho da parcela confere a caixa do Asaas antes de dar o crédito e, achando o estorno, põe o
-- pacote em REVISÃO (reversed_before_paid) sem crédito nenhum e com a mesma pendência.
--
-- Carrinho: cada horário traz o id da especialidade na LSX; o nome vem do catálogo. O banco exige
-- um único id em todos os horários; a Edge do checkout (eva-patient-plan-checkout) confere na LSX
-- que o nome desse id é o nome do pacote antes de chamar a RPC, e recusa sem PIX se não bater.
--
-- O PIX do pacote usa a mesma fila, o mesmo tipo (CLINIC_CONSULTATION) e a mesma origem de parcela
-- (eva_clinic_paid_consultation) da consulta paga, de propósito: a parcela já fica fora do status,
-- da régua, da suspensão e do painel, e o telefone do titular já vale, sem remendar essas funções.
-- O gatilho da consulta ignora a parcela do pacote (não acha a consulta) e o gatilho novo cuida dela.
--
-- Pagamento parcial: a parcela só vira paid com o valor inteiro, então parte paga nunca gera crédito.
-- Vencido o prazo com parte paga, o pacote vai para REVISÃO com clinic_session_refund_required.
--
-- SECURITY DEFINER (justificativa, todas as RPCs públicas abaixo e os gatilhos): pacotes, extrato,
-- pedidos, contratos, a fila de cobrança e a tabela de preço ficam no schema private, sem acesso
-- da API. As do paciente agem só sobre o próprio titular, com a prova do BFF; o claim só para
-- service_role (a Edge); a conciliação só para quem tem finance.management.manage. search_path
-- vazio. Registradas em eva_pentest_grants_rls.test.sql.
-- Só aditiva; os remendos mantêm dono, ACL, SECURITY DEFINER, volatilidade e search_path.
begin;

-- dono: Ederson (Diretoria) liga depois de conferir preço, LSX e a homologação.
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_session_package',false)
on conflict(flag_key) do nothing;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.clinic.session_package.buy','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false),
 ('patient.clinic.session_package.refund','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false)
on conflict(command_type) do nothing;

-- ── Tabelas ─────────────────────────────────────────────────────────────────────────────────
create table private.eva_clinic_session_packages (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid not null references public.eva_products(id) on delete restrict,
 contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
 installment_id uuid not null unique references public.eva_finance_installments(id) on delete restrict,
 holder_client_id uuid not null,
 sessions integer not null check(sessions between 1 and 12),
 -- Rótulo da especialidade comprada; o que trava o uso do crédito é price_rule.
 specialty_name text not null check(length(btrim(specialty_name)) between 1 and 160),
 -- Preço congelado: a tabela única pode mudar, o pacote comprado não.
 unit_cents bigint not null check(unit_cents>0),
 total_cents bigint not null check(total_cents>0),
 price_rule text not null references private.eva_consultation_price_rules(rule_code) on delete restrict,
 subscriber boolean not null,
 status text not null default 'AWAITING_PAYMENT' check(status in ('AWAITING_PAYMENT','PAID','EXPIRED','REVIEW')),
 review_reason text check(review_reason is null or review_reason ~ '^[a-z0-9_]{1,80}$'),
 due_date date not null,
 expires_on date not null,
 requested_by uuid not null,
 request_command_id uuid,
 paid_at timestamptz,
 credits_expire_at timestamptz,
 closed_at timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 check(total_cents=sessions*unit_cents),
 check(status<>'PAID' or (paid_at is not null and credits_expire_at is not null))
);
-- Um PIX de pacote aberto por contrato: nunca dois ao mesmo tempo.
create unique index eva_clinic_session_packages_one_open
 on private.eva_clinic_session_packages(contract_id) where status='AWAITING_PAYMENT';
create index eva_clinic_session_packages_holder
 on private.eva_clinic_session_packages(empresa_id,holder_client_id,credits_expire_at) where status='PAID';
alter table private.eva_clinic_session_packages enable row level security;
create policy eva_clinic_session_packages_no_direct_access on private.eva_clinic_session_packages
 for all to public using (false) with check (false);
revoke all on private.eva_clinic_session_packages from public,anon,authenticated,service_role;

-- Horários do carrinho, um por sessão. request_id só depois do pagamento.
create table private.eva_clinic_session_slots (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 package_id uuid not null references private.eva_clinic_session_packages(id) on delete restrict,
 slot_no integer not null check(slot_no between 1 and 12),
 beneficiary_client_id uuid not null,
 specialty text not null check(length(btrim(specialty)) between 1 and 160),
 requested_date date not null,
 requested_time text not null check(requested_time ~ '^[0-9]{1,2}:[0-9]{2}(:[0-9]{2})?$'),
 requested_doctor text check(requested_doctor is null or length(btrim(requested_doctor)) between 1 and 160),
 request_id uuid references public.eva_clinic_appointment_requests(id) on delete restrict,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(package_id,slot_no),
 unique(package_id,beneficiary_client_id,requested_date,requested_time)
);
alter table private.eva_clinic_session_slots enable row level security;
create policy eva_clinic_session_slots_no_direct_access on private.eva_clinic_session_slots
 for all to public using (false) with check (false);
revoke all on private.eva_clinic_session_slots from public,anon,authenticated,service_role;

-- Uma sessão marcada com crédito, por pedido.
create table private.eva_clinic_session_uses (
 request_id uuid primary key references public.eva_clinic_appointment_requests(id) on delete restrict,
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 package_id uuid not null references private.eva_clinic_session_packages(id) on delete restrict,
 beneficiary_client_id uuid not null,
 scheduled_at timestamptz not null,
 status text not null default 'SELECTED' check(status in ('SELECTED','HELD','CONSUMED','RELEASED','RESTORED')),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create index eva_clinic_session_uses_held on private.eva_clinic_session_uses(package_id) where status='HELD';
alter table private.eva_clinic_session_uses enable row level security;
create policy eva_clinic_session_uses_no_direct_access on private.eva_clinic_session_uses
 for all to public using (false) with check (false);
revoke all on private.eva_clinic_session_uses from public,anon,authenticated,service_role;

-- Extrato de créditos: o saldo é a soma de delta, nunca um contador guardado.
create table private.eva_clinic_session_ledger (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 package_id uuid not null references private.eva_clinic_session_packages(id) on delete restrict,
 request_id uuid references public.eva_clinic_appointment_requests(id) on delete restrict,
 kind text not null check(kind in ('PURCHASE','CONSUME','RESTORE','REFUND','EXPIRE','REVERSAL')),
 delta integer not null,
 refund_cents bigint check(refund_cents is null or refund_cents>0),
 -- CONSUME que gastou crédito de sessão cancelada, não crédito comprado.
 from_restored boolean not null default false,
 actor_user_id uuid,
 created_at timestamptz not null default now(),
 check((kind in ('PURCHASE','RESTORE') and delta>0) or (kind in ('CONSUME','REFUND','EXPIRE','REVERSAL') and delta<0)),
 check((kind='REFUND')=(refund_cents is not null)),
 check(kind not in ('CONSUME','RESTORE') or request_id is not null)
);
create unique index eva_clinic_session_ledger_one_purchase
 on private.eva_clinic_session_ledger(package_id) where kind='PURCHASE';
create unique index eva_clinic_session_ledger_one_per_request
 on private.eva_clinic_session_ledger(request_id,kind) where kind in ('CONSUME','RESTORE');
create index eva_clinic_session_ledger_package on private.eva_clinic_session_ledger(package_id,created_at);
alter table private.eva_clinic_session_ledger enable row level security;
create policy eva_clinic_session_ledger_no_direct_access on private.eva_clinic_session_ledger
 for all to public using (false) with check (false);
revoke all on private.eva_clinic_session_ledger from public,anon,authenticated,service_role;

-- Sessão cancelada pelo paciente: superconjunto da checagem antiga.
alter table public.eva_clinic_appointment_requests drop constraint eva_clinic_appointment_requests_status_check;
alter table public.eva_clinic_appointment_requests add constraint eva_clinic_appointment_requests_status_check
 check(status in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED','COMMIT_PENDING','CONFIRMED','REJECTED','UNKNOWN','CANCELLED'));

-- ── Regras ──────────────────────────────────────────────────────────────────────────────────
create function private.eva_clinic_session_package_enabled(p_empresa_id uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select coalesce(private.eva_clinic_paid_consultation_enabled(p_empresa_id),false)
  and coalesce(private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_session_package'),false);
$$;
revoke all on function private.eva_clinic_session_package_enabled(uuid) from public,anon,authenticated,service_role;

-- Mesma regra de isMentalHealthSpecialty (supabase/functions/_shared/clinic-catalog.ts).
create function private.eva_clinic_session_specialty_ok(p_specialty_name text)
returns boolean language sql immutable security invoker set search_path='' as $$
 select lower(translate(coalesce(p_specialty_name,''),'ÁÀÂÃÄáàâãäÉÈÊËéèêëÍÌÎÏíìîïÓÒÔÕÖóòôõöÚÙÛÜúùûüÇç',
  'AAAAAaaaaaEEEEeeeeIIIIiiiiOOOOOoooooUUUUuuuuCc')) ~ 'psico|psican|psiquiat|saude mental';
$$;
revoke all on function private.eva_clinic_session_specialty_ok(text) from public,anon,authenticated,service_role;

create function private.eva_clinic_session_balance(p_package_id uuid)
returns integer language sql stable security invoker set search_path='' as $$
 select coalesce(sum(l.delta),0)::integer from private.eva_clinic_session_ledger l where l.package_id=p_package_id;
$$;
revoke all on function private.eva_clinic_session_balance(uuid) from public,anon,authenticated,service_role;

create function private.eva_clinic_session_held(p_package_id uuid)
returns integer language sql stable security invoker set search_path='' as $$
 select count(*)::integer from private.eva_clinic_session_uses u where u.package_id=p_package_id and u.status='HELD';
$$;
revoke all on function private.eva_clinic_session_held(uuid) from public,anon,authenticated,service_role;

-- Crédito livre: pago, dentro da validade, tirando o que está preso numa confirmação.
create function private.eva_clinic_session_available(p private.eva_clinic_session_packages)
returns integer language sql stable security invoker set search_path='' as $$
 select case when p.status='PAID' and p.credits_expire_at>now()
  then greatest(private.eva_clinic_session_balance(p.id)-private.eva_clinic_session_held(p.id),0) else 0 end;
$$;
revoke all on function private.eva_clinic_session_available(private.eva_clinic_session_packages) from public,anon,authenticated,service_role;

-- Crédito de sessão cancelada ainda não gasto: serve para remarcar, nunca para reembolso.
create function private.eva_clinic_session_restored_left(p_package_id uuid)
returns integer language sql stable security invoker set search_path='' as $$
 select greatest(count(*) filter (where l.kind='RESTORE')-count(*) filter (where l.kind='CONSUME' and l.from_restored),0)::integer
 from private.eva_clinic_session_ledger l where l.package_id=p_package_id;
$$;
revoke all on function private.eva_clinic_session_restored_left(uuid) from public,anon,authenticated,service_role;

-- Reembolsável: o livre menos o restaurado. O que está preso gasta o restaurado primeiro.
create function private.eva_clinic_session_refundable(p private.eva_clinic_session_packages)
returns integer language sql stable security invoker set search_path='' as $$
 select greatest(private.eva_clinic_session_available(p)
  -greatest(private.eva_clinic_session_restored_left(p.id)-private.eva_clinic_session_held(p.id),0),0);
$$;
revoke all on function private.eva_clinic_session_refundable(private.eva_clinic_session_packages) from public,anon,authenticated,service_role;

-- O próprio cliente ou dependente ativo dele: quem pode usar o crédito de p_holder.
create function private.eva_clinic_session_covers(p_empresa_id uuid,p_holder uuid,p_beneficiary uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select p_holder=p_beneficiary or exists(select 1 from public.eva_client_relationships r
  where r.empresa_id=p_empresa_id and r.responsible_client_id=p_holder and r.beneficiary_client_id=p_beneficiary
    and r.relationship_type='DEPENDENT' and r.status='ACTIVE' and r.valid_from<=now()
    and (r.valid_until is null or r.valid_until>now()));
$$;
revoke all on function private.eva_clinic_session_covers(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Resultado incerto da LSX: pendência para a equipe conciliar. O crédito segue preso.
create function private.eva_clinic_session_reconcile_issue(p_request_id uuid,p_package_id uuid,p_reason text)
returns void language sql security invoker set search_path='' as $$
 insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
 select k.empresa_id,k.product_id,'patient.clinic.session_use',p_request_id,'clinic_session_reconcile_required','ERROR',
  jsonb_build_object('requestId',p_request_id,'packageId',k.id,'reason',p_reason)
 from private.eva_clinic_session_packages k where k.id=p_package_id
 on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
$$;
revoke all on function private.eva_clinic_session_reconcile_issue(uuid,uuid,text) from public,anon,authenticated,service_role;

-- PIX não pago no prazo: parcela cancelada (nunca vira atraso). Crédito vencido: sai do saldo.
-- Confirmação abandonada em COMMIT_PENDING: pendência, para o crédito não ficar preso calado.
create function private.eva_clinic_session_expire(p_empresa_id uuid)
returns integer language plpgsql security invoker set search_path='' as $$
declare k private.eva_clinic_session_packages; u private.eva_clinic_session_uses;
 today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date; n integer:=0; v_left integer;
begin
 for k in select * from private.eva_clinic_session_packages
  where empresa_id=p_empresa_id and status='AWAITING_PAYMENT' and expires_on<today
  order by id for update skip locked
 loop
  update public.eva_finance_installments set status='cancelled',updated_at=now()
   where id=k.installment_id and status in ('pending','overdue');
  if not found then
   -- Pagou só parte: nada de crédito, e o pacote não pode ficar aberto calado com o dinheiro.
   if exists(select 1 from public.eva_finance_installments i where i.id=k.installment_id and i.status='partial') then
    update private.eva_clinic_session_packages set status='REVIEW',review_reason='partial_payment',
     closed_at=now(),updated_at=now() where id=k.id;
    insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
    values(k.empresa_id,k.product_id,'patient.clinic.session_package',k.id,'clinic_session_refund_required','ERROR',
     jsonb_build_object('contractId',k.contract_id,'installmentId',k.installment_id,'totalCents',k.total_cents,'reason','partial_payment'))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
    n:=n+1;
   end if;
   continue;
  end if;
  update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
   last_error_code='clinic_session_package_expired',updated_at=now() where installment_id=k.installment_id and status='PENDING';
  update private.eva_clinic_session_packages set status='EXPIRED',closed_at=now(),updated_at=now() where id=k.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.session_package.expired','FINANCE_CONTROL',
   jsonb_build_object('packageId',k.id,'installmentId',k.installment_id,'totalCents',k.total_cents));
  n:=n+1;
 end loop;
 for k in select * from private.eva_clinic_session_packages
  where empresa_id=p_empresa_id and status='PAID' and credits_expire_at<=now()
  order by id for update skip locked
 loop
  -- O que está preso numa confirmação fica: se a clínica recusar, a próxima rodada tira.
  v_left:=private.eva_clinic_session_balance(k.id)-private.eva_clinic_session_held(k.id);
  if v_left<=0 then continue; end if;
  insert into private.eva_clinic_session_ledger(empresa_id,package_id,kind,delta) values(k.empresa_id,k.id,'EXPIRE',-v_left);
  n:=n+1;
 end loop;
 for u in select s.* from private.eva_clinic_session_uses s
   join public.eva_clinic_appointment_requests r on r.id=s.request_id
  where s.empresa_id=p_empresa_id and s.status='HELD' and r.status='COMMIT_PENDING' and s.updated_at<now()-interval '1 hour'
 loop
  perform private.eva_clinic_session_reconcile_issue(u.request_id,u.package_id,'commit_pending_stale');
 end loop;
 return n;
end; $$;
revoke all on function private.eva_clinic_session_expire(uuid) from public,anon,authenticated,service_role;

-- Escolhe o pacote deste pedido, o que vence antes. Nome conferido na LSX, nunca do navegador.
create function private.eva_clinic_session_pick(r public.eva_clinic_appointment_requests)
returns uuid language sql stable security invoker set search_path='' as $$
 select p.id from private.eva_clinic_session_packages p
 where p.empresa_id=r.empresa_id and p.status='PAID'
   and p.credits_expire_at>private.eva_clinic_request_scheduled_at(r)
   and private.eva_clinic_session_covers(r.empresa_id,p.holder_client_id,r.beneficiary_client_id)
   and private.eva_clinic_session_available(p)>0
   and exists(select 1 from private.eva_clinic_consultation_quotes q
    where q.request_id=r.id and private.eva_clinic_session_specialty_ok(q.specialty_name)
     and (private.eva_consultation_price_rule(q.specialty_name)).rule_code=p.price_rule)
 order by p.credits_expire_at,p.id limit 1;
$$;
revoke all on function private.eva_clinic_session_pick(public.eva_clinic_appointment_requests) from public,anon,authenticated,service_role;

create function private.eva_clinic_session_package_view(k private.eva_clinic_session_packages)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('packageId',k.id,'sessions',k.sessions,'unitCents',k.unit_cents,'totalCents',k.total_cents,
  'status',k.status,'dueDate',k.due_date,'paidAt',k.paid_at,'expiresAt',k.credits_expire_at,
  'availableCredits',private.eva_clinic_session_available(k),'refundableCredits',private.eva_clinic_session_refundable(k),
  'chargeStatus',g.status,
  'paymentUrl',case when k.status='AWAITING_PAYMENT' and g.status='CREATED' then g.payment_url end)
 from (select 1) one
 left join private.eva_finance_contract_provider_charges g on g.installment_id=k.installment_id;
$$;
revoke all on function private.eva_clinic_session_package_view(private.eva_clinic_session_packages) from public,anon,authenticated,service_role;

-- ── Portão: crédito conta como pago ─────────────────────────────────────────────────────────
-- Igual a 20261028270000 (mesma assinatura, ACL e SECURITY DEFINER) com o crédito depois da
-- consulta grátis da degustação: a grátis vem primeiro, para não gastar crédito à toa.
create or replace function public.eva_clinic_paid_consultation_gate(p_request_id uuid,p_specialty_name text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.eva_clinic_appointment_requests; v_name text:=left(btrim(regexp_replace(coalesce(p_specialty_name,''),'\s+',' ','g')),160);
 v_paid boolean; v_quoted boolean; v_deg uuid; v_package uuid;
begin
 if auth.role() is distinct from 'service_role' then
  raise exception 'service_role_required' using errcode='42501'; end if;
 select * into r from public.eva_clinic_appointment_requests where id=p_request_id;
 if r.id is null then raise exception 'clinic_request_not_found' using errcode='P0002'; end if;
 if not coalesce(private.eva_clinic_paid_consultation_enabled(r.empresa_id),false) then
  return jsonb_build_object('required',false,'paid',false,'externalEffects',false); end if;
 perform private.eva_clinic_paid_consultation_expire(r.empresa_id);
 if v_name<>'' then
  insert into private.eva_clinic_consultation_quotes(request_id,empresa_id,specialty_name)
  values(r.id,r.empresa_id,v_name) on conflict(request_id) do nothing;
 end if;
 v_paid:=exists(select 1 from private.eva_clinic_paid_consultations k where k.request_id=r.id and k.status='PAID');
 v_quoted:=exists(select 1 from private.eva_clinic_consultation_quotes q where q.request_id=r.id);
 -- 1ª consulta grátis da degustação: nunca para quem já pagou ou já tem PIX aberto.
 if not v_paid and not exists(select 1 from private.eva_clinic_paid_consultations k
   where k.request_id=r.id and k.status='AWAITING_PAYMENT') then
  if r.status in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED') then
   perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao:'||r.beneficiary_client_id::text,0));
   v_deg:=private.eva_clinic_degustacao_free_for(r);
   if v_deg is not null then
    insert into private.eva_clinic_degustacao_consultas(request_id,empresa_id,product_id,client_id,degustacao_id,scheduled_at)
    values(r.id,r.empresa_id,r.product_id,r.beneficiary_client_id,v_deg,private.eva_clinic_request_scheduled_at(r))
    on conflict(request_id) do update set degustacao_id=excluded.degustacao_id,scheduled_at=excluded.scheduled_at,
     released_at=null,release_reason=null,updated_at=now();
   else
    update private.eva_clinic_degustacao_consultas set released_at=now(),release_reason='not_eligible',updated_at=now()
     where request_id=r.id and released_at is null;
   end if;
  end if;
  if exists(select 1 from private.eva_clinic_degustacao_consultas f where f.request_id=r.id and f.released_at is null) then
   -- Virou grátis depois de escolher crédito: o pacote não paga esta sessão.
   update private.eva_clinic_session_uses set status='RELEASED',updated_at=now() where request_id=r.id and status='SELECTED';
   return jsonb_build_object('required',false,'paid',false,'free',true,'freeReason','DEGUSTACAO','lsxTag','TRIAL',
    'quoted',v_quoted,'externalEffects',false);
  end if;
  -- Crédito do pacote: só escolhe aqui; prende na reserva da confirmação e gasta no CONFIRMED.
  -- Sem olhar a flag do pacote: ela bloqueia a compra, não o que já foi pago.
  if r.status in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED') then
   perform private.eva_clinic_session_expire(r.empresa_id);
   v_package:=private.eva_clinic_session_pick(r);
   if v_package is not null then
    insert into private.eva_clinic_session_uses(request_id,empresa_id,package_id,beneficiary_client_id,scheduled_at)
    values(r.id,r.empresa_id,v_package,r.beneficiary_client_id,private.eva_clinic_request_scheduled_at(r))
    on conflict(request_id) do update set package_id=excluded.package_id,scheduled_at=excluded.scheduled_at,
     status='SELECTED',updated_at=now()
     where private.eva_clinic_session_uses.status in ('SELECTED','RELEASED');
   else
    update private.eva_clinic_session_uses set status='RELEASED',updated_at=now()
     where request_id=r.id and status='SELECTED';
   end if;
  end if;
  if exists(select 1 from private.eva_clinic_session_uses u where u.request_id=r.id and u.status in ('SELECTED','HELD','CONSUMED')) then
   return jsonb_build_object('required',true,'paid',true,'credit',true,'quoted',v_quoted,'externalEffects',false);
  end if;
 end if;
 return jsonb_build_object('required',true,'paid',v_paid,'quoted',v_quoted,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_paid_consultation_gate(uuid,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_paid_consultation_gate(uuid,text) to service_role;

-- SECURITY DEFINER: disparado pela Edge (service role) ao reservar e ao gravar o resultado da LSX;
-- grava as tabelas privadas do crédito. Falta de crédito na reserva para a confirmação (40001) e
-- o próximo portão cobra, como a consulta grátis da degustação.
create function private.eva_clinic_session_use_guard()
returns trigger language plpgsql security definer set search_path='' as $$
declare u private.eva_clinic_session_uses; k private.eva_clinic_session_packages;
begin
 select * into u from private.eva_clinic_session_uses where request_id=new.id and status in ('SELECTED','HELD') for update;
 if u.request_id is null then
  -- Corrida: outro portão soltou o crédito depois deste liberar. Sem PIX pago nem grátis viva, a
  -- confirmação para aqui, senão a sessão sairia sem gastar nada.
  if new.status='COMMIT_PENDING' and coalesce(private.eva_clinic_paid_consultation_enabled(new.empresa_id),false)
   and exists(select 1 from private.eva_clinic_session_uses s where s.request_id=new.id and s.status='RELEASED')
   and not exists(select 1 from private.eva_clinic_paid_consultations c where c.request_id=new.id and c.status='PAID')
   and not exists(select 1 from private.eva_clinic_degustacao_consultas f where f.request_id=new.id and f.released_at is null) then
   raise exception 'clinic_session_credit_unavailable' using errcode='40001'; end if;
  return new;
 end if;
 select * into strict k from private.eva_clinic_session_packages where id=u.package_id for update;
 if new.status='COMMIT_PENDING' then
  if u.status='SELECTED' then
   if private.eva_clinic_session_available(k)<=0 or k.credits_expire_at<=u.scheduled_at then
    raise exception 'clinic_session_credit_unavailable' using errcode='40001'; end if;
   update private.eva_clinic_session_uses set status='HELD',updated_at=now() where request_id=new.id;
  end if;
 elsif new.status='UNKNOWN' then
  perform private.eva_clinic_session_reconcile_issue(new.id,k.id,'provider_outcome_unknown');
 elsif new.status='REJECTED' then
  update private.eva_clinic_session_uses set status='RELEASED',updated_at=now() where request_id=new.id;
 elsif new.status='CONFIRMED' then
  update private.eva_clinic_session_uses set status='CONSUMED',updated_at=now() where request_id=new.id;
  insert into private.eva_clinic_session_ledger(empresa_id,package_id,request_id,kind,delta,from_restored)
  values(k.empresa_id,k.id,new.id,'CONSUME',-1,private.eva_clinic_session_restored_left(k.id)>0);
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.session_package.consumed','FINANCE_CONTROL',
   jsonb_build_object('packageId',k.id,'requestId',new.id,'unitCents',k.unit_cents));
 end if;
 return new;
end; $$;
revoke all on function private.eva_clinic_session_use_guard() from public,anon,authenticated,service_role;
create trigger eva_clinic_session_use_guard before update of status on public.eva_clinic_appointment_requests
 for each row when (new.status in ('COMMIT_PENDING','CONFIRMED','REJECTED','UNKNOWN') and old.status is distinct from new.status)
 execute function private.eva_clinic_session_use_guard();

-- ── Compra ──────────────────────────────────────────────────────────────────────────────────
-- Confere e normaliza o carrinho: um horário por sessão, sem repetir, de hoje em diante, e um só
-- id de especialidade (o nome desse id é conferido na LSX pela Edge do checkout, não aqui).
create function private.eva_clinic_session_slots_clean(p_sessions integer,p_slots jsonb)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare e jsonb; v_out jsonb:='[]'::jsonb; v_today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
begin
 if jsonb_typeof(p_slots) is distinct from 'array' or jsonb_array_length(p_slots)<>p_sessions then
  raise exception 'patient_session_package_invalid' using errcode='22023'; end if;
 for e in select x.value from jsonb_array_elements(p_slots) x
 loop
  if jsonb_typeof(e) is distinct from 'object'
   or coalesce(e->>'beneficiaryClientId','') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
   or length(btrim(coalesce(e->>'specialty',''))) not between 1 and 160
   or coalesce(e->>'date','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
   or coalesce(e->>'time','') !~ '^[0-9]{1,2}:[0-9]{2}(:[0-9]{2})?$'
   or (e->>'doctor' is not null and length(btrim(e->>'doctor')) not between 1 and 160)
   or (e->>'date')::date<v_today then
   raise exception 'patient_session_package_invalid' using errcode='22023'; end if;
  v_out:=v_out||jsonb_build_array(jsonb_build_object('beneficiaryClientId',e->>'beneficiaryClientId','specialty',btrim(e->>'specialty'),
   'date',e->>'date','time',e->>'time','doctor',nullif(btrim(coalesce(e->>'doctor','')),'')));
 end loop;
 if (select count(*) from (select distinct x.value->>'beneficiaryClientId',x.value->>'date',x.value->>'time' from jsonb_array_elements(v_out) x) d)<>p_sessions then
  raise exception 'patient_session_package_invalid' using errcode='22023'; end if;
 -- Horários de especialidades diferentes no mesmo pacote: o crédito nasceria com uma regra de
 -- preço e parte das sessões cairia na consulta paga avulsa.
 if (select count(distinct x.value->>'specialty') from jsonb_array_elements(v_out) x)<>1 then
  raise exception 'patient_session_package_invalid' using errcode='22023'; end if;
 return v_out;
end; $$;
revoke all on function private.eva_clinic_session_slots_clean(integer,jsonb) from public,anon,authenticated,service_role;

create function public.eva_clinic_session_package_request(p_sessions integer,p_expected_total_cents bigint,p_idempotency_key text,p_specialty_name text,p_slots jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; prior public.eva_commands;
 k private.eva_clinic_session_packages; scope jsonb; payload jsonb; result jsonb; price jsonb; v_empresa uuid; v_client uuid; v_product uuid;
 v_contract uuid; v_unit bigint; v_due date; command_id uuid:=gen_random_uuid(); package_id uuid:=gen_random_uuid();
 installment_id uuid; installment_no integer; v_slots jsonb; v_name text:=left(btrim(regexp_replace(coalesce(p_specialty_name,''),'\s+',' ','g')),160);
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 v_empresa:=(scope->>'empresaId')::uuid; v_client:=(scope->>'clientId')::uuid; v_product:=(scope->>'productId')::uuid;
 if not coalesce(private.eva_clinic_session_package_enabled(v_empresa),false) then
  raise exception 'patient_session_package_disabled' using errcode='42501'; end if;
 if p_sessions is null or p_sessions not between 1 and 12 or p_expected_total_cents is null or p_expected_total_cents<=0
  or coalesce(p_idempotency_key,'') !~ '^[A-Za-z0-9_-]{16,100}$' or not private.eva_clinic_session_specialty_ok(v_name) then
  raise exception 'patient_session_package_invalid' using errcode='22023'; end if;
 v_slots:=private.eva_clinic_session_slots_clean(p_sessions,p_slots);
 v_contract:=private.eva_clinic_paid_consultation_contract(v_empresa,v_client);
 if v_contract is null then raise exception 'patient_session_package_requires_plan' using errcode='42501'; end if;
 -- O titular marca para si ou para dependente dele, nunca para terceiro.
 if exists(select 1 from jsonb_array_elements(v_slots) x
   where not private.eva_clinic_session_covers(v_empresa,v_client,(x.value->>'beneficiaryClientId')::uuid)) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 -- Prova do BFF e dono do contrato (mesma guarda da consulta paga). Dependente não compra.
 c:=private.eva_patient_contract_holder(v_contract);
 if not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 select * into c from public.eva_finance_contracts where id=c.id for update;
 payload:=jsonb_build_object('sessions',p_sessions,'expectedTotalCents',p_expected_total_cents,'specialtyName',v_name,'slots',v_slots);
 select * into prior from public.eva_commands where empresa_id=c.empresa_id and command_type='patient.clinic.session_package.buy' and idempotency_key=p_idempotency_key;
 if prior.id is not null then
  if prior.payload is distinct from payload or prior.actor_user_id is distinct from uid then
   raise exception 'patient_session_package_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('replayed',true);
 end if;
 perform private.eva_clinic_session_expire(c.empresa_id);
 select * into k from private.eva_clinic_session_packages where contract_id=c.id and status='AWAITING_PAYMENT';
 if k.id is not null then
  -- O mesmo carrinho de novo (outra aba, resposta perdida): o mesmo PIX, nunca um segundo.
  if k.sessions=p_sessions and k.total_cents=p_expected_total_cents and k.specialty_name=v_name
   and v_slots=(select jsonb_agg(jsonb_build_object('beneficiaryClientId',z.beneficiary_client_id::text,'specialty',z.specialty,
     'date',z.requested_date::text,'time',z.requested_time,'doctor',z.requested_doctor) order by z.slot_no)
    from private.eva_clinic_session_slots z where z.package_id=k.id) then
   return jsonb_build_object('requested',true,'packageId',k.id,'empresaId',k.empresa_id,'totalCents',k.total_cents,
    'externalEffects',false,'replayed',true);
  end if;
  raise exception 'patient_session_package_pending' using errcode='42501';
 end if;
 price:=private.eva_clinic_paid_consultation_price(c.empresa_id,v_product,v_client,v_name);
 v_unit:=(price->>'amountCents')::bigint;
 if v_unit*p_sessions<>p_expected_total_cents then
  raise exception 'patient_session_package_quote_changed' using errcode='40001'; end if;
 select * into strict s from private.eva_patient_plan_subscriptions where contract_id=c.id for update;
 v_due:=private.eva_cobranca_pix_min_due(c.empresa_id);
 select 310000+count(*)::integer+1 into installment_no from private.eva_clinic_session_packages where contract_id=c.id;
 insert into public.eva_finance_installments(empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values(c.empresa_id,c.id,installment_no,v_due,p_expected_total_cents,'pending','eva_clinic_paid_consultation','session-package:'||package_id::text)
 returning id into installment_id;
 result:=jsonb_build_object('requested',true,'packageId',package_id,'empresaId',c.empresa_id,'sessions',p_sessions,
  'unitCents',v_unit,'totalCents',p_expected_total_cents,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(command_id,c.empresa_id,v_product,'patient.clinic.session_package.buy','finance.contract',c.id,p_idempotency_key,payload,
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into private.eva_clinic_session_packages(id,empresa_id,product_id,contract_id,installment_id,holder_client_id,sessions,specialty_name,
  unit_cents,total_cents,price_rule,subscriber,due_date,expires_on,requested_by,request_command_id)
 values(package_id,c.empresa_id,v_product,c.id,installment_id,v_client,p_sessions,v_name,v_unit,p_expected_total_cents,price->>'rule',
  (price->>'subscriber')::boolean,v_due,v_due+1,uid,command_id);
 insert into private.eva_clinic_session_slots(empresa_id,package_id,slot_no,beneficiary_client_id,specialty,requested_date,requested_time,requested_doctor)
 select c.empresa_id,package_id,x.ord::integer,(x.value->>'beneficiaryClientId')::uuid,x.value->>'specialty',(x.value->>'date')::date,
  x.value->>'time',x.value->>'doctor'
 from jsonb_array_elements(v_slots) with ordinality x(value,ord);
 insert into private.eva_finance_contract_provider_charges(empresa_id,contract_id,installment_id,kind,account_ref,external_reference,amount_cents,due_date)
 values(c.empresa_id,c.id,installment_id,'CLINIC_CONSULTATION',s.account_ref,'eva-contract-charge:'||installment_id::text,p_expected_total_cents,v_due);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(c.empresa_id,v_product,'finance.contract',c.id,'patient.clinic.session_package.requested','FINANCE_CONTROL',
  jsonb_build_object('packageId',package_id,'sessions',p_sessions,'unitCents',v_unit,'totalCents',p_expected_total_cents),command_id,uid);
 return result;
end; $$;
revoke all on function public.eva_clinic_session_package_request(integer,bigint,text,text,jsonb) from public,anon,service_role;
grant execute on function public.eva_clinic_session_package_request(integer,bigint,text,text,jsonb) to authenticated;

-- O checkout Edge gera o PIX na hora (service role + prova do BFF). Mesmas regras de lease da
-- consulta paga: PENDING faz um POST; UNKNOWN ou lease vencido só consulta (GET).
create function public.eva_clinic_session_package_charge_claim(p_actor_user_id uuid,p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare k private.eva_clinic_session_packages; g private.eva_finance_contract_provider_charges; c public.eva_finance_contracts;
 cu public.eva_finance_customers; v_doc text; v_phone text; v_mode text; v_lease uuid:=gen_random_uuid();
begin
 if auth.role() is distinct from 'service_role' or jsonb_typeof(p_input) is distinct from 'object'
  or not coalesce(private.eva_patient_plan_native_actor(p_actor_user_id,p_input),false)
  or coalesce(p_input->>'packageId','') !~ '^[0-9a-f-]{36}$' or coalesce(p_input->>'accountRef','') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 select * into k from private.eva_clinic_session_packages where id=(p_input->>'packageId')::uuid for update;
 select * into c from public.eva_finance_contracts where id=k.contract_id;
 if k.id is null or k.requested_by is distinct from p_actor_user_id
  or not exists(select 1 from public.eva_client_auth_links l where l.empresa_id=c.empresa_id and l.client_id=c.source_lead_id
   and l.user_id=p_actor_user_id and l.status='ACTIVE') then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 select * into g from private.eva_finance_contract_provider_charges where installment_id=k.installment_id for update;
 if g.id is null or g.account_ref is distinct from p_input->>'accountRef' then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 if g.status='CREATED' then
  return jsonb_build_object('status','CREATED','packageId',k.id,'paymentUrl',g.payment_url,'paymentId',g.provider_payment_id,'externalEffects',false); end if;
 if k.status<>'AWAITING_PAYMENT' then
  return jsonb_build_object('status',k.status,'packageId',k.id,'externalEffects',false); end if;
 if p_input->>'readOnly'='true' then
  return jsonb_build_object('status',case g.status when 'DISPATCHING' then 'IN_PROGRESS' when 'PENDING' then 'IN_PROGRESS' else g.status end,
   'packageId',k.id,'externalEffects',false); end if;
 if g.status='REVIEW' or g.attempts>=10 then
  return jsonb_build_object('status','REVIEW','packageId',k.id,'externalEffects',false); end if;
 if g.status='DISPATCHING' and g.lease_until>=now() then
  return jsonb_build_object('status','IN_PROGRESS','packageId',k.id,'externalEffects',false); end if;
 select * into cu from public.eva_finance_customers where id=c.customer_id and empresa_id=c.empresa_id;
 v_doc:=regexp_replace(coalesce(cu.document,''),'[^0-9]','','g');
 v_phone:=private.eva_patient_plan_holder_phone(c.id);
 if cu.id is null or nullif(btrim(cu.legal_name),'') is null or v_doc !~ '^([0-9]{11}|[0-9]{14})$' or v_phone is null then
  update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
   last_error_code='customer_identity_incomplete',updated_at=now() where id=g.id;
  return jsonb_build_object('status','REVIEW','packageId',k.id,'externalEffects',false);
 end if;
 v_mode:=case when g.status='PENDING' then 'DISPATCH' else 'RECONCILE' end;
 update private.eva_finance_contract_provider_charges set status='DISPATCHING',mode=v_mode,lease_id=v_lease,
  lease_until=now()+interval '5 minutes',attempts=attempts+1,updated_at=now() where id=g.id;
 return jsonb_build_object('status',v_mode,'packageId',k.id,'externalEffects',false,'task',jsonb_build_object('taskId',g.id,'leaseId',v_lease,
  'mode',v_mode,'kind',g.kind,'installmentId',g.installment_id,'externalReference',g.external_reference,'amountCents',g.amount_cents,
  'dueDate',g.due_date,'customer',jsonb_build_object('legalName',btrim(cu.legal_name),'document',v_doc,'phone',v_phone)));
end; $$;
revoke all on function public.eva_clinic_session_package_charge_claim(uuid,jsonb) from public,anon,authenticated;
grant execute on function public.eva_clinic_session_package_charge_claim(uuid,jsonb) to service_role;

-- SECURITY DEFINER: disparado pelo lançamento do recebível (service role) e precisa gravar
-- registros privados que nenhum papel da API alcança. Erro aqui nunca desfaz o recebível.
create function private.eva_clinic_session_package_paid()
returns trigger language plpgsql security definer set search_path='' as $$
declare k private.eva_clinic_session_packages; v_now timestamptz:=now();
begin
 select * into k from private.eva_clinic_session_packages where installment_id=new.id for update;
 if k.id is null or k.status='PAID' then return new; end if;
 if k.status='AWAITING_PAYMENT' and exists(select 1 from private.eva_finance_asaas_event_inbox e
   where e.empresa_id=k.empresa_id and e.normalized_event->>'externalReference'='eva-contract-charge:'||k.installment_id::text
     and (e.normalized_event->>'eventType'='PAYMENT_REFUNDED' or e.normalized_event->>'eventType' like '%CHARGEBACK%')) then
  -- Estorno ou chargeback chegou antes de a fila dar a parcela como paga: nenhum crédito nasce
  -- (o gatilho de estorno não teria o que tirar), o pacote vai para revisão e a mesma pendência.
  update private.eva_clinic_session_packages set status='REVIEW',review_reason='reversed_before_paid',
   closed_at=coalesce(closed_at,v_now),updated_at=v_now where id=k.id;
  insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
  values(k.empresa_id,k.product_id,'patient.clinic.session_package',k.id,'clinic_session_payment_reversed','ERROR',
   jsonb_build_object('contractId',k.contract_id,'installmentId',k.installment_id,'totalCents',k.total_cents,'creditsRemoved',0,
    'creditsHeld',0,'refundRequestedCents',0,'creditsUsed',0,'reason','reversed_before_paid'))
  on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.session_package.reversed','FINANCE_CONTROL',
   jsonb_build_object('packageId',k.id,'installmentId',k.installment_id,'creditsRemoved',0,'reason','reversed_before_paid'));
 elsif k.status='AWAITING_PAYMENT' then
  update private.eva_clinic_session_packages set status='PAID',paid_at=v_now,
   credits_expire_at=v_now+interval '12 months',updated_at=v_now where id=k.id;
  insert into private.eva_clinic_session_ledger(empresa_id,package_id,kind,delta) values(k.empresa_id,k.id,'PURCHASE',k.sessions);
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.session_package.paid','FINANCE_CONTROL',
   jsonb_build_object('packageId',k.id,'sessions',k.sessions,'totalCents',k.total_cents));
 else
  -- Pagamento depois do prazo: nada de crédito; revisão e estorno manual.
  update private.eva_clinic_session_packages set status='REVIEW',review_reason='paid_after_close',
   closed_at=coalesce(closed_at,v_now),updated_at=v_now where id=k.id;
  insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
  values(k.empresa_id,k.product_id,'patient.clinic.session_package',k.id,'clinic_session_refund_required','ERROR',
   jsonb_build_object('contractId',k.contract_id,'installmentId',k.installment_id,'amountCents',k.total_cents,'reason','paid_after_close'))
  on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
 end if;
 return new;
exception when others then
 if left(sqlstate,2) in ('40','53','54','55','57','58','XX') then raise; end if;
 -- Pago sem crédito não pode passar calado: a equipe confere e lança à mão.
 insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
 values(new.empresa_id,'patient.clinic.session_installment',new.id,'clinic_session_package_paid_failed','ERROR',
  jsonb_build_object('installmentId',new.id,'sqlstate',sqlstate))
 on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
 return new;
end; $$;
revoke all on function private.eva_clinic_session_package_paid() from public,anon,authenticated,service_role;
create trigger eva_clinic_session_package_paid after update of status on public.eva_finance_installments
 for each row when (new.legacy_source='eva_clinic_paid_consultation' and new.status='paid' and old.status is distinct from 'paid')
 execute function private.eva_clinic_session_package_paid();

-- Estorno do dinheiro: revisão, crédito livre fora do extrato e pendência com o que já foi usado.
create function private.eva_clinic_session_package_reverse(p_package_id uuid)
returns void language plpgsql security invoker set search_path='' as $$
declare k private.eva_clinic_session_packages; v_left integer; v_refunded bigint;
begin
 select * into k from private.eva_clinic_session_packages where id=p_package_id for update;
 if k.id is null or k.status<>'PAID' then return; end if;
 v_left:=private.eva_clinic_session_balance(k.id)-private.eva_clinic_session_held(k.id);
 update private.eva_clinic_session_packages set status='REVIEW',review_reason='payment_reversed',
  closed_at=coalesce(closed_at,now()),updated_at=now() where id=k.id;
 if v_left>0 then
  insert into private.eva_clinic_session_ledger(empresa_id,package_id,kind,delta) values(k.empresa_id,k.id,'REVERSAL',-v_left);
 end if;
 select coalesce(sum(l.refund_cents),0) into v_refunded from private.eva_clinic_session_ledger l where l.package_id=k.id and l.kind='REFUND';
 -- Estorno do que o paciente já pediu de volta por inteiro não é surpresa: sem pendência nova.
 if v_refunded<k.total_cents then
  insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
  values(k.empresa_id,k.product_id,'patient.clinic.session_package',k.id,'clinic_session_payment_reversed','ERROR',
   jsonb_build_object('contractId',k.contract_id,'installmentId',k.installment_id,'totalCents',k.total_cents,'creditsRemoved',greatest(v_left,0),
    'creditsHeld',private.eva_clinic_session_held(k.id),'refundRequestedCents',v_refunded,
    'creditsUsed',(select count(*) from private.eva_clinic_session_uses u where u.package_id=k.id and u.status='CONSUMED')))
  on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
 end if;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
 values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.session_package.reversed','FINANCE_CONTROL',
  jsonb_build_object('packageId',k.id,'installmentId',k.installment_id,'creditsRemoved',greatest(v_left,0)));
end; $$;
revoke all on function private.eva_clinic_session_package_reverse(uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER: disparado por quem estorna a parcela (service role) e grava registros privados.
-- Erro aqui nunca desfaz o estorno: vira pendência para a equipe.
create function private.eva_clinic_session_package_reversed()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 perform private.eva_clinic_session_package_reverse(k.id) from private.eva_clinic_session_packages k where k.installment_id=new.id;
 return new;
exception when others then
 if left(sqlstate,2) in ('40','53','54','55','57','58','XX') then raise; end if;
 insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
 values(new.empresa_id,'patient.clinic.session_installment',new.id,'clinic_session_package_reversal_failed','ERROR',
  jsonb_build_object('installmentId',new.id,'sqlstate',sqlstate))
 on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
 return new;
end; $$;
revoke all on function private.eva_clinic_session_package_reversed() from public,anon,authenticated,service_role;
create trigger eva_clinic_session_package_reversed after update of status on public.eva_finance_installments
 for each row when (new.legacy_source='eva_clinic_paid_consultation' and old.status='paid' and new.status in ('refunded','cancelled'))
 execute function private.eva_clinic_session_package_reversed();

-- SECURITY DEFINER: disparado pela caixa do Asaas (service role). Chargeback e estorno total não
-- mexem na parcela paga do pacote, então a retirada do crédito sai do próprio evento. Estorno
-- parcial fica de fora: é o caminho do reembolso de sessão não agendada. Erro nunca barra o webhook.
create function private.eva_clinic_session_package_provider_reversal()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_ref text:=new.normalized_event->>'externalReference';
begin
 if coalesce(v_ref,'') !~ '^eva-contract-charge:[0-9a-f-]{36}$' then return new; end if;
 perform private.eva_clinic_session_package_reverse(k.id) from private.eva_clinic_session_packages k
  where k.empresa_id=new.empresa_id and k.installment_id=substr(v_ref,length('eva-contract-charge:')+1)::uuid;
 return new;
exception when others then
 if left(sqlstate,2) in ('40','53','54','55','57','58','XX') then raise; end if;
 insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
 values(new.empresa_id,'patient.clinic.session_provider_event',new.id,'clinic_session_package_reversal_failed','ERROR',
  jsonb_build_object('sqlstate',sqlstate))
 on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
 return new;
end; $$;
revoke all on function private.eva_clinic_session_package_provider_reversal() from public,anon,authenticated,service_role;
create trigger eva_clinic_session_package_provider_reversal after insert on private.eva_finance_asaas_event_inbox
 for each row when (new.normalized_event->>'eventType' = 'PAYMENT_REFUNDED' or new.normalized_event->>'eventType' like '%CHARGEBACK%')
 execute function private.eva_clinic_session_package_provider_reversal();
-- Busca do gatilho da parcela (estorno antes do pago) sem varrer a caixa inteira. Aditivo.
create index if not exists eva_finance_asaas_event_inbox_charge_reversal_idx
 on private.eva_finance_asaas_event_inbox(empresa_id,(normalized_event->>'externalReference'))
 where normalized_event->>'eventType'='PAYMENT_REFUNDED' or normalized_event->>'eventType' like '%CHARGEBACK%';

-- Depois do pagamento: nasce o pedido de um horário do carrinho, com os dados guardados na compra.
-- Repetir devolve o mesmo pedido. A confirmação segue pela Edge eva-clinic-appointment, que confere a
-- vaga na LSX e gasta o crédito; recusa ou erro aqui deixam o crédito no saldo.
create function public.eva_clinic_session_slot_request(p_slot_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; z private.eva_clinic_session_slots; k private.eva_clinic_session_packages;
 v_status text; v_request uuid; v_created jsonb;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 select * into z from private.eva_clinic_session_slots where id=p_slot_id for update;
 select * into k from private.eva_clinic_session_packages where id=z.package_id;
 if z.id is null or k.empresa_id is distinct from (scope->>'empresaId')::uuid or k.holder_client_id is distinct from (scope->>'clientId')::uuid
  or not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 if k.status<>'PAID' then raise exception 'patient_session_slot_unavailable' using errcode='42501'; end if;
 v_request:=z.request_id;
 if v_request is null then
  v_created:=public.eva_clinic_appointment_request(k.empresa_id,k.product_id,z.beneficiary_client_id,z.specialty,
   z.requested_date,z.requested_time,z.requested_doctor,z.id::text);
  v_request:=(v_created->'request'->>'id')::uuid;
  update private.eva_clinic_session_slots set request_id=v_request,updated_at=now() where id=z.id;
 end if;
 select r.status into v_status from public.eva_clinic_appointment_requests r where r.id=v_request;
 return jsonb_build_object('requestId',v_request,'status',v_status,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_session_slot_request(uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_session_slot_request(uuid) to authenticated;

-- ── Saldo, reembolso e cancelamento ─────────────────────────────────────────────────────────
-- Sessão de terapia é dado sensível: o dependente vê o saldo do titular, mas só as próprias
-- sessões, e o extrato fica com o titular.
-- p_specialty_name devolve o preço e as opções daquela especialidade; sem ela, os de Psicologia.
create function public.eva_clinic_session_package_context(p_specialty_name text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; v_empresa uuid; v_client uuid; v_contract uuid; price jsonb; v_unit bigint; v_enabled boolean;
 v_name text:=coalesce(nullif(left(btrim(coalesce(p_specialty_name,'')),160),''),'Psicologia');
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 v_empresa:=(scope->>'empresaId')::uuid; v_client:=(scope->>'clientId')::uuid;
 v_enabled:=coalesce(private.eva_clinic_session_package_enabled(v_empresa),false);
 -- Flag desligada esconde a compra, nunca o que já foi pago.
 if not v_enabled and not exists(select 1 from private.eva_clinic_session_packages p
   where p.empresa_id=v_empresa and p.status='PAID' and private.eva_clinic_session_covers(v_empresa,p.holder_client_id,v_client)) then
  return jsonb_build_object('enabled',false,'externalEffects',false); end if;
 perform private.eva_clinic_session_expire(v_empresa);
 v_contract:=private.eva_clinic_paid_consultation_contract(v_empresa,v_client);
 price:=private.eva_clinic_paid_consultation_price(v_empresa,(scope->>'productId')::uuid,v_client,v_name);
 v_unit:=(price->>'amountCents')::bigint;
 -- empresaId e productId: a Edge do checkout acha o provedor da LSX para conferir a especialidade.
 return jsonb_build_object('enabled',true,'empresaId',v_empresa,'productId',scope->>'productId',
  'payable',v_enabled and v_contract is not null,
  'reason',case when not v_enabled then 'DISABLED' when v_contract is null then 'REQUIRES_PLAN' end,
  'unitCents',v_unit,'subscriber',(price->>'subscriber')::boolean,
  'options',(select jsonb_agg(jsonb_build_object('sessions',n,'totalCents',n*v_unit) order by n) from generate_series(1,12) n),
  'matchingCredits',coalesce((select sum(private.eva_clinic_session_available(p))::integer from private.eva_clinic_session_packages p
   where p.empresa_id=v_empresa and p.status='PAID' and p.price_rule=price->>'rule'
     and private.eva_clinic_session_covers(v_empresa,p.holder_client_id,v_client)),0),
  'availableCredits',coalesce((select sum(private.eva_clinic_session_available(p))::integer from private.eva_clinic_session_packages p
   where p.empresa_id=v_empresa and p.status='PAID' and private.eva_clinic_session_covers(v_empresa,p.holder_client_id,v_client)),0),
  'reservedCredits',coalesce((select sum(private.eva_clinic_session_held(p.id))::integer from private.eva_clinic_session_packages p
   where p.empresa_id=v_empresa and p.status='PAID' and private.eva_clinic_session_covers(v_empresa,p.holder_client_id,v_client)),0),
  'packages',coalesce((select jsonb_agg(private.eva_clinic_session_package_view(p)||jsonb_build_object('own',p.holder_client_id=v_client,
    'specialtyName',case when p.holder_client_id=v_client then p.specialty_name end,
    'slots',case when p.status='AWAITING_PAYMENT' then coalesce((select jsonb_agg(jsonb_build_object('date',z.requested_date,'time',z.requested_time) order by z.slot_no)
      from private.eva_clinic_session_slots z where z.package_id=p.id and (p.holder_client_id=v_client or z.beneficiary_client_id=v_client)),'[]'::jsonb)
      else '[]'::jsonb end) order by p.created_at desc)
   from private.eva_clinic_session_packages p
   where p.empresa_id=v_empresa and p.status in ('AWAITING_PAYMENT','PAID')
     and private.eva_clinic_session_covers(v_empresa,p.holder_client_id,v_client)),'[]'::jsonb),
  'pendingSlots',coalesce((select jsonb_agg(jsonb_build_object('slotId',z.id,'date',z.requested_date,'time',z.requested_time)
    order by z.requested_date,z.requested_time)
   from private.eva_clinic_session_slots z join private.eva_clinic_session_packages p on p.id=z.package_id
   left join public.eva_clinic_appointment_requests r on r.id=z.request_id
   where z.empresa_id=v_empresa and p.holder_client_id=v_client and p.status='PAID'
     and (z.request_id is null or r.status in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED'))),'[]'::jsonb),
  'paymentReview',exists(select 1 from private.eva_clinic_session_packages p where p.empresa_id=v_empresa and p.holder_client_id=v_client
    and p.status='REVIEW' and p.review_reason in ('partial_payment','paid_after_close')),
  'statement',coalesce((select jsonb_agg(x.e order by x.ts desc) from (
    select jsonb_build_object('kind',l.kind,'delta',l.delta,'refundCents',l.refund_cents,'createdAt',l.created_at) as e,l.created_at as ts
    from private.eva_clinic_session_ledger l join private.eva_clinic_session_packages p on p.id=l.package_id
    where p.empresa_id=v_empresa and p.holder_client_id=v_client
    order by l.created_at desc limit 30) x),'[]'::jsonb),
  'sessions',coalesce((select jsonb_agg(jsonb_build_object('requestId',u.request_id,'scheduledAt',u.scheduled_at,
    'cancelable',u.scheduled_at>=now()+interval '24 hours') order by u.scheduled_at)
   from private.eva_clinic_session_uses u join private.eva_clinic_session_packages p on p.id=u.package_id
   where u.empresa_id=v_empresa and u.status='CONSUMED' and u.scheduled_at>now()
     and (u.beneficiary_client_id=v_client or p.holder_client_id=v_client)),'[]'::jsonb),
  'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_session_package_context(text) from public,anon,service_role;
grant execute on function public.eva_clinic_session_package_context(text) to authenticated;

-- Reembolso em dinheiro: só crédito comprado e livre (nunca agendado, não vencido), pelo preço congelado.
-- Tira do saldo e abre a pendência de estorno; o dinheiro volta pela equipe, como na consulta paga.
create function public.eva_clinic_session_package_refund(p_package_id uuid,p_quantity integer,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); k private.eva_clinic_session_packages; c public.eva_finance_contracts; prior public.eva_commands; scope jsonb;
 payload jsonb; result jsonb; v_cents bigint; v_ledger uuid:=gen_random_uuid(); command_id uuid:=gen_random_uuid();
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 select * into k from private.eva_clinic_session_packages where id=p_package_id for update;
 if k.id is null or k.empresa_id is distinct from (scope->>'empresaId')::uuid or k.holder_client_id is distinct from (scope->>'clientId')::uuid then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 if p_quantity is null or p_quantity<=0 or coalesce(p_idempotency_key,'') !~ '^[A-Za-z0-9_-]{16,100}$' then
  raise exception 'patient_session_package_invalid' using errcode='22023'; end if;
 c:=private.eva_patient_contract_holder(k.contract_id);
 if not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 payload:=jsonb_build_object('packageId',k.id,'quantity',p_quantity);
 select * into prior from public.eva_commands where empresa_id=k.empresa_id and command_type='patient.clinic.session_package.refund' and idempotency_key=p_idempotency_key;
 if prior.id is not null then
  if prior.payload is distinct from payload or prior.actor_user_id is distinct from uid then
   raise exception 'patient_session_package_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('replayed',true);
 end if;
 if private.eva_clinic_session_refundable(k)<p_quantity then
  raise exception 'patient_session_package_refund_unavailable' using errcode='42501'; end if;
 v_cents:=p_quantity*k.unit_cents;
 result:=jsonb_build_object('refunded',true,'packageId',k.id,'quantity',p_quantity,'refundCents',v_cents,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(command_id,k.empresa_id,k.product_id,'patient.clinic.session_package.refund','finance.contract',k.contract_id,p_idempotency_key,payload,
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into private.eva_clinic_session_ledger(id,empresa_id,package_id,kind,delta,refund_cents,actor_user_id)
 values(v_ledger,k.empresa_id,k.id,'REFUND',-p_quantity,v_cents,uid);
 -- Por linha do extrato: dois reembolsos do mesmo pacote são duas pendências.
 insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
 values(k.empresa_id,k.product_id,'patient.clinic.session_ledger',v_ledger,'clinic_session_refund_required','ERROR',
  jsonb_build_object('packageId',k.id,'contractId',k.contract_id,'installmentId',k.installment_id,'quantity',p_quantity,
   'unitCents',k.unit_cents,'amountCents',v_cents,'reason','unscheduled_credit_refund'));
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.session_package.refund_requested','FINANCE_CONTROL',
  jsonb_build_object('packageId',k.id,'quantity',p_quantity,'refundCents',v_cents),command_id,uid);
 return result;
end; $$;
revoke all on function public.eva_clinic_session_package_refund(uuid,integer,text) from public,anon,service_role;
grant execute on function public.eva_clinic_session_package_refund(uuid,integer,text) to authenticated;

-- Cancelar com 24 h de antecedência: o crédito volta na hora, nunca dinheiro. Tirar a sessão da
-- agenda da clínica fica como pendência da equipe. Vale para quem marcou e para o titular. Repetir
-- a chamada devolve o mesmo resultado, sem segundo crédito.
create function public.eva_clinic_session_cancel(p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); r public.eva_clinic_appointment_requests; u private.eva_clinic_session_uses;
 k private.eva_clinic_session_packages; scope jsonb;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 select * into r from public.eva_clinic_appointment_requests where id=p_request_id for update;
 if r.id is null or r.empresa_id is distinct from (scope->>'empresaId')::uuid then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 select * into u from private.eva_clinic_session_uses where request_id=r.id for update;
 if u.request_id is null then raise exception 'patient_session_not_cancelable' using errcode='42501'; end if;
 select * into strict k from private.eva_clinic_session_packages where id=u.package_id for update;
 if r.created_by is distinct from uid and k.holder_client_id is distinct from (scope->>'clientId')::uuid then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 if not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_session_package_access_denied' using errcode='42501'; end if;
 if u.status='RESTORED' then
  return jsonb_build_object('cancelled',true,'creditRestored',true,'refundCents',0,'externalEffects',false,'replayed',true); end if;
 if u.status<>'CONSUMED' then raise exception 'patient_session_not_cancelable' using errcode='42501'; end if;
 if u.scheduled_at<now()+interval '24 hours' then
  raise exception 'patient_session_cancel_too_late' using errcode='42501'; end if;
 -- Crédito de volta na hora: a regra do dono não depende da agenda da clínica. O índice único do
 -- extrato (request_id, kind) garante um RESTORE só por pedido.
 update private.eva_clinic_session_uses set status='RESTORED',updated_at=now() where request_id=r.id;
 insert into private.eva_clinic_session_ledger(empresa_id,package_id,request_id,kind,delta,actor_user_id)
 values(k.empresa_id,k.id,r.id,'RESTORE',1,uid);
 -- Libera as chaves: o mesmo horário pode ser pedido de novo em outro pedido.
 update public.eva_clinic_appointment_requests set status='CANCELLED',logical_key=logical_key||':cancelled:'||id::text,
  idempotency_key=idempotency_key||':cancelled:'||id::text,updated_at=now() where id=r.id;
 update public.appointments set status='cancelled' where id=r.appointment_id;
 -- A LSX não cancela consulta agendada por API: a equipe tira da agenda da clínica e baixa a
 -- pendência em eva_clinic_session_reconcile (LSX_CANCELLED). Só operacional: o saldo já voltou.
 insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
 values(k.empresa_id,k.product_id,'patient.clinic.session_use',r.id,'clinic_session_lsx_cancel_required','ERROR',
  jsonb_build_object('requestId',r.id,'packageId',k.id,'providerReference',r.provider_reference,'scheduledAt',u.scheduled_at))
 on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
 values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.session_package.cancelled','FINANCE_CONTROL',
  jsonb_build_object('packageId',k.id,'requestId',r.id),uid);
 return jsonb_build_object('cancelled',true,'creditRestored',true,'refundCents',0,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_session_cancel(uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_session_cancel(uuid) to authenticated;

-- Conciliação da equipe: LSX_CANCELLED baixa a pendência de tirar da agenda (o crédito já voltou
-- no cancelamento); CONFIRMED ou REJECTED fecha o resultado incerto (o gatilho do pedido gasta ou
-- solta o crédito).
create function public.eva_clinic_session_reconcile(p_request_id uuid,p_outcome text,p_provider_reference text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); r public.eva_clinic_appointment_requests; u private.eva_clinic_session_uses;
 k private.eva_clinic_session_packages; v_ref text:=nullif(btrim(coalesce(p_provider_reference,'')),'');
begin
 select * into r from public.eva_clinic_appointment_requests where id=p_request_id for update;
 if r.id is null or not coalesce(private.eva_has_capability(r.empresa_id,'finance.management.manage',uid),false) then
  raise exception 'clinic_session_reconcile_denied' using errcode='42501'; end if;
 select * into u from private.eva_clinic_session_uses where request_id=r.id for update;
 if u.request_id is null then raise exception 'clinic_session_reconcile_invalid' using errcode='22023'; end if;
 select * into strict k from private.eva_clinic_session_packages where id=u.package_id for update;
 if p_outcome='LSX_CANCELLED' then
  if u.status<>'RESTORED' or r.status<>'CANCELLED' then
   raise exception 'clinic_session_reconcile_invalid' using errcode='22023'; end if;
  update public.eva_data_quality_issues set status='RESOLVED',resolved_at=now()
   where empresa_id=k.empresa_id and entity_type='patient.clinic.session_use' and entity_id=r.id
     and issue_code='clinic_session_lsx_cancel_required' and status in ('OPEN','ACKNOWLEDGED');
  if not found then
   return jsonb_build_object('reconciled',true,'outcome',p_outcome,'externalEffects',false,'replayed',true); end if;
 elsif p_outcome in ('CONFIRMED','REJECTED') then
  if u.status<>'HELD' or r.status not in ('UNKNOWN','COMMIT_PENDING') or (p_outcome='CONFIRMED' and coalesce(v_ref,r.provider_reference) is null) then
   raise exception 'clinic_session_reconcile_invalid' using errcode='22023'; end if;
  update public.eva_clinic_appointment_requests set status=p_outcome,provider_reference=coalesce(v_ref,provider_reference),updated_at=now()
   where id=r.id;
  update public.eva_data_quality_issues set status='RESOLVED',resolved_at=now()
   where empresa_id=k.empresa_id and entity_type='patient.clinic.session_use' and entity_id=r.id
     and issue_code='clinic_session_reconcile_required' and status in ('OPEN','ACKNOWLEDGED');
 else
  raise exception 'clinic_session_reconcile_invalid' using errcode='22023';
 end if;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
 values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.session_package.reconciled','FINANCE_CONTROL',
  jsonb_build_object('packageId',k.id,'requestId',r.id,'outcome',p_outcome),uid);
 return jsonb_build_object('reconciled',true,'outcome',p_outcome,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_session_reconcile(uuid,text,text) from public,anon,service_role;
grant execute on function public.eva_clinic_session_reconcile(uuid,text,text) to authenticated;

-- ── Consulta paga: pedido coberto por crédito não cobra ─────────────────────────────────────
create function private.eva_clinic_session_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'clinic_session_patch_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'clinic_session_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_session_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- Coberto por crédito: o portal e o WhatsApp veem como pago, sem valor a cobrar.
select private.eva_clinic_session_patch('public.eva_clinic_paid_consultation_context(uuid)',
 $old$ select * into q from private.eva_clinic_consultation_quotes where request_id=r.id;$old$,
 $new$ select * into q from private.eva_clinic_consultation_quotes where request_id=r.id;
 if q.request_id is not null and exists(select 1 from private.eva_clinic_session_uses u
   where u.request_id=r.id and u.status in ('SELECTED','HELD','CONSUMED')) then
  return jsonb_build_object('enabled',true,'quoted',true,'credit',true,'specialtyName',q.specialty_name,'priceRule','PSICOLOGIA_NUTRICAO',
   'label','Sessão do seu pacote','subscriber',false,'amountCents',0,'payable',false,'reason',null,'requestStatus',r.status,
   'consultation',jsonb_build_object('consultationId',r.id,'status','PAID','amountCents',0,'paymentUrl',null),'externalEffects',false);
 end if;$new$);
select private.eva_clinic_session_patch('public.eva_clinic_paid_consultation_request(uuid,bigint,text)',
 $old$  raise exception 'patient_consultation_free' using errcode='42501'; end if;$old$,
 $new$  raise exception 'patient_consultation_free' using errcode='42501'; end if;
 if exists(select 1 from private.eva_clinic_session_uses u where u.request_id=r.id and u.status in ('SELECTED','HELD','CONSUMED')) then
  raise exception 'patient_consultation_free' using errcode='42501'; end if;$new$);

-- Histórico do portal: sessão cancelada aparece como não realizada, nunca como pendente.
select private.eva_clinic_session_patch('private.eva_patient_consultation_history_core(uuid,uuid,uuid,integer)',
 $old$when 'REJECTED' then 'REJECTED' else 'PENDING' end$old$,
 $new$when 'REJECTED' then 'REJECTED' when 'CANCELLED' then 'REJECTED' else 'PENDING' end$new$);

drop function private.eva_clinic_session_patch(regprocedure,text,text);

notify pgrst,'reload schema';
commit;
