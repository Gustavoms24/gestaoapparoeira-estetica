-- Stage 1: PIN-protected administrative capabilities. Existing accounts are activated explicitly.
-- No production records are deleted or rewritten. Until enrollment legacy RPC access is retained
-- for compatibility; do not share the account with staff before PIN activation.
begin;
create table aroeira_private.admin_pins(
 owner_id uuid primary key references aroeira_private.allowed_accounts(user_id) on delete cascade,
 pin_hash text not null, failures integer not null default 0 check(failures between 0 and 5),
 blocked_until timestamptz, created_at timestamptz not null default clock_timestamp()
);
create table aroeira_private.admin_grants(
 token_hash bytea primary key,owner_id uuid not null references aroeira_private.admin_pins(owner_id) on delete cascade,
 session_id uuid not null,expires_at timestamptz not null,unique(owner_id,session_id)
);
create table aroeira_private.admin_access_audit(
 id bigint generated always as identity primary key,owner_id uuid not null,session_id uuid,
 action text not null check(action in('enroll','unlock','denied','lock')),occurred_at timestamptz not null default clock_timestamp()
);
alter table aroeira_private.admin_pins enable row level security;
alter table aroeira_private.admin_grants enable row level security;
alter table aroeira_private.admin_access_audit enable row level security;
revoke all on aroeira_private.admin_pins,aroeira_private.admin_grants,aroeira_private.admin_access_audit from public,anon,authenticated;
create function aroeira_private.admin_session_id() returns uuid language sql stable security invoker set search_path='' as $$
 select case when coalesce(auth.jwt()->>'session_id','') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then (auth.jwt()->>'session_id')::uuid end
$$;
create function aroeira_private.pin_enrolled() returns boolean language sql stable security definer set search_path='' as $$
 select aroeira_private.is_allowed() and exists(select 1 from aroeira_private.admin_pins where owner_id=auth.uid())
$$;
create function aroeira_private.admin_status() returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 return jsonb_build_object('configured',aroeira_private.pin_enrolled(),'can_enroll',exists(select 1 from auth.sessions s where s.id=aroeira_private.admin_session_id() and s.user_id=auth.uid() and s.created_at>=statement_timestamp()-interval '5 minutes' and (s.not_after is null or s.not_after>statement_timestamp())));
end$$;
create function aroeira_private.admin_pin_command(p_pin text,p_enroll boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();sid uuid:=aroeira_private.admin_session_id();r aroeira_private.admin_pins%rowtype;secret text;expiry timestamptz;attempts integer;
begin
 if not aroeira_private.is_allowed() or sid is null or not exists(select 1 from auth.sessions s where s.id=sid and s.user_id=actor and (s.not_after is null or s.not_after>clock_timestamp())) then raise exception 'Sessão não autorizada' using errcode='42501';end if;
 if p_pin is null or p_pin !~ '^[0-9]{6}$' or p_enroll is null then return jsonb_build_object('ok',false,'reason','invalid');end if;
 -- Serialize enrollment and guesses across all devices of this account.
 perform pg_advisory_xact_lock(hashtextextended(actor::text,67131));
 select * into r from aroeira_private.admin_pins where owner_id=actor for update;
 if not found then
  if not p_enroll or not exists(select 1 from auth.sessions s where s.id=sid and s.user_id=actor and s.created_at>=clock_timestamp()-interval '5 minutes') then return jsonb_build_object('ok',false,'reason','fresh_login');end if;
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
create function aroeira_private.admin_valid(p_token text) returns boolean language sql stable security definer set search_path='' as $$
 select aroeira_private.is_allowed() and coalesce(p_token ~ '^[0-9a-f]{64}$',false) and exists(
 select 1 from aroeira_private.admin_grants g join auth.sessions s on s.id=g.session_id and s.user_id=g.owner_id
 where g.token_hash=extensions.digest(p_token,'sha256') and g.owner_id=auth.uid() and g.session_id=aroeira_private.admin_session_id() and g.expires_at>statement_timestamp() and (s.not_after is null or s.not_after>statement_timestamp()))
$$;
create function aroeira_private.admin_lock(p_token text) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 delete from aroeira_private.admin_grants where owner_id=auth.uid() and session_id=aroeira_private.admin_session_id() and token_hash=extensions.digest(p_token,'sha256');
 if found then insert into aroeira_private.admin_access_audit(owner_id,session_id,action) values(auth.uid(),aroeira_private.admin_session_id(),'lock');end if;
 return true;
end$$;
create function aroeira_private.require_admin_if_enrolled() returns void language plpgsql stable security definer set search_path='' as $$
begin
 if not aroeira_private.is_allowed() or aroeira_private.pin_enrolled() then raise exception 'Área administrativa bloqueada' using errcode='42501';end if;
end$$;
-- Staff need the open job and a short checkout window, not historical financial data.
create function aroeira_private.operator_order_visible(p_status integer,p_payload jsonb) returns boolean language sql stable security invoker set search_path='' as $$
 select p_status<3 or (p_status=3 and (p_payload->>'delivery')::bigint>=floor(extract(epoch from statement_timestamp()-interval '30 minutes')*1000)::bigint)
$$;
create function aroeira_private.operator_order_access(p_id text) returns boolean language sql stable security definer set search_path='' as $$
 select aroeira_private.is_allowed() and exists(select 1 from public.service_orders o where o.owner_id=auth.uid() and o.id=p_id and (not aroeira_private.pin_enrolled() or aroeira_private.operator_order_visible(o.status,o.payload)))
$$;
create policy operator_order_scope on public.service_orders as restrictive for select to authenticated using (not (select aroeira_private.pin_enrolled()) or aroeira_private.operator_order_visible(status,payload));
create policy operator_order_scope on public.order_numbers as restrictive for select to authenticated using (aroeira_private.operator_order_access(order_id));
create policy operator_order_scope on public.order_service_catalog_links as restrictive for select to authenticated using (aroeira_private.operator_order_access(order_id));
create policy operator_order_scope on public.order_communications as restrictive for select to authenticated using (aroeira_private.operator_order_access(order_id));
create policy operator_order_scope on public.order_documents as restrictive for select to authenticated using (aroeira_private.operator_order_access(order_id));
create policy operator_order_scope on public.inspection_drafts as restrictive for select to authenticated using (aroeira_private.operator_order_access(order_id));
create policy operator_order_scope on public.order_photo_refs as restrictive for select to authenticated using (aroeira_private.operator_order_access(order_id));
alter function aroeira_private.catalog_command(uuid,bigint,jsonb) rename to catalog_command_base;
revoke execute on function aroeira_private.catalog_command_base(uuid,bigint,jsonb) from public,anon,authenticated;
create function aroeira_private.catalog_command(p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
begin perform aroeira_private.require_admin_if_enrolled(); return aroeira_private.catalog_command_base(p_id,p_revision,p_fields);end$$;
revoke execute on function aroeira_private.catalog_command(uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.catalog_command(uuid,bigint,jsonb) to authenticated;
create or replace function public.aroeira_catalog_command(p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.catalog_command(p_id,p_revision,p_fields)$$;
revoke execute on function public.aroeira_catalog_command(uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_catalog_command(uuid,bigint,jsonb) to authenticated;
alter function aroeira_private.company_command(bigint,jsonb) rename to company_command_base;
revoke execute on function aroeira_private.company_command_base(bigint,jsonb) from public,anon,authenticated;
create function aroeira_private.company_command(p_revision bigint,p_fields jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
begin perform aroeira_private.require_admin_if_enrolled(); return aroeira_private.company_command_base(p_revision,p_fields);end$$;
revoke execute on function aroeira_private.company_command(bigint,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.company_command(bigint,jsonb) to authenticated;
create or replace function public.aroeira_company_command(p_revision bigint,p_fields jsonb) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.company_command(p_revision,p_fields)$$;
revoke execute on function public.aroeira_company_command(bigint,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_company_command(bigint,jsonb) to authenticated;
alter function aroeira_private.merge_customers(uuid,bigint,uuid,bigint) rename to merge_customers_base;
revoke execute on function aroeira_private.merge_customers_base(uuid,bigint,uuid,bigint) from public,anon,authenticated;
create function aroeira_private.merge_customers(p_source uuid,p_source_revision bigint,p_target uuid,p_target_revision bigint) returns jsonb language plpgsql security definer set search_path='' as $$
begin perform aroeira_private.require_admin_if_enrolled(); return aroeira_private.merge_customers_base(p_source,p_source_revision,p_target,p_target_revision);end$$;
revoke execute on function aroeira_private.merge_customers(uuid,bigint,uuid,bigint) from public,anon,authenticated;
grant execute on function aroeira_private.merge_customers(uuid,bigint,uuid,bigint) to authenticated;
create or replace function public.aroeira_merge_customers(p_source uuid,p_source_revision bigint,p_target uuid,p_target_revision bigint) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.merge_customers(p_source,p_source_revision,p_target,p_target_revision)$$;
revoke execute on function public.aroeira_merge_customers(uuid,bigint,uuid,bigint) from public,anon,authenticated;
grant execute on function public.aroeira_merge_customers(uuid,bigint,uuid,bigint) to authenticated;
alter function aroeira_private.registry_command(text,uuid,bigint,jsonb) rename to registry_command_base;
revoke execute on function aroeira_private.registry_command_base(text,uuid,bigint,jsonb) from public,anon,authenticated;
create function aroeira_private.registry_command(p_entity text,p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
begin if p_id is not null then perform aroeira_private.require_admin_if_enrolled();end if; return aroeira_private.registry_command_base(p_entity,p_id,p_revision,p_fields);end$$;
revoke execute on function aroeira_private.registry_command(text,uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.registry_command(text,uuid,bigint,jsonb) to authenticated;
create or replace function public.aroeira_registry_command(p_entity text,p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.registry_command(p_entity,p_id,p_revision,p_fields)$$;
revoke execute on function public.aroeira_registry_command(text,uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_registry_command(text,uuid,bigint,jsonb) to authenticated;
alter function aroeira_private.smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) rename to smart_order_command_base;
revoke execute on function aroeira_private.smart_order_command_base(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) from public,anon,authenticated;
create function aroeira_private.smart_order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb,p_vehicle_id uuid,p_vehicle_revision bigint,p_customer_id uuid,p_customer_revision bigint,p_register boolean,p_catalog_ids jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
begin if p_action is distinct from 'create' and not aroeira_private.operator_order_access(p_id) then raise exception 'Ordem administrativa' using errcode='42501';end if; return aroeira_private.smart_order_command_base(p_id,p_action,p_revision,p_fields,p_vehicle_id,p_vehicle_revision,p_customer_id,p_customer_revision,p_register,p_catalog_ids);end$$;
revoke execute on function aroeira_private.smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) to authenticated;
create or replace function public.aroeira_smart_order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb,p_vehicle_id uuid,p_vehicle_revision bigint,p_customer_id uuid,p_customer_revision bigint,p_register boolean,p_catalog_ids jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare r jsonb;n text;begin r:=aroeira_private.smart_order_command(p_id,p_action,p_revision,p_fields,p_vehicle_id,p_vehicle_revision,p_customer_id,p_customer_revision,p_register,p_catalog_ids);select number into n from public.order_numbers where owner_id=auth.uid() and order_id=p_id;return r||jsonb_build_object('order_number',n);end$$;
revoke execute on function public.aroeira_smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) to authenticated;
alter function aroeira_private.communication_command(text,text,boolean,bigint,text,text,text) rename to communication_command_base;
revoke execute on function aroeira_private.communication_command_base(text,text,boolean,bigint,text,text,text) from public,anon,authenticated;
create function aroeira_private.communication_command(p_order_id text,p_kind text,p_confirmed boolean,p_revision bigint,p_phone text,p_client text,p_plate text) returns jsonb language plpgsql security definer set search_path='' as $$
begin if not aroeira_private.operator_order_access(p_order_id) then raise exception 'Ordem administrativa' using errcode='42501';end if; return aroeira_private.communication_command_base(p_order_id,p_kind,p_confirmed,p_revision,p_phone,p_client,p_plate);end$$;
revoke execute on function aroeira_private.communication_command(text,text,boolean,bigint,text,text,text) from public,anon,authenticated;
grant execute on function aroeira_private.communication_command(text,text,boolean,bigint,text,text,text) to authenticated;
create or replace function public.aroeira_communication_command(p_order_id text,p_kind text,p_confirmed boolean,p_revision bigint,p_phone text,p_client text,p_plate text) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.communication_command(p_order_id,p_kind,p_confirmed,p_revision,p_phone,p_client,p_plate)$$;
revoke execute on function public.aroeira_communication_command(text,text,boolean,bigint,text,text,text) from public,anon,authenticated;
grant execute on function public.aroeira_communication_command(text,text,boolean,bigint,text,text,text) to authenticated;
alter function aroeira_private.issue_order_document(text,bigint) rename to issue_order_document_base;
revoke execute on function aroeira_private.issue_order_document_base(text,bigint) from public,anon,authenticated;
create function aroeira_private.issue_order_document(p_id text,p_revision bigint) returns jsonb language plpgsql security definer set search_path='' as $$
begin if not aroeira_private.operator_order_access(p_id) then raise exception 'Ordem administrativa' using errcode='42501';end if; return aroeira_private.issue_order_document_base(p_id,p_revision);end$$;
revoke execute on function aroeira_private.issue_order_document(text,bigint) from public,anon,authenticated;
grant execute on function aroeira_private.issue_order_document(text,bigint) to authenticated;
create or replace function public.aroeira_issue_order_document(p_id text,p_revision bigint) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.issue_order_document(p_id,p_revision)$$;
revoke execute on function public.aroeira_issue_order_document(text,bigint) from public,anon,authenticated;
grant execute on function public.aroeira_issue_order_document(text,bigint) to authenticated;
create function aroeira_private.admin_request(p_token text,p_operation text,p_args jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;n text;
begin
 if not aroeira_private.admin_valid(p_token) then raise exception 'Sessão administrativa expirada ou bloqueada' using errcode='42501';end if;
 if jsonb_typeof(p_args) is distinct from 'object' or octet_length(p_args::text)>65536 then raise exception 'Dados inválidos' using errcode='23514';end if;
 case p_operation
 when 'orders' then
  select coalesce(jsonb_agg(q.row order by q.id),'[]'::jsonb) into r from (
   select o.id,jsonb_build_object('id',o.id,'payload',o.payload,'revision',o.revision,'customer_id',o.customer_id,'vehicle_id',o.vehicle_id,'order_number',num.number,'order_service_catalog_links',(select coalesce(jsonb_agg(jsonb_build_object('line_position',l.line_position,'service_id',l.service_id) order by l.line_position),'[]'::jsonb) from public.order_service_catalog_links l where l.owner_id=actor and l.order_id=o.id)) row
   from public.service_orders o left join public.order_numbers num on num.owner_id=o.owner_id and num.order_id=o.id where o.owner_id=actor and (p_args->>'after' is null or o.id>p_args->>'after') order by o.id limit 500) q;
 when 'communications' then
  select coalesce(jsonb_agg(to_jsonb(q)-'owner_id' order by q.order_id,q.kind),'[]'::jsonb) into r from (select * from public.order_communications where owner_id=actor and (p_args->>'after_id' is null or (order_id,kind)>(p_args->>'after_id',p_args->>'after_kind')) order by order_id,kind limit 500) q;
 when 'documents' then
  select coalesce(jsonb_agg(to_jsonb(q)-'owner_id' order by q.version desc),'[]'::jsonb) into r from (select * from public.order_documents where owner_id=actor and order_id=p_args->>'id' and (p_args->>'before' is null or version<(p_args->>'before')::int) order by version desc limit 100) q;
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
revoke execute on function aroeira_private.admin_session_id() from public,anon,authenticated;
revoke execute on function aroeira_private.pin_enrolled() from public,anon,authenticated;
revoke execute on function aroeira_private.admin_status() from public,anon,authenticated;
revoke execute on function aroeira_private.admin_pin_command(text,boolean) from public,anon,authenticated;
revoke execute on function aroeira_private.admin_valid(text) from public,anon,authenticated;
revoke execute on function aroeira_private.admin_lock(text) from public,anon,authenticated;
revoke execute on function aroeira_private.require_admin_if_enrolled() from public,anon,authenticated;
revoke execute on function aroeira_private.operator_order_visible(integer,jsonb) from public,anon,authenticated;
revoke execute on function aroeira_private.operator_order_access(text) from public,anon,authenticated;
revoke execute on function aroeira_private.admin_request(text,text,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.pin_enrolled() to authenticated;
grant execute on function aroeira_private.admin_status() to authenticated;
grant execute on function aroeira_private.admin_pin_command(text,boolean) to authenticated;
grant execute on function aroeira_private.admin_lock(text) to authenticated;
grant execute on function aroeira_private.operator_order_visible(integer,jsonb) to authenticated;
grant execute on function aroeira_private.operator_order_access(text) to authenticated;
grant execute on function aroeira_private.admin_request(text,text,jsonb) to authenticated;
create function public.aroeira_admin_status() returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.admin_status()$$;
revoke execute on function public.aroeira_admin_status() from public,anon,authenticated;
grant execute on function public.aroeira_admin_status() to authenticated;
create function public.aroeira_admin_pin_command(p_pin text,p_enroll boolean) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.admin_pin_command(p_pin,p_enroll)$$;
revoke execute on function public.aroeira_admin_pin_command(text,boolean) from public,anon,authenticated;
grant execute on function public.aroeira_admin_pin_command(text,boolean) to authenticated;
create function public.aroeira_admin_lock(p_token text) returns boolean language sql security invoker set search_path='' as $$select aroeira_private.admin_lock(p_token)$$;
revoke execute on function public.aroeira_admin_lock(text) from public,anon,authenticated;
grant execute on function public.aroeira_admin_lock(text) to authenticated;
create function public.aroeira_admin_request(p_token text,p_operation text,p_args jsonb) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.admin_request(p_token,p_operation,p_args)$$;
revoke execute on function public.aroeira_admin_request(text,text,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_admin_request(text,text,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;