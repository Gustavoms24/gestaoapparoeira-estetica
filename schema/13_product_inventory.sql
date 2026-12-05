-- Stage 4: protected product catalog and append-only stock/sales ledger.
-- Apply after stages 1-3. No production seeds; all quantities are units.
begin;
alter table aroeira_private.sync_versions drop constraint sync_versions_domain_check;
alter table aroeira_private.sync_versions add constraint sync_versions_domain_check check(domain in ('orders','registry','catalog','company','products'));
create or replace function aroeira_private.sync_version(p_domain text) returns text language plpgsql stable security definer set search_path='' as $$
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if p_domain is null or p_domain not in ('orders','registry','catalog','company','products') then raise exception 'Domínio inválido' using errcode='23514';end if;
 return coalesce((select version::text from aroeira_private.sync_versions where owner_id=auth.uid() and domain=p_domain),'0');
end$$;

create table aroeira_private.products(
 owner_id uuid not null references aroeira_private.allowed_accounts(user_id) on delete cascade,
 id uuid not null default gen_random_uuid(),
 name text not null check(length(btrim(name)) between 1 and 160),
 description text check(length(description)<=1000),
 category text check(length(category)<=80),
 barcode text check(length(barcode)<=64 and barcode~'^[A-Za-z0-9._-]+$'),
 sale_cents bigint not null check(sale_cents between 0 and 1000000000),
 cost_cents bigint check(cost_cents between 0 and 1000000000),
 stock integer not null default 0 check(stock between 0 and 1000000),
 min_stock integer not null default 0 check(min_stock between 0 and 1000000),
 active boolean not null default true,
 revision bigint not null default 1,
 created_at timestamptz not null default clock_timestamp(),
 updated_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,id)
);
create unique index products_barcode_unique on aroeira_private.products(owner_id,lower(barcode)) where barcode is not null;
create table aroeira_private.product_photos(
 owner_id uuid not null,product_id uuid not null,
 jpeg bytea not null check(octet_length(jpeg) between 4 and 160000 and substring(jpeg from 1 for 3)=decode('ffd8ff','hex') and substring(jpeg from octet_length(jpeg)-1 for 2)=decode('ffd9','hex')),
 primary key(owner_id,product_id),foreign key(owner_id,product_id) references aroeira_private.products(owner_id,id) on delete cascade
);
create table aroeira_private.stock_movements(
 owner_id uuid not null, id bigint generated always as identity, request_id uuid not null,
 product_id uuid not null, product_name text not null,
 kind text not null check(kind in ('entry','out','sale')),
 quantity integer not null check(quantity between 1 and 1000000),
 stock_before integer not null check(stock_before between 0 and 1000000),
 stock_after integer not null check(stock_after between 0 and 1000000),
 unit_sale_cents bigint check(unit_sale_cents between 0 and 1000000000),
 unit_cost_cents bigint check(unit_cost_cents between 0 and 1000000000),
 total_sale_cents bigint generated always as (quantity::bigint*unit_sale_cents) stored,
 total_cost_cents bigint generated always as (quantity::bigint*unit_cost_cents) stored,
 payment_method text check(payment_method in ('cash','pix','debit','credit','other')),
 reason text not null check(length(reason) between 1 and 300),
 product_revision bigint not null,
 occurred_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,id), unique(owner_id,request_id),
 foreign key(owner_id,product_id) references aroeira_private.products(owner_id,id),
 check(stock_after=stock_before+case when kind='entry' then quantity else -quantity end),
 check((kind='sale' and unit_sale_cents is not null and payment_method is not null) or (kind<>'sale' and unit_sale_cents is null and payment_method is null))
);
create index stock_movements_product on aroeira_private.stock_movements(owner_id,product_id,id desc);
create index stock_movements_period on aroeira_private.stock_movements(owner_id,occurred_at desc);
create table aroeira_private.product_audit(
 id bigint generated always as identity primary key,owner_id uuid not null,product_id uuid not null,
 revision bigint not null,action text not null check(action in ('create','edit')),occurred_at timestamptz not null default clock_timestamp(),
 changes jsonb not null
);
alter table aroeira_private.products enable row level security;
revoke all on aroeira_private.products from public,anon,authenticated;
alter table aroeira_private.product_photos enable row level security;
revoke all on aroeira_private.product_photos from public,anon,authenticated;
alter table aroeira_private.stock_movements enable row level security;
revoke all on aroeira_private.stock_movements from public,anon,authenticated;
alter table aroeira_private.product_audit enable row level security;
revoke all on aroeira_private.product_audit from public,anon,authenticated;
create trigger sync_products after insert or update or delete on aroeira_private.products for each row execute function aroeira_private.bump_sync_version('products');
create function aroeira_private.product_list(p_args jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(q) order by q.id),'[]'::jsonb) from (
 select p.id,p.name,p.description,p.category,p.barcode,p.sale_cents,p.cost_cents,p.stock,p.min_stock,p.active,p.revision,p.created_at,p.updated_at,
 exists(select 1 from aroeira_private.product_photos f where f.owner_id=p.owner_id and f.product_id=p.id) has_photo
 from aroeira_private.products p where p.owner_id=auth.uid() and (p_args->>'after' is null or p.id>(p_args->>'after')::uuid) order by p.id limit 200) q
$$;
create function aroeira_private.product_photo(p_id uuid) returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('photo',(select replace(encode(jpeg,'base64'),E'\n','') from aroeira_private.product_photos where owner_id=auth.uid() and product_id=p_id))
$$;
create function aroeira_private.product_movements(p_args jsonb) returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(q)-'owner_id' order by q.id desc),'[]'::jsonb) from (
 select * from aroeira_private.stock_movements where owner_id=auth.uid() and (p_args->>'product_id' is null or product_id=(p_args->>'product_id')::uuid) and (p_args->>'before' is null or id<(p_args->>'before')::bigint) order by id desc limit 50) q
$$;
create function aroeira_private.product_save(p_args jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid();pid uuid:=(p_args->>'id')::uuid;rev bigint:=(p_args->>'revision')::bigint;f jsonb:=p_args->'fields';p aroeira_private.products%rowtype;old_p aroeira_private.products%rowtype;photo bytea;k text;mode text;v text;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 perform aroeira_private.enforce_write_budget();
 if pid is null or jsonb_typeof(f) is distinct from 'object' or (rev is not null and rev<1) or exists(select 1 from jsonb_object_keys(p_args) a where a not in ('id','revision','fields','photo_mode','photo')) then raise exception 'Dados inválidos' using errcode='23514';end if;
 if exists(select 1 from jsonb_object_keys(f) a where a not in ('name','description','category','barcode','sale_cents','cost_cents','min_stock','active')) or jsonb_typeof(f->'name') is distinct from 'string' or length(btrim(f->>'name')) not between 1 and 160 or jsonb_typeof(f->'active') is distinct from 'boolean' then raise exception 'Produto inválido' using errcode='23514';end if;
 foreach k in array array['description','category','barcode'] loop
 if f?k and jsonb_typeof(f->k) not in ('string','null') then raise exception 'Texto inválido' using errcode='23514';end if;end loop;
 foreach k in array array['sale_cents','cost_cents','min_stock'] loop
 if not(f?k) or jsonb_typeof(f->k) not in ('number','null') or (f->>k is not null and (f->>k !~ '^[0-9]{1,10}$' or (f->>k)::bigint>(case when k='min_stock' then 1000000 else 1000000000 end))) then raise exception 'Valor inválido' using errcode='23514';end if;end loop;
 if f->>'sale_cents' is null or f->>'min_stock' is null then raise exception 'Preço e estoque mínimo obrigatórios' using errcode='23514';end if;
 mode:=p_args->>'photo_mode';if mode is null or mode not in ('keep','remove','replace') then raise exception 'Foto inválida' using errcode='23514';end if;
 if mode='replace' then
 v:=p_args->>'photo';
 if v is null or length(v)>213336 or v!~'^[A-Za-z0-9+/]+={0,2}$' then raise exception 'Foto inválida' using errcode='23514';end if;
 photo:=decode(v,'base64');
 if octet_length(photo) not between 4 and 160000 or substring(photo from 1 for 3)<>decode('ffd8ff','hex') or substring(photo from octet_length(photo)-1 for 2)<>decode('ffd9','hex') then raise exception 'Foto inválida' using errcode='23514';end if;
 elsif p_args->>'photo' is not null then raise exception 'Foto inesperada' using errcode='23514';end if;
 if rev is null then
 insert into aroeira_private.products(owner_id,id,name,description,category,barcode,sale_cents,cost_cents,min_stock,active) values(actor,pid,btrim(f->>'name'),nullif(btrim(f->>'description'),''),nullif(btrim(f->>'category'),''),nullif(btrim(f->>'barcode'),''),(f->>'sale_cents')::bigint,(f->>'cost_cents')::bigint,(f->>'min_stock')::int,(f->>'active')::boolean) returning * into p;
 else
 select * into old_p from aroeira_private.products where owner_id=actor and id=pid for update;
 if not found or old_p.revision<>rev then raise exception 'Produto desatualizado' using errcode='40001';end if;
 update aroeira_private.products set name=btrim(f->>'name'),description=nullif(btrim(f->>'description'),''),category=nullif(btrim(f->>'category'),''),barcode=nullif(btrim(f->>'barcode'),''),sale_cents=(f->>'sale_cents')::bigint,cost_cents=(f->>'cost_cents')::bigint,min_stock=(f->>'min_stock')::int,active=(f->>'active')::boolean,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=pid returning * into p;
 end if;
 if mode='replace' then insert into aroeira_private.product_photos(owner_id,product_id,jpeg) values(actor,pid,photo) on conflict(owner_id,product_id) do update set jpeg=excluded.jpeg;
 elsif mode='remove' then delete from aroeira_private.product_photos where owner_id=actor and product_id=pid;end if;
 insert into aroeira_private.product_audit(owner_id,product_id,revision,action,changes) values(actor,pid,p.revision,case when rev is null then 'create' else 'edit' end,jsonb_build_object('previous',case when rev is null then null else to_jsonb(old_p)-'owner_id' end,'current',to_jsonb(p)-'owner_id','photo_mode',mode));
 return to_jsonb(p)-'owner_id'||jsonb_build_object('has_photo',exists(select 1 from aroeira_private.product_photos where owner_id=actor and product_id=pid));
end$$;
create function aroeira_private.product_move(p_args jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid();pid uuid:=(p_args->>'product_id')::uuid;rid uuid:=(p_args->>'request_id')::uuid;rev bigint:=(p_args->>'revision')::bigint;k text:=p_args->>'kind';qty integer;method text:=p_args->>'payment_method';why text:=btrim(p_args->>'reason');p aroeira_private.products%rowtype;m aroeira_private.stock_movements%rowtype;new_stock bigint;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if pid is null or rid is null or rev is null or rev<1 or k is null or k not in ('entry','out','sale') or jsonb_typeof(p_args->'quantity') is distinct from 'number' or p_args->>'quantity' !~ '^[0-9]{1,7}$' or why is null or length(why) not between 1 and 300 or (k='sale' and (method is null or method not in ('cash','pix','debit','credit','other'))) or (k<>'sale' and method is not null) or exists(select 1 from jsonb_object_keys(p_args) a where a not in ('product_id','request_id','revision','kind','quantity','payment_method','reason')) then raise exception 'Movimentação inválida' using errcode='23514';end if;
 qty:=(p_args->>'quantity')::int;if qty not between 1 and 1000000 then raise exception 'Quantidade inválida' using errcode='23514';end if;
 -- Account lock precedes product row lock; same request may safely be retried after an uncertain response.
 perform pg_advisory_xact_lock(hashtextextended(actor::text,71823));
 select * into m from aroeira_private.stock_movements where owner_id=actor and request_id=rid;
 if found then
 if m.product_id<>pid or m.kind<>k or m.quantity<>qty or m.reason<>why or m.payment_method is distinct from method or m.product_revision<>rev+1 then raise exception 'Identificador já utilizado' using errcode='23514';end if;
 return to_jsonb(m)-'owner_id';
 end if;
 perform aroeira_private.enforce_write_budget();
 select * into p from aroeira_private.products where owner_id=actor and id=pid for update;
 if not found or p.revision<>rev then raise exception 'Produto desatualizado' using errcode='40001';end if;
 if not p.active and k<>'out' then raise exception 'Produto inativo' using errcode='23514';end if;
 new_stock:=p.stock::bigint+case when k='entry' then qty else -qty end;
 if new_stock not between 0 and 1000000 then raise exception 'Estoque insuficiente ou limite ultrapassado' using errcode='23514',detail='stock_balance';end if;
 insert into aroeira_private.stock_movements(owner_id,request_id,product_id,product_name,kind,quantity,stock_before,stock_after,unit_sale_cents,unit_cost_cents,payment_method,reason,product_revision)
 values(actor,rid,pid,p.name,k,qty,p.stock,new_stock,case when k='sale' then p.sale_cents end,p.cost_cents,method,why,p.revision+1) returning * into m;
 update aroeira_private.products set stock=new_stock,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=pid;
 return to_jsonb(m)-'owner_id';
end$$;
revoke execute on function aroeira_private.product_list(jsonb) from public,anon,authenticated;
revoke execute on function aroeira_private.product_photo(uuid) from public,anon,authenticated;
revoke execute on function aroeira_private.product_movements(jsonb) from public,anon,authenticated;
revoke execute on function aroeira_private.product_save(jsonb) from public,anon,authenticated;
revoke execute on function aroeira_private.product_move(jsonb) from public,anon,authenticated;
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
