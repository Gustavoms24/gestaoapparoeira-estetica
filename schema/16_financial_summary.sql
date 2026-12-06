-- Stage 7: actual receipt dates from activation onward; preserve undated legacy balances.
begin;
alter table aroeira_private.expenses add column expense_kind text not null default 'operating' check(expense_kind in ('operating','inventory_purchase'));
create or replace function aroeira_private.expense_save(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); k uuid:=(a->>'id')::uuid; rev bigint:=(a->>'revision')::bigint; cat uuid:=(a->>'category_id')::uuid; c aroeira_private.expense_categories%rowtype; e aroeira_private.expenses%rowtype; previous aroeira_private.expenses%rowtype;
 d text:=btrim(a->>'description'); note text:=nullif(btrim(a->>'notes'),''); cents bigint; kind text; dt date:=(a->>'expense_date')::date; cash boolean:=(a->>'impacts_cash')::boolean; cancel boolean:=(a->>'voided')::boolean;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if k is null or cat is null or d is null or length(d) not between 1 and 200 or coalesce(length(note),0)>1000 or dt is null or dt not between date '2000-01-01' and (clock_timestamp() at time zone 'America/Sao_Paulo')::date
 or jsonb_typeof(a->'amount_cents') is distinct from 'number' or a->>'amount_cents' !~ '^[0-9]{1,10}$' or jsonb_typeof(a->'impacts_cash') is distinct from 'boolean' or jsonb_typeof(a->'voided') is distinct from 'boolean' then raise exception 'Despesa inválida' using errcode='23514';end if;
 cents:=(a->>'amount_cents')::bigint;if cents not between 1 and 1000000000 then raise exception 'Valor inválido' using errcode='23514';end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text,71824));
 select * into previous from aroeira_private.expenses where owner_id=actor and id=k for update;
 kind:=coalesce(a->>'expense_kind',previous.expense_kind,'operating');
 if kind not in ('operating','inventory_purchase') or (kind<>'operating' and exists(select 1 from aroeira_private.employee_advances where owner_id=actor and expense_id=k)) then raise exception 'Classificação inválida' using errcode='23514';end if;
 if found then
 if previous.expense_kind=kind and previous.category_id=cat and previous.description=d and previous.notes is not distinct from note and previous.amount_cents=cents and previous.expense_date=dt and previous.impacts_cash=cash and previous.voided=cancel and previous.revision=coalesce(rev,0)+1 then return to_jsonb(previous)-'owner_id';end if;
 if rev is null or previous.revision<>rev or previous.voided then raise exception 'Despesa desatualizada ou cancelada' using errcode='40001';end if;
 else if rev is not null or cancel then raise exception 'Despesa inválida' using errcode='23514';end if;end if;
 select * into c from aroeira_private.expense_categories where owner_id=actor and id=cat for share;
 if not found or (not c.active and previous.category_id is distinct from cat) then raise exception 'Categoria indisponível' using errcode='23514';end if;
 if cancel and (previous.category_id<>cat or previous.description<>d or previous.notes is distinct from note or previous.amount_cents<>cents or previous.expense_date<>dt or previous.impacts_cash<>cash or previous.expense_kind<>kind) then raise exception 'Cancelamento deve preservar os dados' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 if rev is null then insert into aroeira_private.expenses(owner_id,id,category_id,category_name,description,notes,amount_cents,expense_date,impacts_cash,expense_kind) values(actor,k,cat,c.name,d,note,cents,dt,cash,kind) returning * into e;
 else update aroeira_private.expenses set category_id=cat,category_name=case when previous.category_id=cat then previous.category_name else c.name end,description=d,notes=note,amount_cents=cents,expense_date=dt,impacts_cash=cash,expense_kind=kind,voided=cancel,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=k returning * into e;end if;
 insert into aroeira_private.expense_audit(owner_id,expense_id,before_row,after_row) values(actor,k,case when rev is null then null else to_jsonb(previous)-'owner_id' end,to_jsonb(e)-'owner_id');
 return to_jsonb(e)-'owner_id';
end$$;
create table aroeira_private.service_receipts(
 owner_id uuid not null, order_id text not null, revision bigint not null,
 amount_cents bigint not null check(amount_cents>0), received_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,order_id,revision));
create index service_receipts_period on aroeira_private.service_receipts(owner_id,received_at);
alter table aroeira_private.service_receipts enable row level security;
revoke all on aroeira_private.service_receipts from public,anon,authenticated;
create function aroeira_private.record_service_receipt() returns trigger language plpgsql security definer set search_path='' as $$
declare delta bigint;
begin
 delta:=coalesce((new.payload->>'paid')::bigint,0)-coalesce((old.payload->>'paid')::bigint,0);
 if delta>0 then insert into aroeira_private.service_receipts(owner_id,order_id,revision,amount_cents) values(new.owner_id,new.id,new.revision,delta);end if;
 return new;
end$$;
revoke execute on function aroeira_private.record_service_receipt() from public,anon,authenticated;
create trigger capture_service_receipt after update on public.service_orders for each row execute function aroeira_private.record_service_receipt();
create function aroeira_private.finance_summary(a jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 with period as (select (a->>'from')::date lo,(a->>'to')::date hi),
 orders as (select id,payload,(payload->>'cents')::bigint cents,coalesce((payload->>'paid')::bigint,0) paid from public.service_orders where owner_id=auth.uid()),
 delivered as (select o.* from orders o,period p where o.payload->>'status'='3' and (to_timestamp((o.payload->>'delivery')::double precision/1000) at time zone 'America/Sao_Paulo')::date between p.lo and p.hi),
 lines as (select i->>'name' name,(i->>'cents')::bigint amount from delivered d cross join lateral jsonb_array_elements(case when jsonb_typeof(d.payload->'items')='array' and jsonb_array_length(d.payload->'items')>0 then d.payload->'items' else jsonb_build_array(jsonb_build_object('name',d.payload->>'service','cents',d.cents)) end) i),
 services as (select name,count(*) qty,sum(amount)::text amount_cents from lines group by name),
 sales as (select m.* from aroeira_private.stock_movements m,period p where m.owner_id=auth.uid() and m.kind='sale' and (m.occurred_at at time zone 'America/Sao_Paulo')::date between p.lo and p.hi),
 products as (select product_id,product_name name,sum(quantity) qty,sum(total_sale_cents)::text amount_cents,sum(total_cost_cents)::text cost_cents,count(*) filter(where total_cost_cents is null) unknown_cost from sales group by product_id,product_name),
 exp as (select e.*,l.expense_id is not null is_advance from aroeira_private.expenses e left join aroeira_private.employee_advances l on (l.owner_id,l.expense_id)=(e.owner_id,e.id),period p where e.owner_id=auth.uid() and not e.voided and e.expense_date between p.lo and p.hi),
 categories as (select category_name name,sum(amount_cents)::text amount_cents,count(*) qty from exp where not is_advance and expense_kind='operating' group by category_name),
 receipts as (select r.* from aroeira_private.service_receipts r,period p where r.owner_id=auth.uid() and (r.received_at at time zone 'America/Sao_Paulo')::date between p.lo and p.hi),
 recorded as (select coalesce(sum(amount_cents),0) amount from aroeira_private.service_receipts where owner_id=auth.uid())
 select jsonb_build_object(
 'service_billed',coalesce((select sum(cents) from delivered),0)::text,
 'service_received',coalesce((select sum(amount_cents) from receipts),0)::text,
 'legacy_undated',greatest(0,coalesce((select sum(paid) from orders),0)-(select amount from recorded))::text,
 'outstanding',coalesce((select sum(cents-paid) from orders),0)::text,
 'delivered_count',(select count(*) from delivered),
 'product_received',coalesce((select sum(total_sale_cents) from sales),0)::text,
 'product_cost',coalesce((select sum(total_cost_cents) from sales),0)::text,
 'unknown_cost',(select count(*) from sales where total_cost_cents is null),
 'expenses',coalesce((select sum(amount_cents) from exp where not is_advance and expense_kind='operating'),0)::text,
 'inventory_purchases',coalesce((select sum(amount_cents) from exp where not is_advance and expense_kind='inventory_purchase'),0)::text,
 'cash_expenses',coalesce((select sum(amount_cents) from exp where impacts_cash and not is_advance),0)::text,
 'advances',coalesce((select sum(amount_cents) from exp where is_advance),0)::text,
 'cash_advances',coalesce((select sum(amount_cents) from exp where is_advance and impacts_cash),0)::text,
 'services',coalesce((select jsonb_agg(to_jsonb(s) order by (s.amount_cents)::numeric desc,s.name) from services s),'[]'::jsonb),
 'products',coalesce((select jsonb_agg(to_jsonb(p) order by (p.amount_cents)::numeric desc,p.name) from products p),'[]'::jsonb),
 'categories',coalesce((select jsonb_agg(to_jsonb(c) order by (c.amount_cents)::numeric desc,c.name) from categories c),'[]'::jsonb),
 'methods',coalesce((select jsonb_object_agg(payment_method,amount) from (select payment_method,sum(total_sale_cents)::text amount from sales group by payment_method) m),'{}'::jsonb))
$$;
revoke execute on function aroeira_private.finance_summary(jsonb) from public,anon,authenticated;
create function aroeira_private.finance_detail(a jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 with period as (select (a->>'from')::date lo,(a->>'to')::date hi),
 order_rows as (
 select o.id, o.payload, (to_timestamp((o.payload->>'delivery')::double precision/1000) at time zone 'America/Sao_Paulo')::date event_day
 from public.service_orders o where o.owner_id=auth.uid() and o.payload->>'status'='3' and a->>'kind'='service'),
 details as (
 select (o.id||':'||i.pos::text) record_id,o.event_day,coalesce(o.payload->>'model','') title,concat_ws(' · ',o.payload->>'plate',o.payload->>'client') subtitle,(i.line->>'cents')::text amount_cents
 from order_rows o cross join lateral jsonb_array_elements(case when jsonb_typeof(o.payload->'items')='array' and jsonb_array_length(o.payload->'items')>0 then o.payload->'items' else jsonb_build_array(jsonb_build_object('name',o.payload->>'service','cents',o.payload->>'cents')) end) with ordinality i(line,pos)
 where i.line->>'name'=a->>'name'
 union all
 select m.id::text,(m.occurred_at at time zone 'America/Sao_Paulo')::date,m.product_name,concat(m.quantity,' un. · ',m.reason),m.total_sale_cents::text
 from aroeira_private.stock_movements m where m.owner_id=auth.uid() and m.kind='sale' and a->>'kind'='product' and m.product_id=(a->>'product_id')::uuid and m.product_name=a->>'name'
 union all
 select e.id::text,e.expense_date,e.description,coalesce(e.notes,''),e.amount_cents::text from aroeira_private.expenses e
 where e.owner_id=auth.uid() and not e.voided and e.expense_kind='operating' and a->>'kind'='category' and e.category_name=a->>'name'
 and not exists(select 1 from aroeira_private.employee_advances l where (l.owner_id,l.expense_id)=(e.owner_id,e.id))
 )
 select coalesce(jsonb_agg(to_jsonb(q) order by q.event_day desc,q.record_id desc),'[]'::jsonb) from (
 select d.* from details d,period p where d.event_day between p.lo and p.hi
 and (a->>'before_id' is null or (d.event_day,d.record_id)<((a->>'before_date')::date,a->>'before_id'))
 order by d.event_day desc,d.record_id desc limit 50) q
$$;
revoke execute on function aroeira_private.finance_detail(jsonb) from public,anon,authenticated;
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
 when 'finance_detail' then r:=aroeira_private.finance_detail(p_args);
 when 'finance_summary' then r:=aroeira_private.finance_summary(p_args);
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
 or jsonb_typeof(a->'impacts_cash') is distinct from 'boolean' or jsonb_typeof(a->'voided') is distinct from 'boolean' then raise exception 'Despesa inválida' using errcode='23514';end if;
 cents:=(a->>'amount_cents')::bigint;if cents not between 1 and 1000000000 then raise exception 'Valor inválido' using errcode='23514';end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text,71824));
 select * into previous from aroeira_private.expenses where owner_id=actor and id=k for update;
 kind:=coalesce(a->>'expense_kind',previous.expense_kind,'operating');
 if kind not in ('operating','inventory_purchase') or (kind<>'operating' and exists(select 1 from aroeira_private.employee_advances where owner_id=actor and expense_id=k)) then raise exception 'Classificação inválida' using errcode='23514';end if;
 if found then
 if previous.expense_kind=kind and previous.category_id=cat and previous.description=d and previous.notes is not distinct from note and previous.amount_cents=cents and previous.expense_date=dt and previous.impacts_cash=cash and previous.voided=cancel and previous.revision=coalesce(rev,0)+1 then return to_jsonb(previous)-'owner_id';end if;
 if rev is null or previous.revision<>rev or previous.voided then raise exception 'Despesa desatualizada ou cancelada' using errcode='40001';end if;
 else if rev is not null or cancel then raise exception 'Despesa inválida' using errcode='23514';end if;end if;
 select * into c from aroeira_private.expense_categories where owner_id=actor and id=cat for share;
 if not found or (not c.active and previous.category_id is distinct from cat) then raise exception 'Categoria indisponível' using errcode='23514';end if;
 if cancel and (previous.category_id<>cat or previous.description<>d or previous.notes is distinct from note or previous.amount_cents<>cents or previous.expense_date<>dt or previous.impacts_cash<>cash or previous.expense_kind<>kind) then raise exception 'Cancelamento deve preservar os dados' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 if rev is null then insert into aroeira_private.expenses(owner_id,id,category_id,category_name,description,notes,amount_cents,expense_date,impacts_cash,expense_kind) values(actor,k,cat,c.name,d,note,cents,dt,cash,kind) returning * into e;
 else update aroeira_private.expenses set category_id=cat,category_name=case when previous.category_id=cat then previous.category_name else c.name end,description=d,notes=note,amount_cents=cents,expense_date=dt,impacts_cash=cash,expense_kind=kind,voided=cancel,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=k returning * into e;end if;
 insert into aroeira_private.expense_audit(owner_id,expense_id,before_row,after_row) values(actor,k,case when rev is null then null else to_jsonb(previous)-'owner_id' end,to_jsonb(e)-'owner_id');
 return to_jsonb(e)-'owner_id';
end$;

create table aroeira_private.service_receipts(
 owner_id uuid not null, order_id text not null, revision bigint not null,
 amount_cents bigint not null check(amount_cents>0), received_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,order_id,revision));
create index service_receipts_period on aroeira_private.service_receipts(owner_id,received_at);
alter table aroeira_private.service_receipts enable row level security;
revoke all on aroeira_private.service_receipts from public,anon,authenticated;
create function aroeira_private.record_service_receipt() returns trigger language plpgsql security definer set search_path='' as $$
declare delta bigint;
begin
 delta:=coalesce((new.payload->>'paid')::bigint,0)-coalesce((old.payload->>'paid')::bigint,0);
 if delta>0 then insert into aroeira_private.service_receipts(owner_id,order_id,revision,amount_cents) values(new.owner_id,new.id,new.revision,delta);end if;
 return new;
end$$;
revoke execute on function aroeira_private.record_service_receipt() from public,anon,authenticated;
create trigger capture_service_receipt after update on public.service_orders for each row execute function aroeira_private.record_service_receipt();
create function aroeira_private.finance_summary(a jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 with period as (select (a->>'from')::date lo,(a->>'to')::date hi),
 orders as (select id,payload,(payload->>'cents')::bigint cents,coalesce((payload->>'paid')::bigint,0) paid from public.service_orders where owner_id=auth.uid()),
 delivered as (select o.* from orders o,period p where o.payload->>'status'='3' and (to_timestamp((o.payload->>'delivery')::double precision/1000) at time zone 'America/Sao_Paulo')::date between p.lo and p.hi),
 lines as (select i->>'name' name,(i->>'cents')::bigint amount from delivered d cross join lateral jsonb_array_elements(case when jsonb_typeof(d.payload->'items')='array' and jsonb_array_length(d.payload->'items')>0 then d.payload->'items' else jsonb_build_array(jsonb_build_object('name',d.payload->>'service','cents',d.cents)) end) i),
 services as (select name,count(*) qty,sum(amount)::text amount_cents from lines group by name),
 sales as (select m.* from aroeira_private.stock_movements m,period p where m.owner_id=auth.uid() and m.kind='sale' and (m.occurred_at at time zone 'America/Sao_Paulo')::date between p.lo and p.hi),
 products as (select product_id,product_name name,sum(quantity) qty,sum(total_sale_cents)::text amount_cents,sum(total_cost_cents)::text cost_cents,count(*) filter(where total_cost_cents is null) unknown_cost from sales group by product_id,product_name),
 exp as (select e.*,l.expense_id is not null is_advance from aroeira_private.expenses e left join aroeira_private.employee_advances l on (l.owner_id,l.expense_id)=(e.owner_id,e.id),period p where e.owner_id=auth.uid() and not e.voided and e.expense_date between p.lo and p.hi),
 categories as (select category_name name,sum(amount_cents)::text amount_cents,count(*) qty from exp where not is_advance group by category_name),
 receipts as (select r.* from aroeira_private.service_receipts r,period p where r.owner_id=auth.uid() and (r.received_at at time zone 'America/Sao_Paulo')::date between p.lo and p.hi),
 recorded as (select coalesce(sum(amount_cents),0) amount from aroeira_private.service_receipts where owner_id=auth.uid())
 select jsonb_build_object(
 'service_billed',coalesce((select sum(cents) from delivered),0)::text,
 'service_received',coalesce((select sum(amount_cents) from receipts),0)::text,
 'legacy_undated',greatest(0,coalesce((select sum(paid) from orders),0)-(select amount from recorded))::text,
 'outstanding',coalesce((select sum(cents-paid) from orders),0)::text,
 'delivered_count',(select count(*) from delivered),
 'product_received',coalesce((select sum(total_sale_cents) from sales),0)::text,
 'product_cost',coalesce((select sum(total_cost_cents) from sales),0)::text,
 'unknown_cost',(select count(*) from sales where total_cost_cents is null),
 'expenses',coalesce((select sum(amount_cents) from exp where not is_advance),0)::text,
 'cash_expenses',coalesce((select sum(amount_cents) from exp where impacts_cash and not is_advance),0)::text,
 'advances',coalesce((select sum(amount_cents) from exp where is_advance),0)::text,
 'cash_advances',coalesce((select sum(amount_cents) from exp where is_advance and impacts_cash),0)::text,
 'services',coalesce((select jsonb_agg(to_jsonb(s) order by (s.amount_cents)::numeric desc,s.name) from services s),'[]'::jsonb),
 'products',coalesce((select jsonb_agg(to_jsonb(p) order by (p.amount_cents)::numeric desc,p.name) from products p),'[]'::jsonb),
 'categories',coalesce((select jsonb_agg(to_jsonb(c) order by (c.amount_cents)::numeric desc,c.name) from categories c),'[]'::jsonb),
 'methods',coalesce((select jsonb_object_agg(payment_method,amount) from (select payment_method,sum(total_sale_cents)::text amount from sales group by payment_method) m),'{}'::jsonb))
$$;
revoke execute on function aroeira_private.finance_summary(jsonb) from public,anon,authenticated;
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
 when 'finance_summary' then r:=aroeira_private.finance_summary(p_args);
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
