-- eva_vendedor_nova_venda_20261029 (Trem 50, F50-N): o vendedor (e o supervisor) cria uma venda nova
-- direto na tela dele. O lead nasce no funil "Comercial MobiMedical", etapa "Em contato" (achada
-- pela chave EM_CONTATO, nunca pelo nome), atribuído a quem criou. O gatilho que já existe
-- (private.eva_revenda_stamp_self_created_lead, 20261019130200) carimba o lead como "lead próprio"
-- da fila da franquia; nada de caminho paralelo para a comissão: o vendedor da proposta continua
-- sendo crm_leads.assigned_seller_id (eva_seller_proposal_save).
--
-- O que é novo:
--   1. Flag eva.vendedor_nova_venda (desligada).
--   2. public.eva_vendedor_venda_checar: antes de criar, diz se o número está bloqueado (SAIR,
--      supressão, lista negra), se o cliente já existe (mesmo telefone, CPF ou CNPJ na empresa) e
--      se o número já escreveu para a empresa no WhatsApp. Cliente de outro vendedor ou da EVA
--      NUNCA revela o dono: só "outro".
--   3. public.eva_vendedor_venda_criar: SECURITY INVOKER. Chama a checagem e insere o lead sob a RLS
--      de quem chama (a mesma política "Sellers insert own CRM leads" do cadastro de lead de hoje:
--      papel de vendedor, lead atribuído a si e acesso ao funil).
--
-- Não toca provedor, WhatsApp, fila, financeiro, segredo nem Edge Function. A regra de envio do
-- WhatsApp transacional (cliente que nunca escreveu não recebe) NÃO muda.
begin;

-- dono: a Diretoria liga eva.vendedor_nova_venda por empresa depois de validar com a Juliana.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.vendedor_nova_venda', false,
  jsonb_build_object('description', 'Botão Nova venda para o vendedor e o supervisor criarem o próprio lead.',
    'release', 'eva_vendedor_nova_venda_20261029'))
on conflict (flag_key) do nothing;

-- SECURITY DEFINER (justificativa): precisa enxergar leads, documentos e supressões que a RLS de
-- quem pergunta esconde, para detectar duplicado e número bloqueado sem revelar de quem é o lead.
-- Só devolve estado, o id do PRÓPRIO lead de quem chama e ids de funil; search_path vazio; confere
-- empresa e a flag no corpo; não escreve nada; EXECUTE só para authenticated.
create or replace function public.eva_vendedor_venda_checar(
  p_empresa_id uuid, p_telefone text, p_cpf text default null, p_cnpj text default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_uid uuid:=auth.uid();
  v_phone text; v_digits text; v_variants text[]; v_hash text; v_hash_opt text;
  v_cpf text:=nullif(regexp_replace(coalesce(p_cpf,''),'[^0-9]','','g'),'');
  v_cnpj text:=nullif(btrim(coalesce(p_cnpj,'')),'');
  v_match jsonb; v_lead uuid; v_owner uuid; v_pipeline uuid; v_stage uuid; v_written boolean;
begin
  if v_uid is null or p_empresa_id is null or not coalesce(private.crm_has_empresa_access(p_empresa_id),false) then
    raise exception 'Você não tem acesso a esta empresa.' using errcode='42501';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.vendedor_nova_venda') then
    raise exception 'Nova venda ainda não está ligada nesta empresa.' using errcode='0A000', hint='vendedor_nova_venda_desligado';
  end if;
  v_phone:=private.eva_phone_br_canonical(p_telefone);
  if v_phone is null then
    return jsonb_build_object('status','telefone_invalido');
  end if;
  v_digits:=v_phone;
  v_variants:=private.eva_whatsapp_destination_variants(v_digits);
  v_hash:=private.eva_whatsapp_destination_hash(v_digits);
  v_hash_opt:=encode(extensions.digest(private.eva_br_mobile_ninth_digit(v_digits),'sha256'),'hex');

  -- Número que pediu para sair (SAIR / supressão / preferência / lista negra): não cria.
  if exists (select 1 from public.crm_contact_suppressions s
      where s.empresa_id=p_empresa_id and s.active and s.channel in ('all','whatsapp')
        and (s.destination_hash in (v_hash,v_hash_opt)
          or s.lead_id in (select i.lead_id from public.crm_lead_identities i
              where i.empresa_id=p_empresa_id and i.kind in ('phone','phone_br')
                and i.canonical_value=any(coalesce(v_variants,array[]::text[])||array[v_phone]))))
     or exists (select 1 from public.crm_contact_preferences pr
       join public.crm_lead_identities i on i.lead_id=pr.lead_id and i.empresa_id=pr.empresa_id
       where pr.empresa_id=p_empresa_id and pr.channel='whatsapp' and pr.preference='opted_out'
         and i.kind in ('phone','phone_br') and i.canonical_value=any(coalesce(v_variants,array[]::text[])||array[v_phone]))
     or exists (select 1 from public.blacklist b
       where b.phone=any(coalesce(v_variants,array[]::text[])||array[v_phone])
         and (b.user_id in (select m.user_id from public.crm_empresa_members m where m.empresa_id=p_empresa_id)
           or b.device_id in (select a.device_id from public.device_empresa_assignments a
               where a.empresa_id=p_empresa_id and a.released_at is null))) then
    return jsonb_build_object('status','bloqueado');
  end if;

  -- Cliente que já existe na empresa (telefone, CPF ou CNPJ). Nunca devolve o dono.
  v_match:=private.eva_customer_identity_resolve(p_empresa_id,v_phone,v_cpf,v_cnpj);
  v_lead:=nullif(v_match->>'leadId','')::uuid;
  if v_lead is not null then
    select l.assigned_seller_id into v_owner from public.crm_leads l
      where l.id=v_lead and l.empresa_id=p_empresa_id;
    if v_owner is not distinct from v_uid then
      return jsonb_build_object('status','meu','leadId',v_lead);
    end if;
    return jsonb_build_object('status','outro');
  end if;

  -- Funil Comercial MobiMedical (13 etapas), etapa Em contato: pela chave, não pelo nome.
  select s.pipeline_id, s.id into v_pipeline, v_stage
    from public.pipeline_stages s
    join public.pipelines p on p.id=s.pipeline_id and p.empresa_id=p_empresa_id and p.archived_at is null
   where s.funnel_key='EM_CONTATO' and s.archived_at is null
     and exists (select 1 from public.pipeline_stages d where d.pipeline_id=p.id and d.funnel_key='DEGUSTACAO_REALIZADA')
     and private.can_access_pipeline(v_uid,p.id)
   order by p.created_at, p.id limit 1;
  if v_stage is null then
    return jsonb_build_object('status','sem_funil');
  end if;

  v_written:=coalesce(private.eva_whatsapp_destination_validated_internal(p_empresa_id,v_phone),false);
  return jsonb_build_object('status','livre','telefone',v_phone,'pipelineId',v_pipeline,'stageId',v_stage,
    'whatsappValidado',v_written);
end; $$;
revoke all on function public.eva_vendedor_venda_checar(uuid,text,text,text) from public,anon,service_role;
grant execute on function public.eva_vendedor_venda_checar(uuid,text,text,text) to authenticated;

-- CPF/CNPJ informado na venda vira identidade do lead, no padrão do repo
-- (private.eva_customer_identity_attach -> private.eva_customer_documents), para a próxima
-- checagem achar o cliente pelo documento.
-- SECURITY DEFINER (justificativa): eva_customer_documents é só do service_role. Só grava para o
-- PRÓPRIO lead de quem chama (assigned_seller_id = auth.uid()), na empresa informada, com a flag
-- ligada; search_path vazio; EXECUTE só para authenticated (chamada por eva_vendedor_venda_criar,
-- que é INVOKER: o vendedor não tem USAGE no schema private, por isso a função fica em public).
create or replace function public.eva_vendedor_venda_documento(
  p_empresa_id uuid, p_lead_id uuid, p_cpf text, p_cnpj text)
returns void language plpgsql volatile security definer set search_path='' as $$
begin
  if auth.uid() is null or p_empresa_id is null or p_lead_id is null
     or not private.eva_patient_plan_flag(p_empresa_id,'eva.vendedor_nova_venda')
     or not exists (select 1 from public.crm_leads l where l.id=p_lead_id and l.empresa_id=p_empresa_id
                     and l.assigned_seller_id=auth.uid()) then
    raise exception 'Você não tem acesso a esta venda.' using errcode='42501';
  end if;
  if p_cpf is not null then
    perform private.eva_customer_identity_attach(p_empresa_id,p_lead_id,'cpf',p_cpf,'vendedor_nova_venda');
  end if;
  if p_cnpj is not null then
    perform private.eva_customer_identity_attach(p_empresa_id,p_lead_id,'cnpj',p_cnpj,'vendedor_nova_venda');
  end if;
end; $$;
revoke all on function public.eva_vendedor_venda_documento(uuid,uuid,text,text) from public,anon,service_role;
grant execute on function public.eva_vendedor_venda_documento(uuid,uuid,text,text) to authenticated;

create or replace function public.eva_vendedor_venda_criar(
  p_empresa_id uuid, p_nome text, p_telefone text, p_documento text default null,
  p_observacao text default null)
returns jsonb language plpgsql volatile security invoker set search_path='' as $$
declare
  v_uid uuid:=auth.uid();
  v_nome text:=btrim(coalesce(p_nome,''));
  v_doc text:=regexp_replace(upper(coalesce(p_documento,'')),'[^0-9A-Z]','','g');
  v_cpf text; v_cnpj text; v_chk jsonb; v_lead uuid;
begin
  if v_uid is null then
    raise exception 'Você precisa entrar para criar uma venda.' using errcode='42501';
  end if;
  if char_length(v_nome) not between 2 and 200 then
    raise exception 'Informe o nome do cliente.' using errcode='22023', hint='nome_invalido';
  end if;
  if v_doc<>'' and char_length(v_doc) not in (11,14) then
    raise exception 'CPF ou CNPJ inválido.' using errcode='22023', hint='documento_invalido';
  end if;
  v_cpf:=case when char_length(v_doc)=11 then v_doc end;
  v_cnpj:=case when char_length(v_doc)=14 then v_doc end;
  v_chk:=public.eva_vendedor_venda_checar(p_empresa_id,p_telefone,v_cpf,v_cnpj);
  if v_chk->>'status'<>'livre' then
    return v_chk;
  end if;
  -- Serializa a mesma venda (empresa + telefone canônico, e o documento quando houver) entre a
  -- checagem e o insert: duas criações ao mesmo tempo não geram dois leads. Depois da trava,
  -- confere de novo (vê o lead que a outra transação acabou de gravar).
  perform pg_advisory_xact_lock(hashtextextended(
    'eva_vendedor_venda:'||p_empresa_id::text||':'||(v_chk->>'telefone'),0));
  if coalesce(v_cpf,v_cnpj) is not null then
    perform pg_advisory_xact_lock(hashtextextended(
      'eva_vendedor_venda_doc:'||p_empresa_id::text||':'||coalesce(v_cpf,v_cnpj),0));
  end if;
  v_chk:=public.eva_vendedor_venda_checar(p_empresa_id,p_telefone,v_cpf,v_cnpj);
  if v_chk->>'status'<>'livre' then
    return v_chk;
  end if;
  insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,contact_number,notes,
      assigned_seller_id,position)
  values (p_empresa_id,(v_chk->>'pipelineId')::uuid,(v_chk->>'stageId')::uuid,v_nome,v_chk->>'telefone',
      left(coalesce(btrim(p_observacao),''),2000),v_uid,0)
  returning id into v_lead;
  if coalesce(v_cpf,v_cnpj) is not null then
    perform public.eva_vendedor_venda_documento(p_empresa_id,v_lead,v_cpf,v_cnpj);
  end if;
  return jsonb_build_object('status','criado','leadId',v_lead,
    'whatsappValidado',coalesce((v_chk->>'whatsappValidado')::boolean,false));
end; $$;
revoke all on function public.eva_vendedor_venda_criar(uuid,text,text,text,text) from public,anon,service_role;
grant execute on function public.eva_vendedor_venda_criar(uuid,text,text,text,text) to authenticated;

commit;
