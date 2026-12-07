-- Stage 6: employee registry and advances backed by the expense ledger.
begin;
create table aroeira_private.employees(
 owner_id uuid not null references aroeira_private.allowed_accounts(user_id) on delete cascade,
 id uuid not null,name text not null check(length(btrim(name)) between 1 and 160),
 phone text check(length(phone)<=40),email text check(length(email)<=254),address text check(length(address)<=300),
 active boolean not null default true,revision bigint not null default 1,
 primary key(owner_id,id));
alter table aroeira_private.employees enable row level security;
revoke all on aroeira_private.employees from public,anon,authenticated;
alter table aroeira_private.expenses add column employee_id uuid,
 add constraint expenses_employee_fk foreign key(owner_id,employee_id) references aroeira_private.employees(owner_id,id);
create index expenses_employee_idx on aroeira_private.expenses(owner_id,employee_id,expense_date desc,id desc) where employee_id is not null;
create function aroeira_private.employee_list(a jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(q)-'owner_id' order by q.id),'[]'::jsonb) from
 (select * from aroeira_private.employees where owner_id=auth.uid() and (a->>'after' is null or id>(a->>'after')::uuid) order by id limit 100) q
$$;
create function aroeira_private.employee_save(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); k uuid:=(a->>'id')::uuid; rev bigint:=(a->>'revision')::bigint; n text:=btrim(a->>'name'); p text:=nullif(btrim(a->>'phone'),''); em text:=nullif(btrim(a->>'email'),''); addr text:=nullif(btrim(a->>'address'),''); enabled boolean:=(a->>'active')::boolean; e aroeira_private.employees%rowtype;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if k is null or n is null or length(n) not between 1 and 160 or jsonb_typeof(a->'active') is distinct from 'boolean' then raise exception 'Cadastro inválido' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 if rev is null then insert into aroeira_private.employees(owner_id,id,name,phone,email,address,active) values(actor,k,n,p,em,addr,enabled) returning * into e;
 else update aroeira_private.employees set name=n,phone=p,email=em,address=addr,active=enabled,revision=revision+1 where owner_id=actor and id=k and revision=rev returning * into e;
 if not found then raise exception 'Cadastro desatualizado' using errcode='40001';end if;end if;
 return to_jsonb(e)-'owner_id';
end$$;
create function aroeira_private.employee_advances(a jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(q)-'owner_id' order by q.expense_date desc,q.id desc) from
 (select * from aroeira_private.expenses where owner_id=auth.uid() and employee_id=(a->>'employee_id')::uuid and (a->>'before_id' is null or (expense_date,id)<((a->>'before_date')::date,(a->>'before_id')::uuid)) order by expense_date desc,id desc limit 100) q),'[]'::jsonb),
 'total_cents',(select coalesce(sum(amount_cents),0)::text from aroeira_private.expenses where owner_id=auth.uid() and employee_id=(a->>'employee_id')::uuid and not voided))
$$;
create function aroeira_private.employee_advance_save(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); eid uuid:=(a->>'employee_id')::uuid; k uuid:=(a->>'id')::uuid; emp aroeira_private.employees%rowtype; existing aroeira_private.expenses%rowtype; cat uuid; r jsonb;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if eid is null or k is null then raise exception 'Dados inválidos' using errcode='23514';end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text,71824));
 select * into existing from aroeira_private.expenses where owner_id=actor and id=k;
 if found and existing.employee_id is distinct from eid then raise exception 'Identificador já utilizado' using errcode='23514';end if;
 select * into emp from aroeira_private.employees where owner_id=actor and id=eid for share;
 if not found or (not emp.active and existing.id is null) then raise exception 'Funcionário indisponível' using errcode='23514';end if;
 if existing.id is null then
 select id into cat from aroeira_private.expense_categories where owner_id=actor and lower(btrim(name))='vales e adiantamentos' and active;
 if cat is null then raise exception 'Cadastre ou ative a categoria Vales e adiantamentos' using errcode='23514';end if;
 else cat:=existing.category_id;end if;
 r:=aroeira_private.expense_save(jsonb_build_object('id',k,'revision',a->'revision','category_id',cat,'description',case when existing.id is null then 'Vale / adiantamento - '||emp.name else existing.description end,'notes',a->'notes','amount_cents',a->'amount_cents','expense_date',a->'expense_date','impacts_cash',true,'voided',a->'voided'));
 update aroeira_private.expenses set employee_id=eid where owner_id=actor and id=k and employee_id is null;
 return r||jsonb_build_object('employee_id',eid);
end$$;
revoke execute on function aroeira_private.employee_list(jsonb),aroeira_private.employee_save(jsonb),aroeira_private.employee_advances(jsonb),aroeira_private.employee_advance_save(jsonb) from public,anon,authenticated;
create or replace function aroeira_private.admin_request(p_token text,p_operation text,p_args jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;n text;
begin
 if not aroeira_private.admin_valid(p_token) then raise exception 'Sessão administrativa expirada ou bloqueada' using errcode='42501';end if;
 if jsonb_typeof(p_args) is distinct from 'object' or octet_length(p_args::text)>(case when p_operation='product_save' then 230000 else 65536 end) then raise exception 'Dados inválidos' using errcode='23514';end if;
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
 when 'expense_save' then
  if exists(select 1 from aroeira_private.expenses where owner_id=actor and id=(p_args->>'id')::uuid and employee_id is not null) then raise exception 'Edite o vale no cadastro do funcionário' using errcode='23514';end if;
  r:=aroeira_private.expense_save(p_args);
 when 'expense_summary' then r:=aroeira_private.expense_summary(p_args);
 when 'employees' then r:=aroeira_private.employee_list(p_args);
 when 'employee_save' then r:=aroeira_private.employee_save(p_args);
 when 'employee_advances' then r:=aroeira_private.employee_advances(p_args);
 when 'employee_advance_save' then r:=aroeira_private.employee_advance_save(p_args);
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
