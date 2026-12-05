-- Página pública de planos do portal do paciente (antes do login).
-- Lê só o catálogo vigente já aprovado (mesma regra de
-- private.eva_patient_plan_current_offer_id usada depois do login), sem
-- empresa, oferta, contrato, ID LSX nem dado de pessoa. Não cria nem altera nada.
--
-- SECURITY DEFINER: o catálogo fica em private.eva_patient_plan_offer_terms,
-- que nenhum papel lê direto. EXECUTE só para service_role: quem chama é o
-- servidor do portal (rota /api/patient-public/plans), nunca o navegador.
begin;

create function public.eva_patient_public_plan_catalog()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare cfg public.eva_clinic_product_config; n integer;
begin
 select count(*) into n from public.eva_clinic_product_config c
  join public.crm_empresas co on co.id=c.empresa_id and co.active
  join public.eva_products pr on pr.id=c.product_id and pr.code='MOBIMEDICAL' and pr.status='active'
  where c.provider_key='MOBIMEDICAL';
 -- Mesma regra do cadastro sem vínculo: um único tenant MobiMedical ativo.
 if n<>1 then return jsonb_build_object('plans','[]'::jsonb); end if;
 select c.* into cfg from public.eva_clinic_product_config c
  join public.crm_empresas co on co.id=c.empresa_id and co.active
  join public.eva_products pr on pr.id=c.product_id and pr.code='MOBIMEDICAL' and pr.status='active'
  where c.provider_key='MOBIMEDICAL';
 return jsonb_build_object('plans',coalesce((
  select jsonb_agg(jsonb_build_object('planCode',t.plan_code,'amountCents',t.amount_cents,
   'totalLives',t.total_lives,'dependentSlots',t.total_lives-1) order by t.plan_code like 'COMPANY_%',t.total_lives)
  from private.eva_patient_plan_offer_terms t
  where t.empresa_id=cfg.empresa_id and t.product_id=cfg.product_id
  and t.offer_id=private.eva_patient_plan_current_offer_id(t.empresa_id,t.product_id,t.plan_code)
  and private.eva_patient_plan_offer_approved(t.offer_id)),'[]'::jsonb));
end; $$;
revoke all on function public.eva_patient_public_plan_catalog() from public,anon,authenticated;
grant execute on function public.eva_patient_public_plan_catalog() to service_role;

commit;
