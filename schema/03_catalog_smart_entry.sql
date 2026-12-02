begin;
alter table aroeira_private.registry_audit drop constraint registry_audit_entity_check;
alter table aroeira_private.registry_audit add constraint registry_audit_entity_check check(entity in ('customer','vehicle','service'));
create function aroeira_private.catalog_command(p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); s public.service_catalog%rowtype; action text; price bigint;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 perform aroeira_private.enforce_write_budget();
 if jsonb_typeof(p_fields) is distinct from 'object' or octet_length(p_fields::text)>10000 or (p_id is null)<>(p_revision is null) or coalesce(p_revision,1)<1 then raise exception 'Dados inválidos' using errcode='23514';end if;
 if exists(select 1 from jsonb_object_keys(p_fields) k where k not in ('name','description','default_cents','active')) or jsonb_typeof(p_fields->'name') is distinct from 'string' or length(btrim(p_fields->>'name')) not between 1 and 200 or jsonb_typeof(p_fields->'default_cents') is distinct from 'number' or (p_fields->>'default_cents') !~ '^[0-9]{1,10}$' or jsonb_typeof(p_fields->'active') is distinct from 'boolean' or (p_fields?'description' and jsonb_typeof(p_fields->'description') not in ('string','null')) or length(coalesce(p_fields->>'description',''))>2000 then raise exception 'Serviço inválido' using errcode='23514';end if;
 price:=(p_fields->>'default_cents')::bigint;
 if price>1000000000 then raise exception 'Preço inválido' using errcode='23514';end if;
 if p_id is null then
  insert into public.service_catalog(owner_id,name,description,default_cents,active) values(actor,btrim(p_fields->>'name'),nullif(btrim(p_fields->>'description'),''),price,(p_fields->>'active')::boolean) returning * into s;action:='create';
 else
  update public.service_catalog set name=btrim(p_fields->>'name'),description=nullif(btrim(p_fields->>'description'),''),default_cents=price,active=(p_fields->>'active')::boolean,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=p_id and revision=p_revision returning * into s;
  if not found then raise exception 'Cadastro desatualizado' using errcode='40001';end if;action:='edit';
 end if;
 insert into aroeira_private.registry_audit(actor_id,entity,record_id,action,revision) values(actor,'service',s.id,action,s.revision);
 return to_jsonb(s)-'owner_id';
end$$;
revoke execute on function aroeira_private.catalog_command(uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.catalog_command(uuid,bigint,jsonb) to authenticated;
create function public.aroeira_catalog_command(p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.catalog_command(p_id,p_revision,p_fields);$$;
revoke execute on function public.aroeira_catalog_command(uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_catalog_command(uuid,bigint,jsonb) to authenticated;
-- Old clients cannot leave stale line links when they change item snapshots.
create function aroeira_private.clear_changed_catalog_links() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if old.payload->'items' is distinct from new.payload->'items' then delete from public.order_service_catalog_links where owner_id=new.owner_id and order_id=new.id;end if;
 return new;
end$$;
revoke execute on function aroeira_private.clear_changed_catalog_links() from public,anon,authenticated;
create trigger aroeira_clear_catalog_links after update of payload on public.service_orders for each row execute function aroeira_private.clear_changed_catalog_links();
create function aroeira_private.smart_order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb,p_vehicle_id uuid,p_vehicle_revision bigint,p_customer_id uuid,p_customer_revision bigint,p_register boolean,p_catalog_ids jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); c public.customers%rowtype; s public.service_catalog%rowtype; v public.registered_vehicles%rowtype; r jsonb; old_order public.service_orders%rowtype; ids uuid[]:=array[]::uuid[]; raw jsonb; sid uuid; n integer:=0; name_snapshot text; new_c uuid; new_v uuid:=p_vehicle_id; new_v_rev bigint:=p_vehicle_revision; reg jsonb; links jsonb;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if p_register is null or (p_action is distinct from 'create' and (p_register or p_customer_id is not null or p_customer_revision is not null)) or (p_customer_id is null)<>(p_customer_revision is null) or (p_register and p_vehicle_id is not null) then raise exception 'Vínculo inválido' using errcode='23514';end if;
 if p_action in ('create','edit') then
  if jsonb_typeof(p_catalog_ids) is distinct from 'array' or jsonb_typeof(p_fields->'items') is distinct from 'array' then raise exception 'Serviços inválidos' using errcode='23514';end if;
  if jsonb_array_length(p_catalog_ids)<>jsonb_array_length(p_fields->'items') or jsonb_array_length(p_catalog_ids) not between 1 and 50 then raise exception 'Serviços inválidos' using errcode='23514';end if;
  if p_action='edit' then
   select * into old_order from public.service_orders where owner_id=actor and id=p_id for update;
   if not found or old_order.revision is distinct from p_revision then raise exception 'Ordem desatualizada' using errcode='40001';end if;
  end if;
  for raw in select value from jsonb_array_elements(p_catalog_ids) loop
   sid:=null;
   if raw<>'null'::jsonb then
    if jsonb_typeof(raw)<>'string' then raise exception 'Serviço inválido' using errcode='23514';end if;
    begin sid:=(raw#>>'{}')::uuid;exception when invalid_text_representation then raise exception 'Serviço inválido' using errcode='23514';end;
    name_snapshot:=btrim(p_fields->'items'->n->>'name');
    select * into s from public.service_catalog where owner_id=actor and id=sid for share;
    if not found then raise exception 'Serviço indisponível' using errcode='42501';end if;
    if not(s.active and s.name=name_snapshot) and not(p_action='edit' and exists(select 1 from public.order_service_catalog_links l where l.owner_id=actor and l.order_id=p_id and l.service_id=sid and old_order.payload->'items'->l.line_position->>'name'=name_snapshot)) then raise exception 'Serviço inativo ou alterado' using errcode='23514';end if;
   end if;
   ids:=array_append(ids,sid);n:=n+1;
  end loop;
 elsif p_catalog_ids is not null then raise exception 'Vínculo inválido' using errcode='23514';
 end if;
 if p_customer_id is not null then
  select * into c from public.customers where owner_id=actor and id=p_customer_id and active for share;
  if not found or c.revision<>p_customer_revision then raise exception 'Cliente indisponível ou desatualizado' using errcode='40001';end if;
  if lower(btrim(p_fields->>'client')) is distinct from lower(btrim(c.name)) then raise exception 'Cliente divergente' using errcode='23514';end if;
  new_c:=c.id;
 end if;
 if p_register then
  if new_c is null then
   reg:=aroeira_private.registry_command('customer',null,null,jsonb_build_object('name',p_fields->>'client','phone',coalesce(p_fields->>'phone','')));
   new_c:=(reg->>'id')::uuid;
  end if;
  reg:=aroeira_private.registry_command('vehicle',null,null,jsonb_build_object('plate',p_fields->>'plate','model',p_fields->>'model','color',coalesce(p_fields->>'color',''),'customer_id',new_c));
  new_v:=(reg->>'id')::uuid;new_v_rev:=(reg->>'revision')::bigint;
 end if;
 r:=aroeira_private.linked_order_command(p_id,p_action,p_revision,p_fields,new_v,new_v_rev);
 if p_action='create' and new_c is not null then
  if r->>'customer_id' is not null and (r->>'customer_id')::uuid<>new_c then raise exception 'Cliente divergente do veículo' using errcode='23514';end if;
  update public.service_orders set customer_id=new_c where owner_id=actor and id=p_id and customer_id is distinct from new_c;
  r:=r|| (select jsonb_build_object('customer_id',customer_id,'revision',revision) from public.service_orders where owner_id=actor and id=p_id);
 end if;
 if p_action in ('create','edit') then
  delete from public.order_service_catalog_links where owner_id=actor and order_id=p_id;
  for n in 1..coalesce(array_length(ids,1),0) loop
   if ids[n] is not null then insert into public.order_service_catalog_links(owner_id,order_id,line_position,service_id) values(actor,p_id,n-1,ids[n]);end if;
  end loop;
 end if;
 select coalesce(jsonb_agg(jsonb_build_object('line_position',line_position,'service_id',service_id) order by line_position),'[]'::jsonb) into links from public.order_service_catalog_links where owner_id=actor and order_id=p_id;
 return r||jsonb_build_object('order_service_catalog_links',links);
end$$;
revoke execute on function aroeira_private.smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) to authenticated;
create function public.aroeira_smart_order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb,p_vehicle_id uuid,p_vehicle_revision bigint,p_customer_id uuid,p_customer_revision bigint,p_register boolean,p_catalog_ids jsonb) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.smart_order_command(p_id,p_action,p_revision,p_fields,p_vehicle_id,p_vehicle_revision,p_customer_id,p_customer_revision,p_register,p_catalog_ids);$$;
revoke execute on function public.aroeira_smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_smart_order_command(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;