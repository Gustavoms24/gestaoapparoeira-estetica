-- Cycle 1: additive foundation. No automatic imports or updates to historical order payloads.
begin;
create table public.customers (
 owner_id uuid not null references auth.users(id) on delete cascade,
 id uuid not null default gen_random_uuid(),
 name text not null check(length(btrim(name)) between 1 and 160),
 phone text check(phone is null or length(phone)<=40),
 active boolean not null default true,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 revision bigint not null default 1 check(revision>0),
 primary key(owner_id,id)
);
create index customers_owner_name on public.customers(owner_id,lower(name));
create table public.registered_vehicles (
 owner_id uuid not null references auth.users(id) on delete cascade,
 id uuid not null default gen_random_uuid(),
 customer_id uuid,
 plate text not null check(plate ~ '^[A-Z]{3}-?[0-9][A-Z0-9][0-9]{2}$'),
 plate_key text generated always as (upper(replace(plate,'-',''))) stored,
 model text not null check(length(btrim(model)) between 1 and 120),
 brand text check(brand is null or length(brand)<=80),
 color text check(color is null or length(color)<=80),
 active boolean not null default true,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 revision bigint not null default 1 check(revision>0),
 primary key(owner_id,id),
 unique(owner_id,plate_key),
 foreign key(owner_id,customer_id) references public.customers(owner_id,id)
);
create index registered_vehicles_customer on public.registered_vehicles(owner_id,customer_id);
create table public.service_catalog (
 owner_id uuid not null references auth.users(id) on delete cascade,
 id uuid not null default gen_random_uuid(),
 name text not null check(length(btrim(name)) between 1 and 200),
 description text check(description is null or length(description)<=2000),
 default_cents bigint not null default 0 check(default_cents between 0 and 1000000000),
 active boolean not null default true,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 revision bigint not null default 1 check(revision>0),
 primary key(owner_id,id)
);
create index service_catalog_owner_name on public.service_catalog(owner_id,lower(name));
-- Existing orders remain valid and continue to store historical names, items and prices.
alter table public.service_orders add column customer_id uuid,add column vehicle_id uuid;
alter table public.service_orders add constraint order_customer_fk foreign key(owner_id,customer_id) references public.customers(owner_id,id),add constraint order_vehicle_fk foreign key(owner_id,vehicle_id) references public.registered_vehicles(owner_id,id);
create index order_customer_idx on public.service_orders(owner_id,customer_id) where customer_id is not null;
create index order_vehicle_idx on public.service_orders(owner_id,vehicle_id) where vehicle_id is not null;
-- Optional line-to-catalog reference. Manual services need no link. Future RPC will maintain these atomically.
create table public.order_service_catalog_links (
 owner_id uuid not null,order_id text not null,line_position smallint not null check(line_position between 0 and 49),
 service_id uuid not null,
 primary key(owner_id,order_id,line_position),
 foreign key(owner_id,order_id) references public.service_orders(owner_id,id) on delete cascade,
 foreign key(owner_id,service_id) references public.service_catalog(owner_id,id)
);
create index order_service_catalog_service on public.order_service_catalog_links(owner_id,service_id);
-- Read-only preparation until the respective controlled write RPCs are developed.
do $$declare t text;begin
 foreach t in array array['customers','registered_vehicles','service_catalog','order_service_catalog_links'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('create policy approved_owner_read on public.%I for select to authenticated using (owner_id=(select auth.uid()) and (select aroeira_private.is_allowed()))',t);
 end loop;
end$$;
create function public.aroeira_account_allowed() returns boolean language sql stable security invoker set search_path='' as $$select aroeira_private.is_allowed();$$;
revoke execute on function public.aroeira_account_allowed() from public,anon,authenticated;
grant execute on function public.aroeira_account_allowed() to authenticated;
notify pgrst,'reload schema';
commit;
