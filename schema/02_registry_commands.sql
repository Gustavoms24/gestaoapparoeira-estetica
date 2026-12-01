begin;
create table aroeira_private.registry_audit(event_id bigint generated always as identity primary key,actor_id uuid not null,entity text not null check(entity in ('customer','vehicle')),record_id uuid not null,action text not null check(action in ('create','edit')),revision bigint not null,occurred_at timestamptz not null default clock_timestamp());
alter table aroeira_private.registry_audit enable row level security;
revoke all on aroeira_private.registry_audit from public,anon,authenticated;
create index registry_audit_actor_time on aroeira_private.registry_audit(actor_id,occurred_at desc);
create function aroeira_private.registry_command(p_entity text,p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); c public.customers%rowtype; v public.registered_vehicles%rowtype; cid uuid; rid uuid; result jsonb; rev bigint; normalized_plate text; action text;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 perform aroeira_private.enforce_write_budget();
 if p_entity is null or p_entity not in ('customer','vehicle') or jsonb_typeof(p_fields) is distinct from 'object' or octet_length(p_fields::text)>4096 or (p_id is null)<>(p_revision is null) or (p_revision is not null and p_revision<1) then raise exception 'Dados inválidos' using errcode='23514';end if;
 action:=case when p_id is null then 'create' else 'edit' end;
 if p_entity='customer' then
  if exists(select 1 from jsonb_object_keys(p_fields) k where k not in ('name','phone')) or jsonb_typeof(p_fields->'name') is distinct from 'string' or length(btrim(p_fields->>'name')) not between 1 and 160 or (p_fields ? 'phone' and jsonb_typeof(p_fields->'phone') not in ('string','null')) or length(coalesce(p_fields->>'phone',''))>40 then raise exception 'Cliente inválido' using errcode='23514';end if;
  if p_id is null then insert into public.customers(owner_id,name,phone) values(actor,btrim(p_fields->>'name'),nullif(btrim(p_fields->>'phone'),'')) returning * into c;
  else update public.customers set name=btrim(p_fields->>'name'),phone=nullif(btrim(p_fields->>'phone'),''),revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=p_id and revision=p_revision returning * into c;
   if not found then raise exception 'Cadastro indisponível ou desatualizado' using errcode='40001';end if;
  end if;
  rid:=c.id;rev:=c.revision;result:=to_jsonb(c)-'owner_id';
 else
  if exists(select 1 from jsonb_object_keys(p_fields) k where k not in ('plate','model','brand','color','customer_id')) or jsonb_typeof(p_fields->'plate') is distinct from 'string' or jsonb_typeof(p_fields->'model') is distinct from 'string' or length(btrim(p_fields->>'model')) not between 1 and 120 or exists(select 1 from jsonb_each(p_fields) e where e.key in ('brand','color') and (jsonb_typeof(e.value) not in ('string','null') or length(e.value#>>'{}')>80)) or (p_fields ? 'customer_id' and jsonb_typeof(p_fields->'customer_id') not in ('string','null')) then raise exception 'Veículo inválido' using errcode='23514';end if;
  normalized_plate:=upper(replace(btrim(p_fields->>'plate'),'-',''));
  if normalized_plate !~ '^[A-Z]{3}[0-9][A-Z0-9][0-9]{2}$' then raise exception 'Placa inválida' using errcode='23514';end if;
  if nullif(p_fields->>'customer_id','') is not null then
   begin cid:=(p_fields->>'customer_id')::uuid;exception when invalid_text_representation then raise exception 'Cliente inválido' using errcode='23514';end;
   if not exists(select 1 from public.customers where owner_id=actor and id=cid and active) then raise exception 'Cliente indisponível' using errcode='42501';end if;
  end if;
  if p_id is null then insert into public.registered_vehicles(owner_id,customer_id,plate,model,brand,color) values(actor,cid,substr(normalized_plate,1,3)||'-'||substr(normalized_plate,4),btrim(p_fields->>'model'),nullif(btrim(p_fields->>'brand'),''),nullif(btrim(p_fields->>'color'),'')) returning * into v;
  else update public.registered_vehicles set customer_id=cid,plate=substr(normalized_plate,1,3)||'-'||substr(normalized_plate,4),model=btrim(p_fields->>'model'),brand=nullif(btrim(p_fields->>'brand'),''),color=nullif(btrim(p_fields->>'color'),''),revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=p_id and revision=p_revision returning * into v;
   if not found then raise exception 'Cadastro indisponível ou desatualizado' using errcode='40001';end if;
  end if;
  rid:=v.id;rev:=v.revision;result:=to_jsonb(v)-'owner_id';
 end if;
 insert into aroeira_private.registry_audit(actor_id,entity,record_id,action,revision) values(actor,p_entity,rid,action,rev);
 return result;
end$$;
revoke execute on function aroeira_private.registry_command(text,uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.registry_command(text,uuid,bigint,jsonb) to authenticated;
create function public.aroeira_registry_command(p_entity text,p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.registry_command(p_entity,p_id,p_revision,p_fields);$$;
revoke execute on function public.aroeira_registry_command(text,uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_registry_command(text,uuid,bigint,jsonb) to authenticated;
create function aroeira_private.unlink_changed_order() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if upper(replace(new.payload->>'plate','-','')) is distinct from upper(replace(old.payload->>'plate','-','')) then new.vehicle_id:=null;new.customer_id:=null;end if;
 if lower(btrim(new.payload->>'client')) is distinct from lower(btrim(old.payload->>'client')) then new.customer_id:=null;end if;
 return new;
end$$;
revoke execute on function aroeira_private.unlink_changed_order() from public,anon,authenticated;
create trigger aroeira_registry_unlink before update of payload on public.service_orders for each row execute function aroeira_private.unlink_changed_order();
create function aroeira_private.linked_order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb,p_vehicle_id uuid,p_vehicle_revision bigint) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); v public.registered_vehicles%rowtype; c public.customers%rowtype; r jsonb; link_customer uuid; order_row public.service_orders%rowtype;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if p_vehicle_id is not null then
  if p_action is distinct from 'create' or p_vehicle_revision is null then raise exception 'Vínculo inválido' using errcode='23514';end if;
  select * into v from public.registered_vehicles where owner_id=actor and id=p_vehicle_id and active for share;
  if not found or v.revision<>p_vehicle_revision then raise exception 'Veículo indisponível ou desatualizado' using errcode='40001';end if;
  if upper(replace(p_fields->>'plate','-','')) is distinct from v.plate_key then raise exception 'Placa divergente do cadastro' using errcode='23514';end if;
  if v.customer_id is not null then
   select * into c from public.customers where owner_id=actor and id=v.customer_id and active for share;
   if not found or lower(btrim(p_fields->>'client')) is distinct from lower(btrim(c.name)) then raise exception 'Cliente divergente do cadastro' using errcode='23514';end if;
   link_customer:=c.id;
  end if;
 elsif p_vehicle_revision is not null then raise exception 'Vínculo inválido' using errcode='23514';
 end if;
 r:=aroeira_private.order_command(p_id,p_action,p_revision,p_fields);
 if p_action='create' and p_vehicle_id is not null then update public.service_orders set vehicle_id=p_vehicle_id,customer_id=link_customer where owner_id=actor and id=p_id;end if;
 select * into order_row from public.service_orders where owner_id=actor and id=p_id;
 return jsonb_build_object('id',order_row.id,'payload',order_row.payload,'revision',order_row.revision,'customer_id',order_row.customer_id,'vehicle_id',order_row.vehicle_id);
end$$;
revoke execute on function aroeira_private.linked_order_command(text,text,bigint,jsonb,uuid,bigint) from public,anon,authenticated;
grant execute on function aroeira_private.linked_order_command(text,text,bigint,jsonb,uuid,bigint) to authenticated;
create function public.aroeira_linked_order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb,p_vehicle_id uuid,p_vehicle_revision bigint) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.linked_order_command(p_id,p_action,p_revision,p_fields,p_vehicle_id,p_vehicle_revision);$$;
revoke execute on function public.aroeira_linked_order_command(text,text,bigint,jsonb,uuid,bigint) from public,anon,authenticated;
grant execute on function public.aroeira_linked_order_command(text,text,bigint,jsonb,uuid,bigint) to authenticated;
notify pgrst,'reload schema';
commit;