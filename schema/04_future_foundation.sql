begin;
-- Optional company profile. No legal/fiscal information required for this pre-MVP.
create table public.company_settings (
 owner_id uuid primary key references auth.users(id) on delete cascade,
 display_name text not null check(length(btrim(display_name)) between 1 and 160),
 phone text check(phone is null or length(phone)<=40),
 address text check(address is null or length(address)<=300),
 revision bigint not null default 1 check(revision>0),
 updated_at timestamptz not null default now()
);
-- Preliminary records only; no scheduling, staffing or mandatory inspection rules.
create table public.appointment_drafts (
 owner_id uuid not null references auth.users(id) on delete cascade,
 id uuid not null default gen_random_uuid(),
 customer_id uuid, vehicle_id uuid,
 starts_at timestamptz, ends_at timestamptz,
 notes text check(notes is null or length(notes)<=4000),
 created_at timestamptz not null default now(),
 primary key(owner_id,id),
 foreign key(owner_id,customer_id) references public.customers(owner_id,id),
 foreign key(owner_id,vehicle_id) references public.registered_vehicles(owner_id,id),
 check(ends_at is null or (starts_at is not null and ends_at>=starts_at))
);
create index appointment_drafts_owner_start on public.appointment_drafts(owner_id,starts_at);
create table public.inspection_drafts (
 owner_id uuid not null, id uuid not null default gen_random_uuid(), order_id text not null,
 phase text not null check(phase in ('entry','exit')),
 content jsonb not null default '{}'::jsonb check(jsonb_typeof(content)='object' and octet_length(content::text)<=32768),
 created_at timestamptz not null default now(),
 primary key(owner_id,id),
 foreign key(owner_id,order_id) references public.service_orders(owner_id,id)
);
create index inspection_drafts_order on public.inspection_drafts(owner_id,order_id);
-- Reserved private attachment metadata, not a file upload API.
create table public.order_photo_refs (
 owner_id uuid not null, id uuid not null default gen_random_uuid(), order_id text not null,
 inspection_id uuid,
 object_path text not null check(object_path=owner_id::text||'/'||id::text),
 mime_type text not null check(mime_type in ('image/jpeg','image/png','image/webp')),
 size_bytes bigint not null check(size_bytes between 1 and 10485760),
 created_at timestamptz not null default now(),
 primary key(owner_id,id), unique(object_path),
 foreign key(owner_id,order_id) references public.service_orders(owner_id,id),
 foreign key(owner_id,inspection_id) references public.inspection_drafts(owner_id,id)
);
create index order_photo_refs_order on public.order_photo_refs(owner_id,order_id);
do $$declare t text;begin
 foreach t in array array['company_settings','appointment_drafts','inspection_drafts','order_photo_refs'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('create policy approved_owner_read on public.%I for select to authenticated using (owner_id=(select auth.uid()) and (select aroeira_private.is_allowed()))',t);
 end loop;
end$$;
-- Reserved bucket remains inaccessible even if another permissive object policy is added.
-- Create the private bucket using the Storage dashboard/API when the photo feature is approved.
create policy aroeira_photo_reserved_block on storage.objects as restrictive for all to anon,authenticated
 using(bucket_id<>'aroeira-order-photos') with check(bucket_id<>'aroeira-order-photos');
alter table aroeira_private.registry_audit drop constraint registry_audit_entity_check;
alter table aroeira_private.registry_audit add constraint registry_audit_entity_check check(entity in ('customer','vehicle','service','company'));
create function aroeira_private.company_command(p_revision bigint,p_fields jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); r public.company_settings%rowtype; action text;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 perform aroeira_private.enforce_write_budget();
 if jsonb_typeof(p_fields) is distinct from 'object' or octet_length(p_fields::text)>4096 or coalesce(p_revision,1)<1 then raise exception 'Dados inválidos' using errcode='23514';end if;
 if exists(select 1 from jsonb_object_keys(p_fields) k where k not in ('display_name','phone','address')) or jsonb_typeof(p_fields->'display_name') is distinct from 'string' or length(btrim(p_fields->>'display_name')) not between 1 and 160 or exists(select 1 from jsonb_each(p_fields) e where e.key in ('phone','address') and (jsonb_typeof(e.value) not in ('string','null') or length(e.value#>>'{}')>case when e.key='phone' then 40 else 300 end)) then raise exception 'Dados inválidos' using errcode='23514';end if;
 if p_revision is null then
  insert into public.company_settings(owner_id,display_name,phone,address) values(actor,btrim(p_fields->>'display_name'),nullif(btrim(p_fields->>'phone'),''),nullif(btrim(p_fields->>'address'),'')) on conflict(owner_id) do nothing returning * into r;
  if not found then raise exception 'Configuração desatualizada' using errcode='40001';end if; action:='create';
 else
  update public.company_settings set display_name=btrim(p_fields->>'display_name'),phone=nullif(btrim(p_fields->>'phone'),''),address=nullif(btrim(p_fields->>'address'),''),revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and revision=p_revision returning * into r;
  if not found then raise exception 'Configuração desatualizada' using errcode='40001';end if; action:='edit';
 end if;
 insert into aroeira_private.registry_audit(actor_id,entity,record_id,action,revision) values(actor,'company',actor,action,r.revision);
 return to_jsonb(r)-'owner_id';
end$$;
revoke execute on function aroeira_private.company_command(bigint,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.company_command(bigint,jsonb) to authenticated;
create function public.aroeira_company_command(p_revision bigint,p_fields jsonb) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.company_command(p_revision,p_fields);$$;
revoke execute on function public.aroeira_company_command(bigint,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_company_command(bigint,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;