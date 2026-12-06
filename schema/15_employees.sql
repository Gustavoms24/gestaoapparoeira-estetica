-- Stage 6: private employee records, documents and advances.
begin;
create table aroeira_private.employees(
 owner_id uuid not null references aroeira_private.allowed_accounts(user_id) on delete cascade,
 id uuid not null, name text not null check(length(btrim(name)) between 1 and 160),
 phone text check(length(phone)<=40), email text check(length(email)<=254), address text check(length(address)<=300),
 intended_role text not null check(intended_role in ('operator','admin')),
 active boolean not null default true, revision bigint not null default 1,
 primary key(owner_id,id));
create table aroeira_private.employee_documents(
 owner_id uuid not null, id uuid not null, employee_id uuid not null, name text not null check(length(name) between 1 and 160),
 mime text not null check(mime in ('application/pdf','image/jpeg','image/png')),
 contents bytea not null check(octet_length(contents) between 5 and 1048576),
 created_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,id),foreign key(owner_id,employee_id) references aroeira_private.employees(owner_id,id));
create table aroeira_private.employee_advances(
 owner_id uuid not null, expense_id uuid not null, employee_id uuid not null,
 primary key(owner_id,expense_id),
 foreign key(owner_id,expense_id) references aroeira_private.expenses(owner_id,id),
 foreign key(owner_id,employee_id) references aroeira_private.employees(owner_id,id));
create index employee_advance_employee on aroeira_private.employee_advances(owner_id,employee_id);
create index employee_document_employee on aroeira_private.employee_documents(owner_id,employee_id);
alter table aroeira_private.employees enable row level security;
alter table aroeira_private.employee_documents enable row level security;
alter table aroeira_private.employee_advances enable row level security;
revoke all on aroeira_private.employees,aroeira_private.employee_documents,aroeira_private.employee_advances from public,anon,authenticated;
create function aroeira_private.employee_list() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(e)-'owner_id' order by e.name),'[]'::jsonb) from aroeira_private.employees e where e.owner_id=auth.uid()
$$;
create function aroeira_private.employee_save(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); k uuid:=(a->>'id')::uuid; rev bigint:=(a->>'revision')::bigint; n text:=btrim(a->>'name'); e aroeira_private.employees%rowtype;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if k is null or n is null or length(n) not between 1 and 160 or coalesce(a->>'intended_role','') not in ('operator','admin') or jsonb_typeof(a->'active') is distinct from 'boolean' then raise exception 'Funcionário inválido' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 if rev is null then insert into aroeira_private.employees(owner_id,id,name,phone,email,address,intended_role,active) values(actor,k,n,nullif(btrim(a->>'phone'),''),nullif(btrim(a->>'email'),''),nullif(btrim(a->>'address'),''),a->>'intended_role',(a->>'active')::boolean) returning * into e;
 else update aroeira_private.employees set name=n,phone=nullif(btrim(a->>'phone'),''),email=nullif(btrim(a->>'email'),''),address=nullif(btrim(a->>'address'),''),intended_role=a->>'intended_role',active=(a->>'active')::boolean,revision=revision+1 where owner_id=actor and id=k and revision=rev returning * into e;
 if not found then raise exception 'Cadastro desatualizado' using errcode='40001';end if;end if;
 return to_jsonb(e)-'owner_id';
end$$;
create function aroeira_private.employee_history(a jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('advances',coalesce((select jsonb_agg(to_jsonb(e)-'owner_id' order by e.expense_date desc,e.id) from aroeira_private.employee_advances l join aroeira_private.expenses e on (e.owner_id,e.id)=(l.owner_id,l.expense_id) where l.owner_id=auth.uid() and l.employee_id=(a->>'employee_id')::uuid),'[]'::jsonb),
 'documents',coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'name',d.name,'mime',d.mime,'created_at',d.created_at) order by d.created_at desc) from aroeira_private.employee_documents d where d.owner_id=auth.uid() and d.employee_id=(a->>'employee_id')::uuid),'[]'::jsonb))
$$;
create function aroeira_private.employee_advance(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); employee uuid:=(a->>'employee_id')::uuid; k uuid:=(a->>'id')::uuid; existing uuid; result jsonb; emp aroeira_private.employees%rowtype;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text,71824));
 select * into emp from aroeira_private.employees where owner_id=actor and id=employee for share;
 if not found then raise exception 'Funcionário indisponível' using errcode='23514';end if;
 select employee_id into existing from aroeira_private.employee_advances where owner_id=actor and expense_id=k;
 if found and existing<>employee then raise exception 'Identificador já utilizado' using errcode='23514';end if;
 if existing is null and (not emp.active or exists(select 1 from aroeira_private.expenses where owner_id=actor and id=k)) then raise exception 'Funcionário inativo ou lançamento existente' using errcode='23514';end if;
 result:=aroeira_private.expense_save((a-'employee_id')||jsonb_build_object('revision',null,'impacts_cash',true,'voided',false,'expense_kind','operating'));
 insert into aroeira_private.employee_advances(owner_id,expense_id,employee_id) values(actor,k,employee) on conflict do nothing;
 return result;
end$$;
create function aroeira_private.employee_document_save(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); employee uuid:=(a->>'employee_id')::uuid; k uuid:=(a->>'id')::uuid; n text:=btrim(a->>'name'); m text:=a->>'mime'; b bytea; saved aroeira_private.employee_documents%rowtype;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if k is null or n is null or length(n) not between 1 and 160 or coalesce(m,'') not in ('application/pdf','image/jpeg','image/png') or a->>'contents' is null or length(a->>'contents')>1398104 then raise exception 'Documento inválido' using errcode='23514';end if;
 b:=decode(a->>'contents','base64');
 if octet_length(b) not between 5 and 1048576 or not (case m when 'application/pdf' then substring(b from 1 for 5)=decode('255044462d','hex') when 'image/jpeg' then substring(b from 1 for 3)=decode('ffd8ff','hex') else substring(b from 1 for 8)=decode('89504e470d0a1a0a','hex') end) then raise exception 'Formato inválido' using errcode='23514';end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text,71825));
 select * into saved from aroeira_private.employee_documents where owner_id=actor and id=k;
 if found then
  if saved.employee_id=employee and saved.name=n and saved.mime=m and saved.contents=b then return jsonb_build_object('id',k);end if;
  raise exception 'Identificador de documento já utilizado' using errcode='23514';
 end if;
 perform 1 from aroeira_private.employees where owner_id=actor and id=employee and active for share;
 if not found then raise exception 'Funcionário indisponível' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 insert into aroeira_private.employee_documents(owner_id,id,employee_id,name,mime,contents) values(actor,k,employee,n,m,b);
 return jsonb_build_object('id',k);
end$$;
create function aroeira_private.employee_document(a jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('name',name,'mime',mime,'contents',replace(encode(contents,'base64'),E'\n','')) from aroeira_private.employee_documents where owner_id=auth.uid() and id=(a->>'id')::uuid
$$;
revoke execute on function aroeira_private.employee_list(),aroeira_private.employee_save(jsonb),aroeira_private.employee_history(jsonb),aroeira_private.employee_advance(jsonb),aroeira_private.employee_document_save(jsonb),aroeira_private.employee_document(jsonb) from public,anon,authenticated;
create or replace function aroeira_private.admin_request(p_token text,p_operation text,p_args jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;n text;
begin
 if not aroeira_private.admin_valid(p_token) then raise exception 'Sessão administrativa expirada ou bloqueada' using errcode='42501';end if;
 if jsonb_typeof(p_args) is distinct from 'object' or octet_length(p_args::text)>(case when p_operation='employee_document_save' then 1450000 when p_operation='product_save' then 230000 else 65536 end) then raise exception 'Dados inválidos' using errcode='23514';end if;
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
 when 'employee_save' then r:=aroeira_private.employee_save(p_args);
 when 'employee_history' then r:=aroeira_private.employee_history(p_args);
 when 'employee_advance' then r:=aroeira_private.employee_advance(p_args);
 when 'employee_document_save' then r:=aroeira_private.employee_document_save(p_args);
 when 'employee_document' then r:=aroeira_private.employee_document(p_args);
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
