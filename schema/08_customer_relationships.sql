begin;
create function aroeira_private.customer_name_key(p text) returns text language sql immutable set search_path='' as $$select regexp_replace(btrim(translate(lower(coalesce(p,'')),'áàâãäéèêëíìîïóòôõöúùûüç','aaaaaeeeeiiiiooooouuuuc')),'[[:space:]]+',' ','g')$$;
revoke execute on function aroeira_private.customer_name_key(text) from public,anon,authenticated;
create index customers_identity_lookup on public.customers(owner_id,aroeira_private.customer_name_key(name),aroeira_private.communication_phone(phone)) where active;
create function aroeira_private.guard_customer_identity() returns trigger language plpgsql security invoker set search_path='' as $$
declare nk text:=aroeira_private.customer_name_key(new.name);pk text:=aroeira_private.communication_phone(new.phone);
begin
 if tg_op='UPDATE' then
  if not old.active and (new.name is distinct from old.name or new.phone is distinct from old.phone or new.active) then raise exception 'Cadastro arquivado' using errcode='23514',detail='archived_customer';end if;
  if not new.active or (nk=aroeira_private.customer_name_key(old.name) and pk=aroeira_private.communication_phone(old.phone)) then return new;end if;
 end if;
 if new.active and pk~'^55[0-9]{10,11}$' and exists(select 1 from public.customers c where c.owner_id=new.owner_id and c.id<>new.id and c.active and aroeira_private.customer_name_key(c.name)=nk and aroeira_private.communication_phone(c.phone)=pk) then
 raise exception 'Cliente já cadastrado com este nome e telefone' using errcode='23505',detail='duplicate_customer';end if;
 return new;
end$$;
revoke execute on function aroeira_private.guard_customer_identity() from public,anon,authenticated;
create trigger guard_customer_identity before insert or update of name,phone,active on public.customers for each row execute function aroeira_private.guard_customer_identity();
create table aroeira_private.customer_merge_audit(
 event_id bigint generated always as identity primary key,owner_id uuid not null,actor_id uuid not null,source_id uuid not null,target_id uuid not null,source_revision bigint not null,target_revision bigint not null,moved_vehicles uuid[] not null,moved_orders text[] not null,moved_appointments uuid[] not null,occurred_at timestamptz not null default clock_timestamp(),check(source_id<>target_id));
alter table aroeira_private.customer_merge_audit enable row level security;
revoke all on aroeira_private.customer_merge_audit from public,anon,authenticated;
create index customer_merge_audit_owner on aroeira_private.customer_merge_audit(owner_id,occurred_at desc);
create function aroeira_private.merge_customers(p_source uuid,p_source_revision bigint,p_target uuid,p_target_revision bigint) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); src public.customers%rowtype; dst public.customers%rowtype; vs uuid[]; os text[]; aps uuid[];
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if p_source is null or p_target is null or p_source=p_target or coalesce(p_source_revision,0)<1 or coalesce(p_target_revision,0)<1 then raise exception 'Seleção inválida' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 perform 1 from public.customers where owner_id=actor and id in(p_source,p_target) order by id for update;
 select * into src from public.customers where owner_id=actor and id=p_source and active;
 select * into dst from public.customers where owner_id=actor and id=p_target and active;
 if src.id is null or dst.id is null or src.revision<>p_source_revision or dst.revision<>p_target_revision then raise exception 'Cadastro desatualizado ou indisponível' using errcode='40001';end if;
 -- Move only relational links. Never alter historical order payload, services, values, timestamps or notices.
 with moved as (update public.registered_vehicles set customer_id=p_target,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and customer_id=p_source returning id) select coalesce(array_agg(id),array[]::uuid[]) into vs from moved;
 with moved as (update public.service_orders set customer_id=p_target where owner_id=actor and customer_id=p_source returning id) select coalesce(array_agg(id),array[]::text[]) into os from moved;
 with moved as (update public.appointment_drafts set customer_id=p_target where owner_id=actor and customer_id=p_source returning id) select coalesce(array_agg(id),array[]::uuid[]) into aps from moved;
 update public.customers set active=false,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=p_source;
 update public.customers set revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=p_target returning * into dst;
 insert into aroeira_private.customer_merge_audit(owner_id,actor_id,source_id,target_id,source_revision,target_revision,moved_vehicles,moved_orders,moved_appointments) values(actor,actor,p_source,p_target,p_source_revision,p_target_revision,vs,os,aps);
 return jsonb_build_object('customer',to_jsonb(dst)-'owner_id','vehicles',cardinality(vs),'orders',cardinality(os),'appointments',cardinality(aps));
end$$;
revoke execute on function aroeira_private.merge_customers(uuid,bigint,uuid,bigint) from public,anon,authenticated;
grant execute on function aroeira_private.merge_customers(uuid,bigint,uuid,bigint) to authenticated;
create function public.aroeira_merge_customers(p_source uuid,p_source_revision bigint,p_target uuid,p_target_revision bigint) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.merge_customers(p_source,p_source_revision,p_target,p_target_revision)$$;
revoke execute on function public.aroeira_merge_customers(uuid,bigint,uuid,bigint) from public,anon,authenticated;
grant execute on function public.aroeira_merge_customers(uuid,bigint,uuid,bigint) to authenticated;
notify pgrst,'reload schema';
commit;