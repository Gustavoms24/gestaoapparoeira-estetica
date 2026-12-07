-- Stage 10: real individual Auth memberships for a single owner workspace.
begin;
create table aroeira_private.staff_memberships(
 owner_id uuid not null, employee_id uuid not null,
 user_id uuid not null unique references auth.users(id) on delete cascade,
 linked_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,employee_id),
 foreign key(owner_id,employee_id) references aroeira_private.employees(owner_id,id) on delete cascade,
 check(owner_id<>user_id));
alter table aroeira_private.staff_memberships enable row level security;
revoke all on aroeira_private.staff_memberships from public,anon,authenticated;
create table aroeira_private.staff_access_audit(
 id bigint generated always as identity primary key,owner_id uuid not null,employee_id uuid not null,
 actor_id uuid not null,subject_id uuid not null,action text not null check(action in ('link','unlink')),
 occurred_at timestamptz not null default clock_timestamp());
alter table aroeira_private.staff_access_audit enable row level security;
revoke all on aroeira_private.staff_access_audit from public,anon,authenticated;
create function aroeira_private.workspace_owner() returns uuid language sql stable security definer set search_path='' as $$
 select case when auth.uid() is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' then null
 when exists(select 1 from aroeira_private.allowed_accounts where user_id=auth.uid()) then auth.uid()
 else (select m.owner_id from aroeira_private.staff_memberships m
 join aroeira_private.employees e on (e.owner_id,e.id)=(m.owner_id,m.employee_id)
 join aroeira_private.allowed_accounts a on a.user_id=m.owner_id
 join aroeira_private.admin_pins p on p.owner_id=m.owner_id
 join auth.users u on u.id=m.user_id
 join auth.sessions s on s.user_id=m.user_id and s.id=aroeira_private.admin_session_id()
 where m.user_id=auth.uid() and e.active and lower(u.email)=lower(e.email) and u.email_confirmed_at is not null and (u.banned_until is null or u.banned_until<=statement_timestamp())
 and (s.not_after is null or s.not_after>statement_timestamp())) end
$$;
create function aroeira_private.workspace_role() returns text language sql stable security definer set search_path='' as $$
 select case when aroeira_private.workspace_owner() is null then null when aroeira_private.workspace_owner()=auth.uid() then 'owner'
 else (select e.intended_role from aroeira_private.staff_memberships m join aroeira_private.employees e on (e.owner_id,e.id)=(m.owner_id,m.employee_id) where m.user_id=auth.uid()) end
$$;
revoke execute on function aroeira_private.workspace_owner(),aroeira_private.workspace_role() from public,anon,authenticated;
grant execute on function aroeira_private.workspace_owner() to authenticated;
create or replace function aroeira_private.is_allowed() returns boolean language sql stable security definer set search_path='' as $$select aroeira_private.workspace_owner() is not null$$;
create or replace function aroeira_private.pin_enrolled() returns boolean language sql stable security definer set search_path='' as $$
 select aroeira_private.is_allowed() and exists(select 1 from aroeira_private.admin_pins where owner_id=aroeira_private.workspace_owner())
$$;
create or replace function aroeira_private.admin_status() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 return jsonb_build_object('configured',aroeira_private.pin_enrolled(),'can_unlock',aroeira_private.workspace_role() in ('owner','admin'),'is_owner',aroeira_private.workspace_role()='owner','can_enroll',aroeira_private.workspace_role()='owner' and exists(select 1 from auth.sessions s where s.id=aroeira_private.admin_session_id() and s.user_id=auth.uid() and s.created_at>=statement_timestamp()-interval '5 minutes' and (s.not_after is null or s.not_after>statement_timestamp())));
end$$;
create or replace function aroeira_private.admin_pin_command(p_pin text,p_enroll boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=aroeira_private.workspace_owner();sid uuid:=aroeira_private.admin_session_id();r aroeira_private.admin_pins%rowtype;secret text;expiry timestamptz;attempts integer;
begin
 if aroeira_private.workspace_role() not in ('owner','admin') or not aroeira_private.is_allowed() or sid is null or not exists(select 1 from auth.sessions s where s.id=sid and s.user_id=auth.uid() and (s.not_after is null or s.not_after>clock_timestamp())) then raise exception 'Sessão não autorizada' using errcode='42501';end if;
 if p_pin is null or p_pin !~ '^[0-9]{6}$' or p_enroll is null then return jsonb_build_object('ok',false,'reason','invalid');end if;
 -- Serialize enrollment and guesses across all devices of this account.
 perform pg_advisory_xact_lock(hashtextextended(actor::text,67131));
 select * into r from aroeira_private.admin_pins where owner_id=actor for update;
 if not found then
  if aroeira_private.workspace_role()<>'owner' or not p_enroll or not exists(select 1 from auth.sessions s where s.id=sid and s.user_id=auth.uid() and s.created_at>=clock_timestamp()-interval '5 minutes') then return jsonb_build_object('ok',false,'reason','fresh_login');end if;
  if p_pin in ('000000','111111','222222','333333','444444','555555','666666','777777','888888','999999','123456','654321','012345','987654') then return jsonb_build_object('ok',false,'reason','weak');end if;
  insert into aroeira_private.admin_pins(owner_id,pin_hash) values(actor,extensions.crypt(p_pin,extensions.gen_salt('bf',12)));
  insert into aroeira_private.admin_access_audit(owner_id,session_id,action) values(actor,sid,'enroll');
 else
  if p_enroll then return jsonb_build_object('ok',false,'reason','configured');end if;
  if r.blocked_until>clock_timestamp() then return jsonb_build_object('ok',false,'reason','locked','retry_at',r.blocked_until);end if;
  if extensions.crypt(p_pin,r.pin_hash) is distinct from r.pin_hash then
   attempts:=case when r.blocked_until is not null then 1 else least(5,r.failures+1) end;
   update aroeira_private.admin_pins set failures=attempts,blocked_until=case when attempts=5 then clock_timestamp()+interval '15 minutes' end where owner_id=actor;
   insert into aroeira_private.admin_access_audit(owner_id,session_id,action) values(actor,sid,'denied');
   return jsonb_build_object('ok',false,'reason',case when attempts=5 then 'locked' else 'incorrect' end,'remaining',5-attempts);
  end if;
  update aroeira_private.admin_pins set failures=0,blocked_until=null where owner_id=actor;
 end if;
 secret:=encode(extensions.gen_random_bytes(32),'hex');expiry:=clock_timestamp()+interval '10 minutes';
 delete from aroeira_private.admin_grants where owner_id=actor and (session_id=sid or expires_at<=clock_timestamp());
 insert into aroeira_private.admin_grants(token_hash,owner_id,session_id,expires_at) values(extensions.digest(secret,'sha256'),actor,sid,expiry);
 insert into aroeira_private.admin_access_audit(owner_id,session_id,action) values(actor,sid,'unlock');
 return jsonb_build_object('ok',true,'token',secret,'expires_at',expiry);
end$$;
create or replace function aroeira_private.admin_valid(p_token text) returns boolean language sql stable security definer set search_path='' as $$
 select aroeira_private.workspace_role() in ('owner','admin') and aroeira_private.is_allowed() and coalesce(p_token ~ '^[0-9a-f]{64}$',false) and exists(
 select 1 from aroeira_private.admin_grants g join auth.sessions s on s.id=g.session_id and s.user_id=auth.uid()
 where g.token_hash=extensions.digest(p_token,'sha256') and g.owner_id=aroeira_private.workspace_owner() and g.session_id=aroeira_private.admin_session_id() and g.expires_at>statement_timestamp() and (s.not_after is null or s.not_after>statement_timestamp()))
$$;
create or replace function aroeira_private.admin_lock(p_token text) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 delete from aroeira_private.admin_grants where owner_id=aroeira_private.workspace_owner() and session_id=aroeira_private.admin_session_id() and token_hash=extensions.digest(p_token,'sha256');
 if found then insert into aroeira_private.admin_access_audit(owner_id,session_id,action) values(aroeira_private.workspace_owner(),aroeira_private.admin_session_id(),'lock');end if;
 return true;
end$$;

-- Change only the reviewed workspace-scoped functions. Never modify JWT identity.
do $$declare f record; body text;begin
 for f in select p.oid,p.proname from pg_proc p join pg_namespace n on n.oid=p.pronamespace where
 (n.nspname='aroeira_private' and p.proname in ('guard_order','capture_order_audit','enforce_write_budget','order_command','linked_order_command','catalog_command_base','company_command_base','merge_customers_base','registry_command_base','smart_order_command_base','smart_order_command_before_receipts','communication_command_base','issue_order_document_base','reset_communication_identity','sync_version','operator_order_access','product_list','product_photo','product_movements','product_save','product_move','expense_categories','expense_category_save','expense_list','expense_summary','expense_save','employee_list','employee_save','employee_history','employee_advance','employee_document_save','employee_document','finance_summary','finance_detail','order_sequence'))
 or (n.nspname='public' and p.proname in ('aroeira_smart_order_command','aroeira_linked_order_command','aroeira_order_command'))
 loop
  body:=pg_get_functiondef(f.oid);
  if strpos(body,'auth.uid()')>0 then
   body:=replace(body,'auth.uid()','aroeira_private.workspace_owner()');
   if f.proname='capture_order_audit' then body:=replace(body,'values(new.owner_id,actor,new.id','values(new.owner_id,auth.uid(),new.id');end if;
   if f.proname='registry_command_base' then body:=replace(body,'values(actor,p_entity,rid,action,rev)','values(auth.uid(),p_entity,rid,action,rev)');end if;
   if f.proname='smart_order_command_before_receipts' then body:=replace(body,'values(actor,actor,p_id','values(actor,auth.uid(),p_id');end if;
   execute body;
  end if;
 end loop;
 -- The renamed pricing function may have a different name: fail closed on any missed private owner lookup.
 if exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='aroeira_private' and p.prosrc like '%auth.uid()%' and p.proname not in ('workspace_owner','workspace_role','admin_status','admin_pin_command','admin_valid','admin_lock','capture_order_audit','registry_command_base','smart_order_command_before_receipts','admin_request')) then
  raise exception 'Unreviewed identity-dependent function in workspace migration';
 end if;
end$$;
-- Existing owner-read policies retain their other predicates and restrictive scopes.
do $$declare p record;begin
 for p in select schemaname,tablename,policyname,qual,with_check from pg_policies where schemaname='public' and (qual like '%auth.uid()%' or with_check like '%auth.uid()%') loop
  if p.tablename not in ('service_orders','customers','registered_vehicles','service_catalog','company_settings','appointment_drafts','inspection_drafts','order_photo_refs','order_service_catalog_links','order_communications','order_numbers','order_documents') then raise exception 'Unreviewed workspace policy';end if;
  execute format('alter policy %I on %I.%I%s%s',p.policyname,p.schemaname,p.tablename,case when p.qual is null then '' else ' using ('||replace(p.qual,'auth.uid()','aroeira_private.workspace_owner()')||')' end,case when p.with_check is null then '' else ' with check ('||replace(p.with_check,'auth.uid()','aroeira_private.workspace_owner()')||')' end);
 end loop;
end$$;
-- Only the owner, with a valid administrative session, can assign verified existing Auth accounts.
create function aroeira_private.employee_access(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); eid uuid:=(a->>'employee_id')::uuid; target uuid; emp aroeira_private.employees%rowtype; current_link aroeira_private.staff_memberships%rowtype; email_addr text;
begin
 if aroeira_private.workspace_role() is distinct from 'owner' then raise exception 'Somente o proprietário pode gerenciar acessos' using errcode='42501';end if;
 select * into emp from aroeira_private.employees where owner_id=actor and id=eid for update;
 if not found then raise exception 'Funcionário indisponível' using errcode='23514';end if;
 select * into current_link from aroeira_private.staff_memberships where owner_id=actor and employee_id=eid;
 if a->>'action'='link' then
  if not emp.active or emp.email is null or not aroeira_private.pin_enrolled() then raise exception 'Cadastro ativo, e-mail e PIN são obrigatórios' using errcode='23514';end if;
  select u.id into target from auth.users u where lower(u.email)=lower(emp.email) and u.email_confirmed_at is not null and not coalesce(u.is_anonymous,false) and (u.banned_until is null or u.banned_until<=statement_timestamp());
  if target is null or target=actor or exists(select 1 from aroeira_private.allowed_accounts where user_id=target) then raise exception 'Conta individual verificada não encontrada ou já é proprietária' using errcode='23514';end if;
  if current_link.user_id is not null and current_link.user_id<>target then raise exception 'Desvincule o acesso anterior primeiro' using errcode='23514';end if;
  perform aroeira_private.enforce_write_budget();
  insert into aroeira_private.staff_memberships(owner_id,employee_id,user_id) values(actor,eid,target) on conflict(owner_id,employee_id) do nothing;
  if found then insert into aroeira_private.staff_access_audit(owner_id,employee_id,actor_id,subject_id,action) values(actor,eid,actor,target,'link');end if;
 elsif a->>'action'='unlink' then
  if current_link.user_id is not null then
   perform aroeira_private.enforce_write_budget();
   delete from aroeira_private.admin_grants where owner_id=actor and session_id in(select id from auth.sessions where user_id=current_link.user_id);
   delete from aroeira_private.staff_memberships where owner_id=actor and employee_id=eid;
   insert into aroeira_private.staff_access_audit(owner_id,employee_id,actor_id,subject_id,action) values(actor,eid,actor,current_link.user_id,'unlink');
  end if;
 elsif a->>'action' is distinct from 'status' then raise exception 'Ação inválida' using errcode='23514';end if;
 select u.email into email_addr from aroeira_private.staff_memberships m join auth.users u on u.id=m.user_id where m.owner_id=actor and m.employee_id=eid;
 return jsonb_build_object('linked',email_addr is not null,'email',email_addr,'active',emp.active,'role',emp.intended_role);
end$$;
revoke execute on function aroeira_private.employee_access(jsonb) from public,anon,authenticated;
-- Privilege changes invalidate all previously issued staff capabilities.
create function aroeira_private.employee_access_changed() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if old.active is distinct from new.active or old.intended_role is distinct from new.intended_role or old.email is distinct from new.email then
  delete from aroeira_private.admin_grants where owner_id=new.owner_id and session_id in(select s.id from auth.sessions s join aroeira_private.staff_memberships m on m.user_id=s.user_id where m.owner_id=new.owner_id and m.employee_id=new.id);
 end if;
 return new;
end$$;
revoke execute on function aroeira_private.employee_access_changed() from public,anon,authenticated;
create trigger employee_access_changed after update of active,intended_role,email on aroeira_private.employees for each row execute function aroeira_private.employee_access_changed();
-- Owner may remove documents for retention purposes. No file bytes are copied to the audit.
create table aroeira_private.employee_document_removal_audit(
 owner_id uuid not null,employee_id uuid not null,document_id uuid not null,actor_id uuid not null,
 removed_at timestamptz not null default clock_timestamp(),primary key(owner_id,document_id));
alter table aroeira_private.employee_document_removal_audit enable row level security;
revoke all on aroeira_private.employee_document_removal_audit from public,anon,authenticated;
create function aroeira_private.employee_document_delete(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); k uuid:=(a->>'id')::uuid; d aroeira_private.employee_documents%rowtype;
begin
 if aroeira_private.workspace_role() is distinct from 'owner' then raise exception 'Somente o proprietário pode remover documentos' using errcode='42501';end if;
 if k is null then raise exception 'Documento inválido' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 delete from aroeira_private.employee_documents where owner_id=actor and id=k returning * into d;
 if found then insert into aroeira_private.employee_document_removal_audit(owner_id,employee_id,document_id,actor_id) values(actor,d.employee_id,k,actor);end if;
 return jsonb_build_object('removed',true);
end$$;
revoke execute on function aroeira_private.employee_document_delete(jsonb) from public,anon,authenticated;
-- Existing legacy entrypoints are no longer needed by the current client. Deny direct calls.
revoke execute on function public.aroeira_order_command(text,text,bigint,jsonb),public.aroeira_linked_order_command(text,text,bigint,jsonb,uuid,bigint) from public,anon,authenticated;
revoke execute on function aroeira_private.order_command(text,text,bigint,jsonb),aroeira_private.linked_order_command(text,text,bigint,jsonb,uuid,bigint) from public,anon,authenticated;
create or replace function aroeira_private.admin_request(p_token text,p_operation text,p_args jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=aroeira_private.workspace_owner();r jsonb;n text;
begin
 if not aroeira_private.admin_valid(p_token) then raise exception 'Sessão administrativa expirada ou bloqueada' using errcode='42501';end if;
 if jsonb_typeof(p_args) is distinct from 'object' or octet_length(p_args::text)>(case when p_operation='employee_document_save' then 1450000 when p_operation in ('product_save','company_command') then 230000 else 65536 end) then raise exception 'Dados inválidos' using errcode='23514';end if;
 case p_operation
 when 'orders' then
  select coalesce(jsonb_agg(q.row order by q.id),'[]'::jsonb) into r from (
   select o.id,jsonb_build_object('id',o.id,'payload',o.payload,'revision',o.revision,'customer_id',o.customer_id,'vehicle_id',o.vehicle_id,'order_number',num.number,'order_service_catalog_links',(select coalesce(jsonb_agg(jsonb_build_object('line_position',l.line_position,'service_id',l.service_id) order by l.line_position),'[]'::jsonb) from public.order_service_catalog_links l where l.owner_id=actor and l.order_id=o.id)) row
   from public.service_orders o left join public.order_numbers num on num.owner_id=o.owner_id and num.order_id=o.id where o.owner_id=actor and (p_args->>'after' is null or o.id>p_args->>'after') order by o.id limit 500) q;
 when 'communications' then
  select coalesce(jsonb_agg(to_jsonb(q)-'owner_id' order by q.order_id,q.kind),'[]'::jsonb) into r from (select * from public.order_communications where owner_id=actor and (p_args->>'after_id' is null or (order_id,kind)>(p_args->>'after_id',p_args->>'after_kind')) order by order_id,kind limit 500) q;
 when 'documents' then
  select coalesce(jsonb_agg(to_jsonb(q)-'owner_id' order by q.version desc),'[]'::jsonb) into r from (select * from public.order_documents where owner_id=actor and order_id=p_args->>'id' and (p_args->>'before' is null or version<(p_args->>'before')::int) order by version desc limit 100) q;
 when 'products' then r:=aroeira_private.product_list(p_args);
 when 'product_photo' then r:=aroeira_private.product_photo((p_args->>'id')::uuid);
 when 'product_movements' then r:=aroeira_private.product_movements(p_args);
 when 'product_save' then r:=aroeira_private.product_save(p_args);
 when 'product_move' then r:=aroeira_private.product_move(p_args);
 when 'expense_categories' then r:=aroeira_private.expense_categories();
 when 'expense_category_save' then r:=aroeira_private.expense_category_save(p_args);
 when 'expenses' then r:=aroeira_private.expense_list(p_args);
 when 'expense_save' then r:=aroeira_private.expense_save(p_args);
 when 'expense_summary' then r:=aroeira_private.expense_summary(p_args);
 when 'employees' then r:=aroeira_private.employee_list();
 when 'employee_save' then
  if aroeira_private.workspace_role() is distinct from 'owner' then raise exception 'Somente o proprietário pode editar cadastros e permissões' using errcode='42501';end if;
  r:=aroeira_private.employee_save(p_args);
 when 'employee_history' then r:=aroeira_private.employee_history(p_args);
 when 'employee_advance' then r:=aroeira_private.employee_advance(p_args);
 when 'employee_document_save' then r:=aroeira_private.employee_document_save(p_args);
 when 'employee_document' then r:=aroeira_private.employee_document(p_args);
 when 'finance_detail' then r:=aroeira_private.finance_detail(p_args);
 when 'finance_summary' then r:=aroeira_private.finance_summary(p_args);
 when 'order_sequence' then r:=aroeira_private.order_sequence(p_args);
 when 'employee_document_delete' then r:=aroeira_private.employee_document_delete(p_args);
 when 'employee_access' then r:=aroeira_private.employee_access(p_args);
 when 'status' then r:=jsonb_build_object('ok',true);
 when 'catalog_command' then r:=aroeira_private.catalog_command_base((p_args->>'p_id')::uuid,(p_args->>'p_revision')::bigint,p_args->'p_fields');
 when 'company_command' then r:=aroeira_private.company_command_base((p_args->>'p_revision')::bigint,p_args->'p_fields');
 when 'merge_customers' then r:=aroeira_private.merge_customers_base((p_args->>'p_source')::uuid,(p_args->>'p_source_revision')::bigint,(p_args->>'p_target')::uuid,(p_args->>'p_target_revision')::bigint);
 when 'registry_command' then r:=aroeira_private.registry_command_base(p_args->>'p_entity',(p_args->>'p_id')::uuid,(p_args->>'p_revision')::bigint,p_args->'p_fields');
 when 'smart_order_command' then r:=aroeira_private.smart_order_command_base(p_args->>'p_id',p_args->>'p_action',(p_args->>'p_revision')::bigint,p_args->'p_fields',(p_args->>'p_vehicle_id')::uuid,(p_args->>'p_vehicle_revision')::bigint,(p_args->>'p_customer_id')::uuid,(p_args->>'p_customer_revision')::bigint,(p_args->>'p_register')::boolean,nullif(p_args->'p_catalog_ids','null'::jsonb));select number into n from public.order_numbers where owner_id=actor and order_id=p_args->>'p_id';r:=r||jsonb_build_object('order_number',n);
 when 'communication_command' then r:=aroeira_private.communication_command_base(p_args->>'p_order_id',p_args->>'p_kind',(p_args->>'p_confirmed')::boolean,(p_args->>'p_revision')::bigint,p_args->>'p_phone',p_args->>'p_client',p_args->>'p_plate');
 when 'issue_order_document' then r:=aroeira_private.issue_order_document_base(p_args->>'p_id',(p_args->>'p_revision')::bigint);
 else raise exception 'Operação administrativa inválida' using errcode='23514';end case;
 return r;
end$$;

revoke execute on function aroeira_private.admin_request(text,text,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.admin_request(text,text,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;
