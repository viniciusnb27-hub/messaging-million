-- eva_clevel_self_confirm_20261023: o C-Level que pede também confirma.
--
-- Decisão do dono (22/10/2026, autorizada por ele nesta sessão): nestas três ações o
-- C-Level que fez o pedido confirma o próprio pedido numa tela de confirmação, sem
-- precisar de um SEGUNDO C-Level. Quem não é C-Level continua precisando de um C-Level
-- (as checagens de C-Level, capacidade, empresa e status não mudam). A confirmação
-- continua sendo um passo separado, com motivo, e o registro continua o mesmo: quem
-- confirmou, quando e por quê (approved_by/approved_at + eva_commands + eva_event_ledger;
-- reviewed_by/reviewed_at/review_reason + eva_finance_audit; validated_by/validated_at/
-- validation_reason + eva_commands + eva_finance_audit).
--
--  1. Compra de chips Salvy — public.eva_salvy_provision_batch_approve
--     (sai 'Independent C-Level approval required') e a check
--     approved_by <> requested_by de private.eva_salvy_provisioning_batches. Com o dono
--     único, o pipeline de chips (que pede como dono) nunca conseguia ser aprovado.
--  2. Aprovação financeira (recebimento, despesa, fechamento de franquia) —
--     public.eva_finance_review_financial_approval (sai 'Requester cannot approve own request').
--  3. Fechamento semanal de vendas — public.eva_finance_weekly_close_validate
--     (sai 'A different C-Level reviewer must validate the close').
--
-- Ficam iguais: semântica financeira governada (eva_command_approve), revisão de mudança
-- do Notion, revisão de conteúdo da Academy, franquia que não aprova o próprio
-- fechamento como beneficiária, C-Level que não se vincula como paciente.
--
-- Como: cada função é recriada a partir da definição que está no banco
-- (pg_get_functiondef), trocando só o trecho da trava; grants e dono não mudam. Se o
-- trecho não for encontrado (banco divergente), a migration para com erro.
-- Não lê nem grava dados, não toca Edge Functions, segredos nem provedores.

begin;

create or replace function pg_temp.eva_replace_snippet(p_function regprocedure, p_snippet text, p_replacement text)
returns void
language plpgsql
as $$
declare
  v_def text := pg_get_functiondef(p_function);
begin
  if position(p_snippet in v_def) = 0 then
    raise exception 'eva_clevel_self_confirm: trecho não encontrado em %', p_function
      using errcode = '55000';
  end if;
  execute replace(v_def, p_snippet, p_replacement);
end;
$$;

-- 1. Compra de chips Salvy.
select pg_temp.eva_replace_snippet(
  'public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure,
  $s$  if v_batch.requested_by = v_user then
    raise exception 'Independent C-Level approval required' using errcode = '42501';
  end if;
$s$,
  $s$  -- eva_clevel_self_confirm_20261023: o C-Level que pediu pode confirmar (fica no log).
$s$);

do $$
declare
  v_name text;
begin
  for v_name in
    select con.conname
    from pg_constraint con
    where con.conrelid = 'private.eva_salvy_provisioning_batches'::regclass
      and con.contype = 'c'
      and pg_get_constraintdef(con.oid) ilike '%approved_by <> requested_by%'
  loop
    execute format('alter table private.eva_salvy_provisioning_batches drop constraint %I', v_name);
  end loop;
end;
$$;

-- 2. Aprovação financeira.
select pg_temp.eva_replace_snippet(
  'public.eva_finance_review_financial_approval(uuid,text,text)'::regprocedure,
  -- Sem a quebra de linha final: em produção esta função está gravada com CRLF.
  $s$  if v_request.requested_by=v_actor then raise exception 'Requester cannot approve own request' using errcode='42501'; end if;$s$,
  $s$  -- eva_clevel_self_confirm_20261023: o C-Level que pediu pode confirmar (fica no log).$s$);

-- 3. Fechamento semanal.
select pg_temp.eva_replace_snippet(
  'public.eva_finance_weekly_close_validate(uuid,uuid,date,text)'::regprocedure,
  $s$  if v_close.submitted_by=v_user then raise exception 'A different C-Level reviewer must validate the close' using errcode='42501'; end if;
$s$,
  $s$  -- eva_clevel_self_confirm_20261023: o C-Level que enviou pode confirmar (fica no log).
$s$);

commit;
