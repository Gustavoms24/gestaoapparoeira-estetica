-- Run in a transaction and rollback; no live records remain.
select set_config('request.jwt.claim.sub',(select user_id::text from aroeira_private.allowed_accounts limit 1),true);
select set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('request.jwt.claim.sub'),'role','authenticated','is_anonymous',false)::text,true);
set local role authenticated;
do $$declare r jsonb; prev bigint; t text;begin
 select revision into prev from public.company_settings;
 r:=public.aroeira_company_command(prev,'{"display_name":"Teste ciclo 4","phone":"11999999999","address":"Endereço de teste"}');
 if r->>'display_name'<>'Teste ciclo 4' or (r->>'revision')::bigint<>coalesce(prev,0)+1 then raise exception 'company save failed';end if;
 begin perform public.aroeira_company_command(999999,'{"display_name":"Teste"}');raise exception 'stale revision accepted';exception when serialization_failure then null;end;
 begin perform public.aroeira_company_command((r->>'revision')::bigint,'{"display_name":"Teste","owner_id":"not allowed"}');raise exception 'unknown field accepted';exception when check_violation then null;end;
 foreach t in array array['company_settings','appointment_drafts','inspection_drafts','order_photo_refs'] loop
  if has_table_privilege('anon','public.'||t,'SELECT') or has_table_privilege('authenticated','public.'||t,'INSERT,UPDATE,DELETE') then raise exception 'unsafe permissions: %',t;end if;
 end loop;
 if has_function_privilege('anon','public.aroeira_company_command(bigint,jsonb)','EXECUTE') then raise exception 'anonymous RPC';end if;
end$$;
reset role;
do $$begin
 if not exists(select 1 from aroeira_private.registry_audit where actor_id=auth.uid() and entity='company') then raise exception 'company audit missing';end if;
 if not exists(select 1 from pg_policies where schemaname='storage' and tablename='objects' and policyname='aroeira_photo_reserved_block' and permissive='RESTRICTIVE') then raise exception 'storage guard missing';end if;
 if exists(select 1 from storage.buckets where id='aroeira-order-photos' and public) then raise exception 'public bucket';end if;
end$$;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000099',true);
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000099","role":"authenticated","is_anonymous":false}',true);
set local role authenticated;
do $$begin
 if exists(select 1 from public.company_settings) then raise exception 'unauthorized company read';end if;
 begin perform public.aroeira_company_command(null,'{"display_name":"Teste"}');raise exception 'unauthorized write';exception when insufficient_privilege then null;end;
end$$;
reset role;
select 'cycle 4 checks passed' as result;