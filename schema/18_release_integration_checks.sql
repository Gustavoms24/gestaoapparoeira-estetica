-- Release integration check: run after migrations 10-18, in a transaction that is rolled back.
-- All users, sessions, orders and documents below are synthetic; no real account is selected.
do $$declare kind text; u uuid;s uuid; mail text;begin
 foreach kind in array array['owner','operator','admin','outsider'] loop
  u:=gen_random_uuid();s:=gen_random_uuid();mail:='aroeira-check-'||u::text||'@example.invalid';
  insert into auth.users(id,email,email_confirmed_at,created_at,updated_at,role,aud) values(u,mail,clock_timestamp(),clock_timestamp(),clock_timestamp(),'authenticated','authenticated');
  insert into auth.sessions(id,user_id,created_at,updated_at) values(s,u,clock_timestamp(),clock_timestamp());
  perform set_config('aroeira.test_'||kind,u::text,true);
  perform set_config('aroeira.test_'||kind||'_session',s::text,true);
  perform set_config('aroeira.test_'||kind||'_mail',mail,true);
  if kind='owner' then insert into aroeira_private.allowed_accounts(user_id) values(u);end if;
 end loop;
end$$;
set local role authenticated;
do $$declare g jsonb;t text;admin_token text;r jsonb;sid uuid;emp uuid:=gen_random_uuid();mgr uuid:=gen_random_uuid();cat uuid:=gen_random_uuid();adv uuid:=gen_random_uuid();doc uuid:=gen_random_uuid();prod uuid:=gen_random_uuid();oid text:='release-check-'||gen_random_uuid()::text;fields jsonb:='{"plate":"TST-7X85","model":"Teste","client":"Cliente teste","phone":"11999999996","vehicleCategory":"small","items":[{"name":"Lavagem teste","cents":6400}]}'; ids jsonb; args jsonb; day text:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date::text;begin
 perform set_config('request.jwt.claim.sub',current_setting('aroeira.test_owner'),true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('aroeira.test_owner'),'role','authenticated','session_id',current_setting('aroeira.test_owner_session'),'is_anonymous',false)::text,true);
 g:=public.aroeira_admin_pin_command('728491',true);if g->>'ok' is distinct from 'true' then raise exception 'Owner PIN enrollment failed';end if;t:=g->>'token';
 r:=public.aroeira_admin_request(t,'company_command','{"p_revision":null,"p_fields":{"display_name":"Empresa teste","pix_key":"test@example.invalid","received_note":"Horário teste","ready_note":"Retirada teste","notice_card":false,"pdf_enabled":false}}');
 if r->>'received_note' is distinct from 'Horário teste' or r->>'pdf_enabled' is distinct from 'false' then raise exception 'Company preferences failed';end if;
 r:=public.aroeira_admin_request(t,'order_sequence','{"next":100}');
 if r->>'next' is distinct from '100' then raise exception 'Sequence failed';end if;
 r:=public.aroeira_admin_request(t,'order_sequence','{"next":5}');
 if r->>'next' is distinct from '100' then raise exception 'Sequence went backwards';end if;
 r:=public.aroeira_admin_request(t,'catalog_command','{"p_id":null,"p_revision":null,"p_fields":{"name":"Lavagem teste","default_cents":6400,"active":true,"moto_cents":null,"small_cents":6400,"medium_cents":7400}}');sid:=(r->>'id')::uuid;ids:=jsonb_build_array(sid);
 perform public.aroeira_admin_request(t,'employee_save',jsonb_build_object('id',emp,'revision',null,'name','Operador teste','email',current_setting('aroeira.test_operator_mail'),'intended_role','operator','active',true));
 perform public.aroeira_admin_request(t,'employee_save',jsonb_build_object('id',mgr,'revision',null,'name','Administrador teste','email',current_setting('aroeira.test_admin_mail'),'intended_role','admin','active',true));
 r:=public.aroeira_admin_request(t,'employee_access',jsonb_build_object('employee_id',emp,'action','link'));if r->>'linked' is distinct from 'true' then raise exception 'Operator link failed';end if;
 r:=public.aroeira_admin_request(t,'employee_access',jsonb_build_object('employee_id',mgr,'action','link'));if r->>'linked' is distinct from 'true' then raise exception 'Admin link failed';end if;
 perform public.aroeira_admin_request(t,'expense_category_save',jsonb_build_object('id',cat,'revision',null,'name','Vales','active',true));
 args:=jsonb_build_object('id',adv,'employee_id',emp,'category_id',cat,'description','Vale teste','amount_cents',1000,'expense_date',day);
 perform public.aroeira_admin_request(t,'employee_advance',args);
 perform public.aroeira_admin_request(t,'employee_advance',args);
 r:=public.aroeira_admin_request(t,'expense_summary',jsonb_build_object('from',day,'to',day));
 if r->>'total_cents' is distinct from '1000' or r->>'count' is distinct from '1' then raise exception 'Advance duplicated';end if;
 perform public.aroeira_admin_request(t,'employee_document_save',jsonb_build_object('id',doc,'employee_id',emp,'name','Teste','mime','application/pdf','contents','JVBERi0xLjQK'));
 r:=public.aroeira_admin_request(t,'employee_document',jsonb_build_object('id',doc));
 if r->>'contents' is distinct from 'JVBERi0xLjQK' then raise exception 'Private document roundtrip failed';end if;
 perform public.aroeira_admin_request(t,'product_save',jsonb_build_object('id',prod,'revision',null,'fields','{"name":"Produto teste","sale_cents":750,"cost_cents":350,"min_stock":2,"active":true}'::jsonb,'photo_mode','keep'));
 perform public.aroeira_admin_request(t,'product_move',jsonb_build_object('product_id',prod,'request_id',gen_random_uuid(),'revision',1,'kind','entry','quantity',5,'reason','Compra','payment_method',null));
 perform public.aroeira_admin_request(t,'product_move',jsonb_build_object('product_id',prod,'request_id',gen_random_uuid(),'revision',2,'kind','sale','quantity',2,'reason','Venda','payment_method','pix'));
 -- Switch only the test JWT claims; no real Auth sessions or passwords are used.
 perform set_config('request.jwt.claim.sub',current_setting('aroeira.test_operator'),true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('aroeira.test_operator'),'role','authenticated','session_id',current_setting('aroeira.test_operator_session'),'is_anonymous',false)::text,true);
 if public.aroeira_account_allowed() is distinct from true then raise exception 'Staff login denied';end if;
 if (public.aroeira_admin_status()->>'can_unlock') is distinct from 'false' then raise exception 'Operator marked as admin';end if;
 begin perform public.aroeira_admin_pin_command('728491',false);raise exception 'Operator unlocked admin';exception when insufficient_privilege then null;end;
 begin perform public.aroeira_admin_request(t,'finance_summary',jsonb_build_object('from',day,'to',day));raise exception 'Owner capability reused';exception when insufficient_privilege then null;end;
 begin perform public.aroeira_admin_request(t,'employee_document',jsonb_build_object('id',doc));raise exception 'Operator read document';exception when insufficient_privilege then null;end;
 begin perform public.aroeira_catalog_command(null,null,'{}');raise exception 'Operator edited catalog';exception when insufficient_privilege then null;end;
 if not exists(select 1 from public.service_catalog where id=sid) then raise exception 'Staff cannot see shared catalog';end if;
 if exists(select 1 from public.service_orders where owner_id<>current_setting('aroeira.test_owner')::uuid) then raise exception 'Workspace isolation failed';end if;
 r:=public.aroeira_smart_order_command(oid,'create',null,fields,null,null,null,null,false,ids);
 if r->'payload'->>'status' is distinct from '1' or right(r->>'order_number',6) is distinct from '000100' then raise exception 'Staff order creation or sequence failed';end if;
 begin perform public.aroeira_issue_order_document(oid,(r->>'revision')::bigint);raise exception 'Disabled PDF issued';exception when check_violation then null;end;
 r:=public.aroeira_smart_order_command(oid,'receive',(r->>'revision')::bigint,'{"amount":6400,"payment_method":"pix"}',null,null,null,null,false,null);
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 r:=public.aroeira_smart_order_command(oid,'advance',(r->>'revision')::bigint,'{}',null,null,null,null,false,null);
 if r->'payload'->>'status' is distinct from '3' then raise exception 'Staff lifecycle failed';end if;
 -- Individually authenticated manager must also prove the administrative PIN.
 perform set_config('request.jwt.claim.sub',current_setting('aroeira.test_admin'),true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('aroeira.test_admin'),'role','authenticated','session_id',current_setting('aroeira.test_admin_session'),'is_anonymous',false)::text,true);
 g:=public.aroeira_admin_pin_command('728491',false);if g->>'ok' is distinct from 'true' then raise exception 'Manager unlock failed';end if;admin_token:=g->>'token';
 r:=public.aroeira_admin_request(admin_token,'finance_summary',jsonb_build_object('from',day,'to',day));
 if r->>'service_billed' is distinct from '6400' or r->>'service_received' is distinct from '6400' or r->>'product_received' is distinct from '1500' or r->>'product_cost' is distinct from '700' or r->>'advances' is distinct from '1000' or r->>'cash_advances' is distinct from '1000' then raise exception 'Finance integration totals mismatch';end if;
 begin perform public.aroeira_admin_request(admin_token,'employee_access',jsonb_build_object('employee_id',emp,'action','unlink'));raise exception 'Manager changed staff access';exception when insufficient_privilege then null;end;
 begin perform public.aroeira_admin_request(admin_token,'employee_save',jsonb_build_object('id',emp,'revision',1,'name','Operador','intended_role','admin','active',true));raise exception 'Manager escalated staff role';exception when insufficient_privilege then null;end;
 begin perform public.aroeira_admin_request(admin_token,'employee_document_delete',jsonb_build_object('id',doc));raise exception 'Manager deleted staff document';exception when insufficient_privilege then null;end;
 -- The owner revokes the staff account, and its existing session must stop working.
 perform set_config('request.jwt.claim.sub',current_setting('aroeira.test_owner'),true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('aroeira.test_owner'),'role','authenticated','session_id',current_setting('aroeira.test_owner_session'),'is_anonymous',false)::text,true);
 perform public.aroeira_admin_request(t,'employee_document_delete',jsonb_build_object('id',doc));
 r:=public.aroeira_admin_request(t,'employee_history',jsonb_build_object('employee_id',emp));if jsonb_array_length(r->'documents')<>0 then raise exception 'Document removal failed';end if;
 perform public.aroeira_admin_request(t,'employee_access',jsonb_build_object('employee_id',emp,'action','unlink'));
 perform set_config('request.jwt.claim.sub',current_setting('aroeira.test_operator'),true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('aroeira.test_operator'),'role','authenticated','session_id',current_setting('aroeira.test_operator_session'),'is_anonymous',false)::text,true);
 if public.aroeira_account_allowed() is distinct from false or exists(select 1 from public.service_orders) then raise exception 'Revoked account retained access';end if;
 perform set_config('request.jwt.claim.sub',current_setting('aroeira.test_outsider'),true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('aroeira.test_outsider'),'role','authenticated','session_id',current_setting('aroeira.test_outsider_session'),'is_anonymous',false)::text,true);
 if public.aroeira_account_allowed() is distinct from false or exists(select 1 from public.service_orders) then raise exception 'Unlinked account retained access';end if;
end$$;
reset role;
