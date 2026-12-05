-- Stage 5: operational expenses. Apply after schema 13.
begin;
create table aroeira_private.expense_categories(
 owner_id uuid not null references aroeira_private.allowed_accounts(user_id) on delete cascade,
 id uuid not null, name text not null check(length(btrim(name)) between 1 and 80),
 active boolean not null default true, revision bigint not null default 1,
 primary key(owner_id,id));
create unique index expense_category_name on aroeira_private.expense_categories(owner_id,lower(btrim(name)));
create table aroeira_private.expenses(
 owner_id uuid not null, id uuid not null, category_id uuid not null,
 category_name text not null, description text not null check(length(btrim(description)) between 1 and 200),
 notes text check(length(notes)<=1000), amount_cents bigint not null check(amount_cents between 1 and 1000000000),
 expense_date date not null check(expense_date between date '2000-01-01' and date '2100-12-31'),
 impacts_cash boolean not null, voided boolean not null default false,
 revision bigint not null default 1, updated_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,id), foreign key(owner_id,category_id) references aroeira_private.expense_categories(owner_id,id));
create index expenses_period on aroeira_private.expenses(owner_id,expense_date desc,id desc);
create table aroeira_private.expense_audit(
 owner_id uuid not null, id bigint generated always as identity primary key, expense_id uuid not null,
 before_row jsonb, after_row jsonb not null, occurred_at timestamptz not null default clock_timestamp());
alter table aroeira_private.expense_categories enable row level security;
alter table aroeira_private.expenses enable row level security;
alter table aroeira_private.expense_audit enable row level security;
revoke all on aroeira_private.expense_categories,aroeira_private.expenses,aroeira_private.expense_audit from public,anon,authenticated;
create function aroeira_private.expense_categories() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(c)-'owner_id' order by c.name),'[]'::jsonb) from aroeira_private.expense_categories c where owner_id=auth.uid()
$$;
create function aroeira_private.expense_category_save(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); k uuid:=(a->>'id')::uuid; rev bigint:=(a->>'revision')::bigint; n text:=btrim(a->>'name'); enabled boolean:=(a->>'active')::boolean; c aroeira_private.expense_categories%rowtype;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if k is null or n is null or length(n) not between 1 and 80 or jsonb_typeof(a->'active') is distinct from 'boolean' then raise exception 'Categoria inválida' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 if rev is null then insert into aroeira_private.expense_categories(owner_id,id,name,active) values(actor,k,n,enabled) returning * into c;
 else update aroeira_private.expense_categories set name=n,active=enabled,revision=revision+1 where owner_id=actor and id=k and revision=rev returning * into c;
 if not found then raise exception 'Categoria desatualizada' using errcode='40001';end if;end if;
 return to_jsonb(c)-'owner_id';
end$$;
create function aroeira_private.expense_list(a jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(q)-'owner_id' order by q.expense_date desc,q.id desc),'[]'::jsonb) from (
 select * from aroeira_private.expenses where owner_id=auth.uid() and expense_date between (a->>'from')::date and (a->>'to')::date
 and (a->>'category_id' is null or category_id=(a->>'category_id')::uuid)
 and (a->>'before_id' is null or (expense_date,id)<((a->>'before_date')::date,(a->>'before_id')::uuid))
 order by expense_date desc,id desc limit 100) q
$$;
create function aroeira_private.expense_summary(a jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('total_cents',coalesce(sum(amount_cents),0)::text,'cash_cents',coalesce(sum(amount_cents) filter(where impacts_cash),0)::text,'count',count(*))
 from aroeira_private.expenses where owner_id=auth.uid() and not voided and expense_date between (a->>'from')::date and (a->>'to')::date
 and (a->>'category_id' is null or category_id=(a->>'category_id')::uuid)
$$;
create function aroeira_private.expense_save(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); k uuid:=(a->>'id')::uuid; rev bigint:=(a->>'revision')::bigint; cat uuid:=(a->>'category_id')::uuid; c aroeira_private.expense_categories%rowtype; e aroeira_private.expenses%rowtype; previous aroeira_private.expenses%rowtype;
 d text:=btrim(a->>'description'); note text:=nullif(btrim(a->>'notes'),''); cents bigint; dt date:=(a->>'expense_date')::date; cash boolean:=(a->>'impacts_cash')::boolean; cancel boolean:=(a->>'voided')::boolean;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if k is null or cat is null or d is null or length(d) not between 1 and 200 or coalesce(length(note),0)>1000 or dt is null or dt not between date '2000-01-01' and (clock_timestamp() at time zone 'America/Sao_Paulo')::date
 or jsonb_typeof(a->'amount_cents') is distinct from 'number' or a->>'amount_cents' !~ '^[0-9]{1,10}$' or jsonb_typeof(a->'impacts_cash') is distinct from 'boolean' or jsonb_typeof(a->'voided') is distinct from 'boolean' then raise exception 'Despesa inválida' using errcode='23514';end if;
 cents:=(a->>'amount_cents')::bigint;if cents not between 1 and 1000000000 then raise exception 'Valor inválido' using errcode='23514';end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text,71824));
 select * into previous from aroeira_private.expenses where owner_id=actor and id=k for update;
 if found then
 if previous.category_id=cat and previous.description=d and previous.notes is not distinct from note and previous.amount_cents=cents and previous.expense_date=dt and previous.impacts_cash=cash and previous.voided=cancel and previous.revision=coalesce(rev,0)+1 then return to_jsonb(previous)-'owner_id';end if;
 if rev is null or previous.revision<>rev or previous.voided then raise exception 'Despesa desatualizada ou cancelada' using errcode='40001';end if;
 else if rev is not null or cancel then raise exception 'Despesa inválida' using errcode='23514';end if;end if;
 select * into c from aroeira_private.expense_categories where owner_id=actor and id=cat for share;
 if not found or (not c.active and previous.category_id is distinct from cat) then raise exception 'Categoria indisponível' using errcode='23514';end if;
 if cancel and (previous.category_id<>cat or previous.description<>d or previous.notes is distinct from note or previous.amount_cents<>cents or previous.expense_date<>dt or previous.impacts_cash<>cash) then raise exception 'Cancelamento deve preservar os dados' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 if rev is null then insert into aroeira_private.expenses(owner_id,id,category_id,category_name,description,notes,amount_cents,expense_date,impacts_cash) values(actor,k,cat,c.name,d,note,cents,dt,cash) returning * into e;
 else update aroeira_private.expenses set category_id=cat,category_name=case when previous.category_id=cat then previous.category_name else c.name end,description=d,notes=note,amount_cents=cents,expense_date=dt,impacts_cash=cash,voided=cancel,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=k returning * into e;end if;
 insert into aroeira_private.expense_audit(owner_id,expense_id,before_row,after_row) values(actor,k,case when rev is null then null else to_jsonb(previous)-'owner_id' end,to_jsonb(e)-'owner_id');
 return to_jsonb(e)-'owner_id';
end$$;
revoke execute on function aroeira_private.expense_categories(),aroeira_private.expense_category_save(jsonb),aroeira_private.expense_list(jsonb),aroeira_private.expense_summary(jsonb),aroeira_private.expense_save(jsonb) from public,anon,authenticated;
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
 when 'expense_save' then r:=aroeira_private.expense_save(p_args);
 when 'expense_summary' then r:=aroeira_private.expense_summary(p_args);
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
