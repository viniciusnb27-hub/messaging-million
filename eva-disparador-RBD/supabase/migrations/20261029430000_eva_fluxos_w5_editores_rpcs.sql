-- Fluxos W5 (editores dos nós): RPCs de LEITURA e ESCRITA que faltavam para o editor do fluxo
-- SISTEMA gravar na configuração real: horas do follow-up, dias da régua de cobrança e
-- textos de cobrança. Nada liga: efeito externo continua atrás do portão, das flags e da
-- janela 8h-20h. Mesma checagem do dono que eva_followup_settings_set já usa.
-- SECURITY DEFINER (justificativa): as tabelas private.* não têm acesso pela API; cada função
-- confere o dono (eva_patient_principal_assert), tem search_path vazio e execute só para
-- authenticated (revoke de public, anon e service_role).
begin;

create function public.eva_followup_steps_get(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s private.eva_followup_settings;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  select * into s from private.eva_followup_settings where empresa_id = p_empresa;
  if not found then
    return jsonb_build_object('leadStepsMinutes', jsonb_build_array(60,1440,4320),
      'proposalStepsMinutes', jsonb_build_array(1440,4320), 'configured', false);
  end if;
  return jsonb_build_object('leadStepsMinutes', to_jsonb(s.lead_steps_minutes),
    'proposalStepsMinutes', to_jsonb(s.proposal_steps_minutes), 'configured', true);
end $$;

-- Horas do follow-up em minutos: de 1 a 5 passos, mínimo de 60 minutos cada. Nulo = não muda.
create function public.eva_followup_steps_set(
  p_empresa uuid, p_lead_minutes integer[] default null, p_proposal_minutes integer[] default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if (p_lead_minutes is not null and (cardinality(p_lead_minutes) not between 1 and 5
        or exists (select 1 from unnest(p_lead_minutes) m where m < 60 or m > 10080)))
     or (p_proposal_minutes is not null and (cardinality(p_proposal_minutes) not between 1 and 5
        or exists (select 1 from unnest(p_proposal_minutes) m where m < 60 or m > 10080))) then
    raise exception 'followup_steps_invalid' using errcode = '22023';
  end if;
  insert into private.eva_followup_settings (empresa_id) values (p_empresa) on conflict do nothing;
  update private.eva_followup_settings
     set lead_steps_minutes = coalesce(p_lead_minutes, lead_steps_minutes),
         proposal_steps_minutes = coalesce(p_proposal_minutes, proposal_steps_minutes),
         updated_at = now()
   where empresa_id = p_empresa;
  return jsonb_build_object('ok', true, 'externalEffects', false);
end $$;

create function public.eva_followup_template_get(p_empresa uuid, p_kind text, p_step integer)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  return coalesce((
    select jsonb_build_object('body', t.body, 'custom', t.empresa_id is not null)
    from private.eva_followup_templates t
    where t.touch_kind = p_kind and t.step_no = p_step
      and (t.empresa_id = p_empresa or t.empresa_id is null)
    order by (t.empresa_id is null) limit 1), jsonb_build_object('body', null, 'custom', false));
end $$;

create function public.eva_billing_dunning_rules_get(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s private.eva_billing_dunning_settings;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  s := private.eva_billing_settings_for(p_empresa);
  return jsonb_build_object('suspendAfterDays', s.suspend_after_days, 'warnDaysBefore', s.warn_days_before);
end $$;

create function public.eva_billing_dunning_rules_set(
  p_empresa uuid, p_suspend_after_days integer default null, p_warn_days_before integer default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if (p_suspend_after_days is not null and p_suspend_after_days not between 1 and 60)
     or (p_warn_days_before is not null and p_warn_days_before not between 0 and 10) then
    raise exception 'dunning_rules_invalid' using errcode = '22023';
  end if;
  insert into private.eva_billing_dunning_settings (empresa_id) values (p_empresa) on conflict do nothing;
  update private.eva_billing_dunning_settings
     set suspend_after_days = coalesce(p_suspend_after_days, suspend_after_days),
         warn_days_before = coalesce(p_warn_days_before, warn_days_before),
         updated_at = now()
   where empresa_id = p_empresa;
  return jsonb_build_object('ok', true, 'externalEffects', false);
end $$;

create function public.eva_billing_template_get(p_empresa uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  return coalesce((
    select jsonb_build_object('body', t.body, 'custom', t.empresa_id is not null)
    from private.eva_billing_message_templates t
    where t.template_key = p_key and (t.empresa_id = p_empresa or t.empresa_id is null)
    order by (t.empresa_id is null) limit 1), jsonb_build_object('body', null, 'custom', false));
end $$;

create function public.eva_billing_template_upsert(p_empresa uuid, p_key text, p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if p_body is null or char_length(btrim(p_body)) not between 10 and 1000 then
    raise exception 'billing_template_invalid' using errcode = '22023';
  end if;
  insert into private.eva_billing_message_templates (empresa_id, template_key, body)
  values (p_empresa, p_key, btrim(p_body))
  on conflict (empresa_id, template_key) do update set body = excluded.body, updated_at = now();
  return jsonb_build_object('ok', true, 'externalEffects', false);
end $$;

revoke all on function public.eva_followup_steps_get(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_followup_steps_get(uuid) to authenticated;
revoke all on function public.eva_followup_steps_set(uuid, integer[], integer[]) from public, anon, authenticated, service_role;
grant execute on function public.eva_followup_steps_set(uuid, integer[], integer[]) to authenticated;
revoke all on function public.eva_followup_template_get(uuid, text, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_followup_template_get(uuid, text, integer) to authenticated;
revoke all on function public.eva_billing_dunning_rules_get(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_billing_dunning_rules_get(uuid) to authenticated;
revoke all on function public.eva_billing_dunning_rules_set(uuid, integer, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_billing_dunning_rules_set(uuid, integer, integer) to authenticated;
revoke all on function public.eva_billing_template_get(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_billing_template_get(uuid, text) to authenticated;
revoke all on function public.eva_billing_template_upsert(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_billing_template_upsert(uuid, text, text) to authenticated;

commit;
