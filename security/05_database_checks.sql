-- Run inside a transaction with 02/03/04 installed; rollback afterwards. No persistent fixture.
select set_config('request.jwt.claim.sub',(select user_id::text from aroeira_private.allowed_accounts limit 1),true);
select set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('request.jwt.claim.sub'),'role','authenticated','is_anonymous',false)::text,true);
set local role authenticated;
do $$
declare r jsonb; id text:='security-test-'||gen_random_uuid()::text; fields jsonb:='{"model":"Teste","plate":"TST-0A01","client":"Teste","items":[{"name":"Teste","cents":15000}]}'::jsonb; rev bigint;
begin
 if not aroeira_private.is_allowed() then raise exception 'approved account test failed'; end if;
 if has_table_privilege('authenticated','public.service_orders','INSERT') or has_column_privilege('authenticated','public.service_orders','payload','UPDATE') or has_table_privilege('authenticated','public.service_orders','DELETE') then raise exception 'direct writes still permitted'; end if;
 if has_function_privilege('anon','public.aroeira_smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb)','EXECUTE') then raise exception 'anon can execute command'; end if;
 r:=public.aroeira_smart_order_command(id,'create',null,fields,null,null,null,null,false,'[null]');rev:=(r->>'revision')::bigint;
 if (r->'payload'->>'cents')::int<>15000 or (r->'payload'->>'status')::int<>0 then raise exception 'create failed'; end if;
 begin perform public.aroeira_smart_order_command(id,'advance',rev+10,'{}',null,null,null,null,false,null);raise exception 'stale accepted';exception when serialization_failure then null;end;
 begin perform public.aroeira_smart_order_command(id,'edit',rev,fields||'{"cents":1}',null,null,null,null,false,'[null]');raise exception 'arbitrary total accepted';exception when check_violation then null;end;
 begin perform public.aroeira_smart_order_command(id,'receive',rev,'{"amount":15001}',null,null,null,null,false,null);raise exception 'overpayment accepted';exception when check_violation then null;end;
 begin perform public.aroeira_smart_order_command(id||'-dup','create',null,fields,null,null,null,null,false,'[null]');raise exception 'duplicate accepted';exception when unique_violation then null;end;
 for i in 1..3 loop r:=public.aroeira_smart_order_command(id,'advance',rev,'{}',null,null,null,null,false,null);rev:=(r->>'revision')::bigint;end loop;
 if (r->'payload'->>'status')::int<>3 or not(r->'payload'?'delivery') then raise exception 'delivery failed';end if;
 begin perform public.aroeira_smart_order_command(id,'edit',rev,fields,null,null,null,null,false,'[null]');raise exception 'closed edit accepted';exception when check_violation then null;end;
 r:=public.aroeira_smart_order_command(id,'receive',rev,'{"amount":15000}',null,null,null,null,false,null);
 if (r->'payload'->>'paid')::int<>15000 then raise exception 'payment failed';end if;
 perform set_config('aroeira.test_order',id,true);
end $$;
reset role;
do $$begin
 if (select count(*) from aroeira_private.order_audit where order_id=current_setting('aroeira.test_order'))<>5 then raise exception 'audit count mismatch';end if;
 update aroeira_private.write_budget set used=60,minute_bucket=floor(extract(epoch from clock_timestamp())/60)::bigint where user_id=auth.uid();
end $$;
set local role authenticated;
do $$begin
 begin perform public.aroeira_smart_order_command(current_setting('aroeira.test_order'),'advance',999,'{}',null,null,null,null,false,null);raise exception 'rate check did not run' using errcode='XX000';exception when raise_exception then if sqlerrm<>'Limite de operações atingido' then raise;end if;end;
end $$;
reset role;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000099',true);
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000099","role":"authenticated","is_anonymous":false}',true);
set local role authenticated;
do $$begin
 if exists(select 1 from public.service_orders where id=current_setting('aroeira.test_order')) then raise exception 'cross-owner read';end if;
 begin perform public.aroeira_smart_order_command(current_setting('aroeira.test_order'),'advance',1,'{}',null,null,null,null,false,null);raise exception 'unapproved write accepted';exception when insufficient_privilege then null;end;
end $$;
reset role;
select 'security checks passed' as result;
