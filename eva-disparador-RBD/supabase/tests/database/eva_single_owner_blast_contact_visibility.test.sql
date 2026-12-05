begin;
create extension if not exists pgtap with schema extensions;
select plan(8);

set local session_replication_role = replica;
insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at) values
 ('d8080000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','owner-contacts@example.test','not-used',now(),'{}','{}',now(),now()),
 ('d8080000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','creator-contacts@example.test','not-used',now(),'{}','{}',now(),now()),
 ('d8080000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000000','authenticated','authenticated','seller-contacts@example.test','not-used',now(),'{}','{}',now(),now()),
 ('d8080000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000000','authenticated','authenticated','clevel-contacts@example.test','not-used',now(),'{}','{}',now(),now()) on conflict do nothing;
insert into public.profiles(id,name,email,active) values
 ('d8080000-0000-0000-0000-000000000001','Owner','owner-contacts@example.test',true),
 ('d8080000-0000-0000-0000-000000000002','Creator','creator-contacts@example.test',true),
 ('d8080000-0000-0000-0000-000000000003','Seller','seller-contacts@example.test',true),('d8080000-0000-0000-0000-000000000004','Other C-level','clevel-contacts@example.test',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('d8080000-0000-0000-0000-000000000001','c_level'),('d8080000-0000-0000-0000-000000000003','seller'),('d8080000-0000-0000-0000-000000000004','c_level') on conflict do nothing;
insert into public.crm_empresas(id,name,slug,active) values ('d8080000-0000-0000-0000-000000000010','Contact Active','contact-active',true),('d8080000-0000-0000-0000-000000000011','Contact Inactive','contact-inactive',false) on conflict(id) do update set active=excluded.active;
insert into private.eva_c_level_owner(singleton,user_id,active,appointed_by,appointment_reason) values(true,'d8080000-0000-0000-0000-000000000001',true,'d8080000-0000-0000-0000-000000000001','contact select fixture') on conflict(singleton) do update set user_id=excluded.user_id,active=true,revoked_at=null,revoked_by=null,revocation_reason=null;
insert into public.agents(id,user_id,name,status,empresa_id) values ('d8080000-0000-0000-0000-000000000020','d8080000-0000-0000-0000-000000000002','Contact agent','active','d8080000-0000-0000-0000-000000000010') on conflict do nothing;
insert into public.blast_campaigns(id,agent_id,user_id,name,status,total_contacts,interval_seconds,approval_status,send_window_start,send_window_end,send_weekdays,send_timezone,empresa_id) values
 ('d8080000-0000-0000-0000-000000000030','d8080000-0000-0000-0000-000000000020','d8080000-0000-0000-0000-000000000002','Seven contacts','pending',7,5,'approved',time '00:00',time '23:59:59',array[1,2,3,4,5,6,7]::smallint[],'UTC','d8080000-0000-0000-0000-000000000010') on conflict do nothing;
insert into public.blast_campaigns(id,agent_id,user_id,name,status,total_contacts,interval_seconds,approval_status,send_window_start,send_window_end,send_weekdays,send_timezone,empresa_id) values ('d8080000-0000-0000-0000-000000000031','d8080000-0000-0000-0000-000000000020','d8080000-0000-0000-0000-000000000002','Inactive contacts','pending',1,5,'approved',time '00:00',time '23:59:59',array[1]::smallint[],'UTC','d8080000-0000-0000-0000-000000000011') on conflict do nothing;
insert into public.blast_contacts(id,campaign_id,phone,status) select ('d8080000-0000-0000-0001-'||lpad(n::text,12,'0'))::uuid,'d8080000-0000-0000-0000-000000000030','5511998000'||lpad(n::text,3,'0'),'pending' from generate_series(1,7)n on conflict do nothing;
insert into public.blast_contacts(id,campaign_id,phone,status) values ('d8080000-0000-0000-0002-000000000001','d8080000-0000-0000-0000-000000000031','5511998000999','pending') on conflict do nothing;
set local session_replication_role = origin;

select set_config('request.jwt.claims','{"sub":"d8080000-0000-0000-0000-000000000001","role":"authenticated"}',true); set local role authenticated;
select is((select count(*) from public.blast_contacts where campaign_id='d8080000-0000-0000-0000-000000000030'),7::bigint,'owner reads seven contacts without creator identity');
with changed as (update public.blast_contacts set status='sent' where campaign_id='d8080000-0000-0000-0000-000000000030' returning 1)
select is((select count(*) from changed),0::bigint,'owner receives no contact mutation policy');
select is((select count(*) from public.blast_contacts where campaign_id='d8080000-0000-0000-0000-000000000031'),0::bigint,'owner cannot read inactive-unit contacts');
reset role;
select set_config('request.jwt.claims','{"sub":"d8080000-0000-0000-0000-000000000003","role":"authenticated"}',true); set local role authenticated;
select is((select count(*) from public.blast_contacts where campaign_id='d8080000-0000-0000-0000-000000000030'),0::bigint,'seller cannot read creator contacts'); reset role;
select set_config('request.jwt.claims','{"sub":"d8080000-0000-0000-0000-000000000004","role":"authenticated"}',true); set local role authenticated;
select is((select count(*) from public.blast_contacts where campaign_id='d8080000-0000-0000-0000-000000000030'),0::bigint,'non-owner C-Level cannot read creator contacts'); reset role;
select set_config('request.jwt.claims','{"role":"anon"}',true); set local role anon;
do $$ declare visible_count bigint; begin
  begin
    select count(*) into visible_count from public.blast_contacts where campaign_id='d8080000-0000-0000-0000-000000000030';
  exception when insufficient_privilege then visible_count:=0;
  end;
  perform set_config('eva.test_anon_contact_count',visible_count::text,true);
end $$;
reset role;
select is(current_setting('eva.test_anon_contact_count')::bigint,0::bigint,'anon cannot read contacts, with or without legacy table grants');
select ok(exists(select 1 from pg_policies where schemaname='public' and tablename='blast_contacts' and policyname='audited_single_owner_reads_active_unit_blast_contacts'),'owner select policy exists');
select ok(not exists(select 1 from pg_policies where schemaname='public' and tablename='blast_contacts' and policyname='audited_single_owner_reads_active_unit_blast_contacts' and cmd <> 'SELECT'),'owner policy is select-only');
select * from finish(); rollback;
