insert into public.crm_empresas values ('00000000-0000-0000-0000-000000000001');
insert into public.devices values ('00000000-0000-0000-0000-000000000002','connected',null);
insert into public.agents values ('00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000001','active');
insert into public.blast_campaigns values ('00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000003');
insert into public.blast_contacts values ('00000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000004','processing','00000000-0000-0000-0000-000000000007');
insert into public.device_empresa_assignments values ('00000000-0000-0000-0000-000000000008','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000001',null);
insert into public.agent_devices values ('00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000002','active',10);
update public.test_capacity set allowed=false;
do $$ declare r jsonb; begin
 r:=public.eva_reserve_authorized_whatsapp_device_dispatch('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000007','5511999999999','00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000002');
 if r->>'reason'<>'device_daily_capacity_exhausted' or (select n from public.test_destination_reservations)<>0 then raise exception 'capacity rollback failed: %',r; end if; end $$;
update public.test_capacity set allowed=true;
do $$ declare r jsonb; begin
 r:=public.eva_reserve_authorized_whatsapp_device_dispatch('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000007','5511999999999','00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000002');
 if r->>'allowed'<>'true' then raise exception 'first reserve failed: %',r; end if;
 r:=public.eva_reserve_authorized_whatsapp_device_dispatch('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000007','5511999999999','00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000002');
 if r->>'reason'<>'previous_delivery_reserved' then raise exception 'same attempt replay unsafe: %',r; end if;
 r:=public.eva_reserve_authorized_whatsapp_device_dispatch('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000007','5511999999999','00000000-0000-0000-0000-000000000011','00000000-0000-0000-0000-000000000002');
 if r->>'reason'<>'previous_delivery_reserved' then raise exception 'different attempt replay unsafe: %',r; end if;
 insert into public.device_daily_usage values ('00000000-0000-0000-0000-000000000002',current_date-1,1),('00000000-0000-0000-0000-000000000002',current_date,5);
 perform public.eva_finalize_authorized_whatsapp_device_dispatch('00000000-0000-0000-0000-000000000010','unknown');
 perform public.eva_finalize_authorized_whatsapp_device_dispatch('00000000-0000-0000-0000-000000000010','rejected');
 perform public.eva_finalize_authorized_whatsapp_device_dispatch('00000000-0000-0000-0000-000000000010','rejected');
 if (select sent_count from public.device_daily_usage where device_id='00000000-0000-0000-0000-000000000002' and day=current_date-1)<>0
    or (select sent_count from public.device_daily_usage where device_id='00000000-0000-0000-0000-000000000002' and day=current_date)<>5 then raise exception 'next-day reconciliation released wrong capacity day'; end if;
end $$;
