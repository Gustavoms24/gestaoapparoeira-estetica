-- Run with the candidate migration in one transaction, then roll back.
-- No auth session/user changes and no alteration of historical records.
select set_config('request.jwt.claim.sub',(select user_id::text from aroeira_private.allowed_accounts order by granted_at limit 1),true);
select set_config('aroeira.admin_test_session',(select id::text from auth.sessions where user_id=current_setting('request.jwt.claim.sub')::uuid order by created_at desc limit 1),true);
select set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('request.jwt.claim.sub'),'role','authenticated','session_id',current_setting('aroeira.admin_test_session'),'is_anonymous',false)::text,true);
-- Test-only PIN hash, stored solely inside the rolled-back transaction.
insert into aroeira_private.admin_pins(owner_id,pin_hash) values(current_setting('request.jwt.claim.sub')::uuid,extensions.crypt('728491',extensions.gen_salt('bf',12)));
set local role authenticated;
do $$declare g jsonb;t text;r jsonb;oid text:='admin-check-'||gen_random_uuid()::text;fields jsonb:='{"plate":"TST-7X83","model":"Teste administrativo","client":"Cliente teste","phone":"11999999999","items":[{"name":"Lavagem","cents":15000}]}';begin
 if not (public.aroeira_admin_status()->>'configured')::boolean then raise exception 'configuration not detected';end if;
 if public.aroeira_admin_pin_command('728492',true)->>'reason'<>'configured' then raise exception 'PIN replaced';end if;
 g:=public.aroeira_admin_pin_command('728491',false);
 if g->>'ok'<>'true' then raise exception 'unlock failed';end if;
 t:=g->>'token';perform set_config('aroeira.admin_test_token',t,true);
 if not (public.aroeira_admin_request(t,'status','{}')->>'ok')::boolean then raise exception 'valid token denied';end if;
 begin perform public.aroeira_catalog_command(null,null,'{"name":"Blocked","default_cents":100,"active":true}');raise exception 'operator edited prices';exception when insufficient_privilege then null;end;
 begin perform public.aroeira_company_command(null,'{"display_name":"Blocked"}');raise exception 'operator edited company';exception when insufficient_privilege then null;end;
 r:=public.aroeira_admin_request(t,'catalog_command','{"p_id":null,"p_revision":null,"p_fields":{"name":"Teste de segurança (rollback)","default_cents":100,"active":true}}');if r->>'id' is null then raise exception 'admin catalog failed';end if;
 r:=public.aroeira_smart_order_command(oid,'create',null,fields,null,null,null,null,false,'[null]');
 if not exists(select 1 from public.service_orders where id=oid) then raise exception 'operator cannot create order';end if;
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 if not exists(select 1 from public.service_orders where id=oid) then raise exception 'recent checkout unavailable';end if;
 if aroeira_private.operator_order_visible(3,jsonb_build_object('delivery',floor(extract(epoch from statement_timestamp()-interval '2 hours')*1000)::bigint)) then raise exception 'historical visibility boundary wrong';end if;
 if exists(select 1 from public.service_orders where status=3 and (payload->>'delivery')::bigint<floor(extract(epoch from statement_timestamp()-interval '30 minutes')*1000)::bigint) then raise exception 'historical records leaked';end if;
 r:=public.aroeira_admin_request(t,'orders','{}');
 if jsonb_typeof(r)<>'array' then raise exception 'admin list failed';end if;
 begin perform public.aroeira_admin_request(repeat('a',64),'orders','{}');raise exception 'forged capability accepted';exception when insufficient_privilege then null;end;
 for i in 1..5 loop r:=public.aroeira_admin_pin_command('728492',false);if r->>'ok'<>'false' then raise exception 'wrong PIN accepted';end if;end loop;
 if public.aroeira_admin_pin_command('728491',false)->>'reason'<>'locked' then raise exception 'lockout not persistent';end if;
 perform public.aroeira_admin_lock(t);
 begin perform public.aroeira_admin_request(t,'orders','{}');raise exception 'revoked capability accepted';exception when insufficient_privilege then null;end;
 if has_table_privilege('authenticated','aroeira_private.admin_pins','SELECT') or has_table_privilege('authenticated','aroeira_private.admin_grants','SELECT') or has_function_privilege('authenticated','aroeira_private.catalog_command_base(uuid,bigint,jsonb)','EXECUTE') or has_function_privilege('anon','public.aroeira_admin_pin_command(text,boolean)','EXECUTE') then raise exception 'unsafe grants';end if;
end$$;
reset role;
select 'admin security checks passed' as result;