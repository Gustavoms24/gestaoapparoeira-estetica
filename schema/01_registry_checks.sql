-- Execute inside a transaction and rollback. Uses an existing approved account without modifying real data.
select set_config('request.jwt.claim.sub',(select user_id::text from aroeira_private.allowed_accounts limit 1),true);
select set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('request.jwt.claim.sub'),'role','authenticated','is_anonymous',false)::text,true);
do $$declare c uuid;v uuid;s uuid;actor uuid:=auth.uid(); o text:='registry-test-'||gen_random_uuid()::text;begin
 if actor is null then raise exception 'No approved test account';end if;
 insert into public.customers(owner_id,name) values(actor,'Teste reversível') returning id into c;
 insert into public.registered_vehicles(owner_id,customer_id,plate,model) values(actor,c,'ZZZ-9Z99','Teste') returning id into v;
 insert into public.service_catalog(owner_id,name,default_cents) values(actor,'Teste',12345) returning id into s;
 begin insert into public.registered_vehicles(owner_id,customer_id,plate,model) values(actor,c,'ZZZ9Z99','Teste');raise exception 'duplicate plate accepted';exception when unique_violation then null;end;
 begin insert into public.registered_vehicles(owner_id,customer_id,plate,model) values(actor,gen_random_uuid(),'ZZZ9Z98','Teste');raise exception 'invalid customer accepted';exception when foreign_key_violation then null;end;
 begin insert into public.service_catalog(owner_id,name,default_cents) values(actor,'Teste',-1);raise exception 'negative catalog price accepted';exception when check_violation then null;end;
 perform public.aroeira_smart_order_command(o,'create',null,'{"model":"Teste","plate":"ZZZ-9Z99","client":"Teste reversível","items":[{"name":"Teste","cents":12345}]}'::jsonb,null,null,null,null,false,'[null]');
 update public.service_orders set customer_id=c,vehicle_id=v where owner_id=actor and id=o;
 insert into public.order_service_catalog_links(owner_id,order_id,line_position,service_id) values(actor,o,0,s);
 update public.service_catalog set default_cents=99999 where owner_id=actor and id=s;
 if (select (payload->>'cents')::bigint from public.service_orders where owner_id=actor and id=o)<>12345 then raise exception 'historical total changed';end if;
 perform set_config('aroeira.test_customer',c::text,true);perform set_config('aroeira.test_vehicle',v::text,true);perform set_config('aroeira.test_service',s::text,true);perform set_config('aroeira.test_order',o,true);
end$$;
set local role authenticated;
do $$declare t text;begin
 if not public.aroeira_account_allowed() then raise exception 'approved account rejected';end if;
 if not exists(select 1 from public.customers where id=current_setting('aroeira.test_customer')::uuid) or not exists(select 1 from public.registered_vehicles where id=current_setting('aroeira.test_vehicle')::uuid) or not exists(select 1 from public.service_catalog where id=current_setting('aroeira.test_service')::uuid) or not exists(select 1 from public.order_service_catalog_links where order_id=current_setting('aroeira.test_order')) then raise exception 'owner reads failed';end if;
 foreach t in array array['customers','registered_vehicles','service_catalog','order_service_catalog_links'] loop
  if has_table_privilege('anon','public.'||t,'SELECT') or has_table_privilege('authenticated','public.'||t,'INSERT,UPDATE,DELETE') then raise exception 'unsafe grant: %',t;end if;
 end loop;
end$$;
reset role;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000099',true);
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000099","role":"authenticated","is_anonymous":false}',true);
set local role authenticated;
do $$begin
 if public.aroeira_account_allowed() then raise exception 'unapproved account accepted';end if;
 if exists(select 1 from public.customers where id=current_setting('aroeira.test_customer')::uuid) or exists(select 1 from public.registered_vehicles where id=current_setting('aroeira.test_vehicle')::uuid) or exists(select 1 from public.service_catalog where id=current_setting('aroeira.test_service')::uuid) or exists(select 1 from public.order_service_catalog_links where order_id=current_setting('aroeira.test_order')) then raise exception 'cross owner read';end if;
end$$;
reset role;
select 'registry checks passed' as result;
