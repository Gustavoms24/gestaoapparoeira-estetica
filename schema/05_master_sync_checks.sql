select set_config('request.jwt.claim.sub',(select user_id::text from aroeira_private.allowed_accounts limit 1),true);
select set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('request.jwt.claim.sub'),'role','authenticated','is_anonymous',false)::text,true);
set local role authenticated;
do $$declare a text;b text;c text;d text;r jsonb;s jsonb;oid text:='sync-test-'||gen_random_uuid()::text;f jsonb;begin
 a:=public.aroeira_sync_version('orders');b:=public.aroeira_sync_version('registry');c:=public.aroeira_sync_version('catalog');d:=public.aroeira_sync_version('company');
 if public.aroeira_sync_version('orders')<>a then raise exception 'unstable read';end if;
 s:=public.aroeira_catalog_command(null,null,'{"name":"Teste sync","default_cents":15000,"active":true}');
 if public.aroeira_sync_version('catalog')=c or public.aroeira_sync_version('orders')<>a or public.aroeira_sync_version('registry')<>b then raise exception 'catalog token failed';end if;
 f:='{"plate":"TST-4X85","model":"Teste sync","client":"Cliente sync","items":[{"name":"Teste sync","cents":15000}]}';
 r:=public.aroeira_smart_order_command(oid,'create',null,f,null,null,null,null,true,jsonb_build_array(s->>'id'));
 if public.aroeira_sync_version('orders')=a or public.aroeira_sync_version('registry')=b then raise exception 'smart registration token failed';end if;
 a:=public.aroeira_sync_version('orders');
 begin perform public.aroeira_smart_order_command(oid,'receive',(r->>'revision')::bigint,'{"amount":99999}',null,null,null,null,false,null);raise exception 'overpayment accepted';exception when check_violation then null;end;
 if public.aroeira_sync_version('orders')<>a then raise exception 'failed write changed token';end if;
 r:=public.aroeira_smart_order_command(oid,'edit',(r->>'revision')::bigint,f,null,null,null,null,false,'[null]');
 if public.aroeira_sync_version('orders')=a then raise exception 'link edit token failed';end if;
 if public.aroeira_sync_version('company')<>d then raise exception 'unrelated company token changed';end if;
 if has_table_privilege('authenticated','aroeira_private.sync_versions','SELECT,INSERT,UPDATE,DELETE') or has_function_privilege('anon','public.aroeira_sync_version(text)','execute') then raise exception 'unsafe permissions';end if;
end$$;
reset role;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000099',true);
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000099","role":"authenticated","is_anonymous":false}',true);
set local role authenticated;
do $$begin
 begin perform public.aroeira_sync_version('orders');raise exception 'unauthorized token';exception when insufficient_privilege then null;end;
end$$;
reset role;
select 'master cycle 2 checks passed' as result;