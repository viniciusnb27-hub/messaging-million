-- Frente 45-2: "Uso da clínica" no mês e flags de venda na tela /clinica do dono.
-- Só leitura, só contagens (sem CPF, telefone, nome ou id de paciente).
begin;

-- SECURITY DEFINER (justificativa): as tabelas de degustação e de recibos de consulta ficam
-- em private, sem acesso da API; a função confere antes, na própria empresa, que quem chama é
-- a Diretoria ou tem org.manage, e devolve apenas totais. search_path vazio. GRANT só para authenticated.
create function public.eva_clinic_uso_mes(p_empresa uuid, p_mes date default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_user uuid:=auth.uid();
  v_ini timestamptz;
  v_fim timestamptz;
  v_done integer; v_canceled integer; v_lives integer; v_active_lives integer;
  v_free_granted integer; v_free_used integer;
begin
  if v_user is null or p_empresa is null
    or not (coalesce(private.eva_is_diretoria(p_empresa,v_user),false)
            or coalesce(private.eva_has_capability(p_empresa,'org.manage',v_user),false)) then
    raise exception 'Só a Diretoria ou a administração pode ver o uso da clínica.' using errcode='42501';
  end if;
  v_ini:=(date_trunc('month',coalesce(p_mes,(now() at time zone 'America/Sao_Paulo')::date))::timestamp)
    at time zone 'America/Sao_Paulo';
  v_fim:=((date_trunc('month',coalesce(p_mes,(now() at time zone 'America/Sao_Paulo')::date))+interval '1 month')::timestamp)
    at time zone 'America/Sao_Paulo';

  select count(*) filter (where status='FINISHED' and ended_at>=v_ini and ended_at<v_fim),
         count(*) filter (where status='CANCELED' and observed_at>=v_ini and observed_at<v_fim),
         count(distinct client_id) filter (where status='FINISHED' and ended_at>=v_ini and ended_at<v_fim)
    into v_done,v_canceled,v_lives
    from private.eva_clinic_consultation_terminal_receipts where empresa_id=p_empresa;

  select count(distinct client_id) into v_active_lives
    from public.eva_clinic_entitlements
    where empresa_id=p_empresa and status='ACTIVE' and (valid_until is null or valid_until>now());

  select coalesce(sum(consultations_granted),0), coalesce(sum(least(consultations_used,consultations_granted)),0)
    into v_free_granted,v_free_used
    from private.eva_clinic_degustacoes
    where empresa_id=p_empresa and created_at>=v_ini and created_at<v_fim and status<>'CANCELADA';

  return jsonb_build_object(
    'monthStart',v_ini,
    'consultationsDone',v_done,
    'consultationsCanceled',v_canceled+(select count(*) from private.eva_clinic_degustacoes
      where empresa_id=p_empresa and status='CANCELADA' and updated_at>=v_ini and updated_at<v_fim),
    'livesWithConsultation',v_lives,
    'activeLives',v_active_lives,
    'freeGranted',v_free_granted,
    'freeUsed',v_free_used,
    'freeUnused',greatest(v_free_granted-v_free_used,0),
    'flags',jsonb_build_object(
      'clinicTrial',private.eva_patient_plan_flag(p_empresa,'eva.clinic_trial'),
      'clinicTrialSignup',private.eva_patient_plan_flag(p_empresa,'eva.clinic_trial_signup')),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_uso_mes(uuid,date) from public,anon,service_role;
grant execute on function public.eva_clinic_uso_mes(uuid,date) to authenticated;

commit;
