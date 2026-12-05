-- Run after schema/10 and schema/11 in a single transaction followed by ROLLBACK.
-- Test-only PIN, Pix, services and orders; no auth session modifications.
select set_config('request.jwt.claim.sub',(select user_id::text from aroeira_private.allowed_accounts order by granted_at limit 1),true);
select set_config('aroeira.stage2_test_session',(select id::text from auth.sessions where user_id=current_setting('request.jwt.claim.sub')::uuid order by created_at desc limit 1),true);
select set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('request.jwt.claim.sub'),'role','authenticated','session_id',current_setting('aroeira.stage2_test_session'),'is_anonymous',false)::text,true);
insert into aroeira_private.admin_pins(owner_id,pin_hash) values(current_setting('request.jwt.claim.sub')::uuid,extensions.crypt('728491',extensions.gen_salt('bf',12)));
set local role authenticated;
do $$declare g jsonb;t text;r jsonb;rev bigint;oid text:='stage2-check-'||gen_random_uuid()::text;fields jsonb:='{"plate":"TST-7X84","model":"Teste etapa 2","client":"Cliente teste","phone":"11999999999","items":[{"name":"Lavagem","cents":15000}]}';company_rev bigint;begin
 g:=public.aroeira_admin_pin_command('728491',false);if g->>'ok'<>'true' then raise exception 'Admin authorization failed';end if;t:=g->>'token';
 select revision into company_rev from public.company_settings;
 begin perform public.aroeira_company_command(company_rev,'{"display_name":"Teste","pix_key":"test@example.invalid"}');raise exception 'operator edited Pix';exception when insufficient_privilege then null;end;
 r:=public.aroeira_admin_request(t,'company_command',jsonb_build_object('p_revision',company_rev,'p_fields',jsonb_build_object('display_name','Teste etapa 2','pix_key','test@example.invalid')));
 if r->>'pix_key'<>'test@example.invalid' then raise exception 'Pix configuration failed';end if;
 company_rev:=(r->>'revision')::bigint;
 r:=public.aroeira_admin_request(t,'company_command',jsonb_build_object('p_revision',company_rev,'p_fields',jsonb_build_object('display_name','Teste etapa 2')));
 if r->>'pix_key'<>'test@example.invalid' then raise exception 'legacy company edit lost Pix';end if;
 begin perform public.aroeira_admin_request(t,'company_command',jsonb_build_object('p_revision',(r->>'revision')::bigint,'p_fields',jsonb_build_object('display_name','Teste','pix_key',E'bad\nkey')));raise exception 'invalid Pix accepted';exception when check_violation then null;end;
 r:=public.aroeira_smart_order_command(oid,'create',null,fields,null,null,null,null,false,'[null]');
 if (r->'payload'->>'status')::int<>1 or (r->'payload'->>'entry') is distinct from (r->'payload'->>'start') or r->'payload'?'finish' or r->'payload'?'delivery' then raise exception 'entry lifecycle invalid';end if;
 if r->>'order_number' is null then raise exception 'missing order number';end if;
 rev:=(r->>'revision')::bigint;
 begin perform public.aroeira_communication_command(oid,'ready',true,0,'11999999999','Cliente teste','TST-7X84');raise exception 'ready notice accepted early';exception when check_violation then null;end;
 perform public.aroeira_communication_command(oid,'received',true,0,'11999999999','Cliente teste','TST-7X84');
 r:=public.aroeira_smart_order_command(oid,'receive',rev,'{"amount":5000}',null,null,null,null,false,null);
 if (r->'payload'->>'paid')::int<>5000 or (r->'payload'->>'status')::int<>1 then raise exception 'partial receipt failed';end if;
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 if (r->'payload'->>'status')::int<>2 or not(r->'payload'?'finish') or (r->'payload'->>'paid')::int<>5000 then raise exception 'ready transition failed';end if;
 perform public.aroeira_communication_command(oid,'ready',true,0,'11999999999','Cliente teste','TST-7X84');
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 if (r->'payload'->>'status')::int<>3 or not(r->'payload'?'delivery') then raise exception 'delivery transition failed';end if;
 perform public.aroeira_issue_order_document(oid,(r->>'revision')::bigint);
 if not exists(select 1 from public.order_communications where order_id=oid and kind='received' and confirmed) or not exists(select 1 from public.order_communications where order_id=oid and kind='ready' and confirmed) then raise exception 'notice confirmation lost';end if;
 if has_function_privilege('authenticated','aroeira_private.company_command_base(bigint,jsonb)','EXECUTE') then raise exception 'unsafe Pix write access';end if;
end$$;
reset role;
select 'stage 2 lifecycle and Pix checks passed' as result;