begin;
create table aroeira_private.order_number_counters(owner_id uuid not null references auth.users(id) on delete cascade,year integer not null check(year between 2000 and 9999),last_number bigint not null check(last_number>0),primary key(owner_id,year));
alter table aroeira_private.order_number_counters enable row level security;
revoke all on aroeira_private.order_number_counters from public,anon,authenticated;
create table public.order_numbers(owner_id uuid not null,order_id text not null,year integer not null check(year between 2000 and 9999),sequence bigint not null check(sequence>0),number text generated always as ('OS-'||year::text||'-'||lpad(sequence::text,greatest(6,length(sequence::text)),'0')) stored,primary key(owner_id,order_id),unique(owner_id,year,sequence),foreign key(owner_id,order_id) references public.service_orders(owner_id,id) on delete cascade);
alter table public.order_numbers enable row level security;
revoke all on public.order_numbers from public,anon,authenticated;
grant select on public.order_numbers to authenticated;
create policy order_numbers_owner_read on public.order_numbers for select to authenticated using(owner_id=(select auth.uid()) and (select aroeira_private.is_allowed()));
create table public.order_documents(owner_id uuid not null,order_id text not null,version integer not null check(version>0),issued_at timestamptz not null default clock_timestamp(),snapshot jsonb not null check(jsonb_typeof(snapshot)='object' and octet_length(snapshot::text)<=32768),primary key(owner_id,order_id,version),foreign key(owner_id,order_id) references public.order_numbers(owner_id,order_id) on delete cascade);
alter table public.order_documents enable row level security;
revoke all on public.order_documents from public,anon,authenticated;
grant select on public.order_documents to authenticated;
create policy order_documents_owner_read on public.order_documents for select to authenticated using(owner_id=(select auth.uid()) and (select aroeira_private.is_allowed()));
-- Backfill by original server entry time, not by today's date. No order payload or revision changes.
insert into public.order_numbers(owner_id,order_id,year,sequence)
 select owner_id,id,y,row_number() over(partition by owner_id,y order by entry,id)
 from (select owner_id,id,(payload->>'entry')::bigint entry,extract(year from to_timestamp((payload->>'entry')::double precision/1000) at time zone 'America/Sao_Paulo')::int y from public.service_orders) o;
insert into aroeira_private.order_number_counters(owner_id,year,last_number) select owner_id,year,max(sequence) from public.order_numbers group by owner_id,year;
create function aroeira_private.assign_order_number() returns trigger language plpgsql security definer set search_path='' as $$
declare y integer:=extract(year from to_timestamp((new.payload->>'entry')::double precision/1000) at time zone 'America/Sao_Paulo')::int;n bigint;
begin
 insert into aroeira_private.order_number_counters as c(owner_id,year,last_number) values(new.owner_id,y,1) on conflict(owner_id,year) do update set last_number=c.last_number+1 returning last_number into n;
 insert into public.order_numbers(owner_id,order_id,year,sequence) values(new.owner_id,new.id,y,n);
 return null;
end$$;
revoke execute on function aroeira_private.assign_order_number() from public,anon,authenticated;
create trigger assign_order_number after insert on public.service_orders for each row execute function aroeira_private.assign_order_number();
create trigger sync_order_numbers after insert or update or delete on public.order_numbers for each row execute function aroeira_private.bump_sync_version('orders');
create trigger sync_order_documents after insert or update or delete on public.order_documents for each row execute function aroeira_private.bump_sync_version('orders');
-- Existing clients remain compatible; append the number to the normal write response.
create or replace function public.aroeira_smart_order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb,p_vehicle_id uuid,p_vehicle_revision bigint,p_customer_id uuid,p_customer_revision bigint,p_register boolean,p_catalog_ids jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare r jsonb; n text;
begin
 r:=aroeira_private.smart_order_command(p_id,p_action,p_revision,p_fields,p_vehicle_id,p_vehicle_revision,p_customer_id,p_customer_revision,p_register,p_catalog_ids);
 select number into n from public.order_numbers where owner_id=auth.uid() and order_id=p_id;
 return r||jsonb_build_object('order_number',n);
end$$;
revoke execute on function public.aroeira_smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) to authenticated;
create function aroeira_private.issue_order_document(p_id text,p_revision bigint) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();o public.service_orders%rowtype;n text;s jsonb;d public.order_documents%rowtype;company text;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if p_id is null or length(p_id) not between 1 and 100 or coalesce(p_revision,0)<1 then raise exception 'Ordem inválida' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 select * into o from public.service_orders where owner_id=actor and id=p_id for update;
 if not found then raise exception 'Ordem indisponível' using errcode='42501';end if;
 if o.revision<>p_revision then raise exception 'Ordem alterada' using errcode='40001';end if;
 select number into n from public.order_numbers where owner_id=actor and order_id=p_id;
 if n is null then raise exception 'Número indisponível' using errcode='23514';end if;
 select display_name into company from public.company_settings where owner_id=actor;
 s:=jsonb_build_object('number',n,'company',coalesce(nullif(btrim(company),''),'Aroeira Estética Automotiva'),'entry',(o.payload->>'entry')::bigint,'client',o.payload->>'client','model',o.payload->>'model','plate',o.payload->>'plate','color',coalesce(o.payload->>'color',''),'items',o.payload->'items','cents',(o.payload->>'cents')::bigint,'layout',1);
 select * into d from public.order_documents where owner_id=actor and order_id=p_id order by version desc limit 1;
 if d.version is not null and d.snapshot=s then return to_jsonb(d)-'owner_id';end if;
 insert into public.order_documents(owner_id,order_id,version,snapshot) values(actor,p_id,coalesce(d.version,0)+1,s) returning * into d;
 return to_jsonb(d)-'owner_id';
end$$;
revoke execute on function aroeira_private.issue_order_document(text,bigint) from public,anon,authenticated;
grant execute on function aroeira_private.issue_order_document(text,bigint) to authenticated;
create function public.aroeira_issue_order_document(p_id text,p_revision bigint) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.issue_order_document(p_id,p_revision)$$;
revoke execute on function public.aroeira_issue_order_document(text,bigint) from public,anon,authenticated;
grant execute on function public.aroeira_issue_order_document(text,bigint) to authenticated;
notify pgrst,'reload schema';
commit;