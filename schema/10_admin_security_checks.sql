-- Isolated account/session fixtures; run inside BEGIN/ROLLBACK only.
select set_config('aroeira.admin_test_user',gen_random_uuid()::text,true);
select set_config('aroeira.admin_test_session',gen_random_uuid()::text,true);
select set_config('aroeira.admin_test_other_session',gen_random_uuid()::text,true);
insert into auth.users(id,email,email_confirmed_at) values(current_setting('aroeira.admin_test_user')::uuid,'admin-test-'||current_setting('aroeira.admin_test_user')||'@example.invalid',now());
insert into aroeira_private.allowed_accounts(user_id) values(current_setting('aroeira.admin_test_user')::uuid);
insert into auth.sessions(id,user_id,created_at,updated_at) values(current_setting('aroeira.admin_test_session')::uuid,current_setting('aroeira.admin_test_user')::uuid,now(),now()),(current_setting('aroeira.admin_test_other_session')::uuid,current_setting('aroeira.admin_test_user')::uuid,now(),now());
select set_config('request.jwt.claim.sub',current_setting('aroeira.admin_test_user'),true);
select set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('aroeira.admin_test_user'),'role','authenticated','session_id',current_setting('aroeira.admin_test_session'),'is_anonymous',false)::text,true);
set local role authenticated;
do $$declare r jsonb;g jsonb;t text;oid text:='stage1-historical';fields jsonb:='{"plate":"TST-7X83","model":"Teste administrativo","client":"Cliente teste","phone":"11999999999","items":[{"name":"Lavagem","cents":15000}]}';begin
 if (public.aroeira_admin_status()->>'configured')::boolean then raise exception 'unexpected enrollment';end if;
 r:=public.aroeira_smart_order_command(oid,'create',null,fields,null,null,null,null,false,'[null]');
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 if public.aroeira_admin_pin_command('123456',true)->>'reason'<>'weak' then raise exception 'weak PIN accepted';end if;
 g:=public.aroeira_admin_pin_command('728491',true);
 if g->>'ok'<>'true' then raise exception 'enrollment failed: %',g->>'reason';end if;
 t:=g->>'token';perform set_config('aroeira.admin_test_token',t,true);
 if public.aroeira_admin_pin_command('728492',true)->>'reason'<>'configured' then raise exception 'PIN replaced';end if;
 if not (public.aroeira_admin_request(t,'status','{}')->>'ok')::boolean then raise exception 'valid token denied';end if;
 begin perform public.aroeira_catalog_command(null,null,'{"name":"Blocked","default_cents":100,"active":true}');raise exception 'operator edited prices';exception when insufficient_privilege then null;end;
 begin perform public.aroeira_company_command(null,'{"display_name":"Blocked"}');raise exception 'operator edited company';exception when insufficient_privilege then null;end;
 r:=public.aroeira_admin_request(t,'catalog_command','{"p_id":null,"p_revision":null,"p_fields":{"name":"Allowed","default_cents":100,"active":true}}');if r->>'name'<>'Allowed' then raise exception 'admin catalog failed';end if;
 r:=public.aroeira_registry_command('customer',null,null,'{"name":"Novo cliente","phone":"11999999998"}');if r->>'id' is null then raise exception 'operator registration blocked';end if;
 begin perform public.aroeira_registry_command('customer',(r->>'id')::uuid,(r->>'revision')::bigint,'{"name":"Changed"}');raise exception 'operator edited registry';exception when insufficient_privilege then null;end;
 if not exists(select 1 from public.service_orders where id=oid) then raise exception 'recent checkout inaccessible';end if;
end$$;
reset role;
-- Age only the isolated fixture without invoking the normal immutable order timestamps.
set local session_replication_role=replica;
update public.service_orders set payload=payload||jsonb_build_object('delivery',floor(extract(epoch from statement_timestamp()-interval '2 hours')*1000)::bigint) where owner_id=current_setting('aroeira.admin_test_user')::uuid and id='stage1-historical';
set local session_replication_role=origin;
set local role authenticated;
do $$declare t text:=current_setting('aroeira.admin_test_token');r jsonb;begin
 if exists(select 1 from public.service_orders where id='stage1-historical') or exists(select 1 from public.order_numbers where order_id='stage1-historical') then raise exception 'history leaked';end if;
 r:=public.aroeira_admin_request(t,'orders','{}');
 if not exists(select 1 from jsonb_array_elements(r) a where a->>'id'='stage1-historical') then raise exception 'admin history unavailable';end if;
 begin perform public.aroeira_smart_order_command('stage1-historical','receive',4,'{"amount":100}',null,null,null,null,false,null);raise exception 'historical write permitted';exception when insufficient_privilege then null;end;
 begin perform public.aroeira_issue_order_document('stage1-historical',4);raise exception 'historical PDF permitted';exception when insufficient_privilege then null;end;
 begin perform public.aroeira_admin_request(repeat('a',64),'orders','{}');raise exception 'forged capability accepted';exception when insufficient_privilege then null;end;
end$$;
reset role;
select set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('aroeira.admin_test_user'),'role','authenticated','session_id',current_setting('aroeira.admin_test_other_session'),'is_anonymous',false)::text,true);
set local role authenticated;
do $$declare t text:=current_setting('aroeira.admin_test_token');r jsonb;begin
 begin perform public.aroeira_admin_request(t,'orders','{}');raise exception 'cross-session token accepted';exception when insufficient_privilege then null;end;
 for i in 1..5 loop r:=public.aroeira_admin_pin_command('728492',false);if r->>'ok'<>'false' then raise exception 'wrong PIN accepted';end if;end loop;
 if public.aroeira_admin_pin_command('728491',false)->>'reason'<>'locked' then raise exception 'lockout not persistent';end if;
end$$;
reset role;
select set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('aroeira.admin_test_user'),'role','authenticated','session_id',current_setting('aroeira.admin_test_session'),'is_anonymous',false)::text,true);
set local role authenticated;
do $$declare t text:=current_setting('aroeira.admin_test_token');begin
 perform public.aroeira_admin_lock(t);
 begin perform public.aroeira_admin_request(t,'orders','{}');raise exception 'revoked capability accepted';exception when insufficient_privilege then null;end;
 if has_table_privilege('authenticated','aroeira_private.admin_pins','SELECT') or has_table_privilege('authenticated','aroeira_private.admin_grants','SELECT') or has_function_privilege('authenticated','aroeira_private.catalog_command_base(uuid,bigint,jsonb)','EXECUTE') or has_function_privilege('anon','public.aroeira_admin_pin_command(text,boolean)','EXECUTE') then raise exception 'unsafe grants';end if;
end$$;
reset role;
select 'admin security checks passed' as result;