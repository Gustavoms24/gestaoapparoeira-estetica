begin;
-- Retire external and private direct grants to previous order implementations.
revoke execute on function public.aroeira_order_command(text,text,bigint,jsonb) from public,anon,authenticated;
revoke execute on function public.aroeira_linked_order_command(text,text,bigint,jsonb,uuid,bigint) from public,anon,authenticated;
revoke execute on function aroeira_private.order_command(text,text,bigint,jsonb) from public,anon,authenticated;
revoke execute on function aroeira_private.linked_order_command(text,text,bigint,jsonb,uuid,bigint) from public,anon,authenticated;
-- No legacy route remains executable by browser roles.
create table aroeira_private.order_link_audit(
 event_id bigint generated always as identity primary key,owner_id uuid not null,actor_id uuid not null,order_id text not null,revision bigint not null,previous_links jsonb not null,current_links jsonb not null,occurred_at timestamptz not null default clock_timestamp()
);
alter table aroeira_private.order_link_audit enable row level security;
revoke all on aroeira_private.order_link_audit from public,anon,authenticated;
create index order_link_audit_order on aroeira_private.order_link_audit(owner_id,order_id,occurred_at desc);
create or replace function aroeira_private.order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); current_order public.service_orders%rowtype; saved public.service_orders%rowtype;
 next_payload jsonb; amount bigint; calculated bigint; summary text;
 allowed_fields constant text[]:=array['model','plate','client','phone','color','due','notes','items'];
begin
 if actor is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 -- Quota is acquired by the sole public order entry point before any row locks.
 if p_id is null or length(p_id) not between 1 and 100 or p_action is null or p_action not in ('create','edit','advance','receive')
 or jsonb_typeof(p_fields) is distinct from 'object' or octet_length(p_fields::text)>32768 then raise exception 'Operação inválida' using errcode='23514'; end if;
 if p_action in ('create','edit') then
  if exists(select 1 from jsonb_object_keys(p_fields) k where not(k=any(allowed_fields))) then raise exception 'Campo não permitido' using errcode='23514'; end if;
  if jsonb_typeof(p_fields->'items') is distinct from 'array' then raise exception 'Informe os serviços' using errcode='23514'; end if;
  if jsonb_array_length(p_fields->'items') not between 1 and 50 then raise exception 'Quantidade de serviços inválida' using errcode='23514'; end if;
  if exists(select 1 from jsonb_array_elements(p_fields->'items') as l(i) where jsonb_typeof(i) is distinct from 'object'
  or jsonb_typeof(i->'name') is distinct from 'string' or length(btrim(i->>'name')) not between 1 and 200
  or jsonb_typeof(i->'cents') is distinct from 'number' or (i->>'cents') !~ '^[0-9]{1,10}$') then raise exception 'Serviço inválido' using errcode='23514'; end if;
  select sum((i->>'cents')::bigint),string_agg(btrim(i->>'name'),' · ' order by n) into calculated,summary from jsonb_array_elements(p_fields->'items') with ordinality as l(i,n);
  if calculated>1000000000 then raise exception 'Valor inválido' using errcode='23514'; end if;
  -- Normalize service fields; discard unexpected nested properties.
  p_fields:=p_fields||jsonb_build_object('items',(select jsonb_agg(jsonb_build_object('name',btrim(i->>'name'),'cents',(i->>'cents')::bigint) order by n) from jsonb_array_elements(p_fields->'items') with ordinality as l(i,n)));
 end if;
 if p_action='create' then
  if p_revision is not null then raise exception 'Revisão inválida' using errcode='23514'; end if;
  next_payload:=p_fields||jsonb_build_object('id',p_id,'status',0,'paid',0,'cents',calculated,'service',summary);
  insert into public.service_orders(owner_id,id,payload) values(actor,p_id,next_payload) returning * into saved;
 else
  if p_revision is null or p_revision<1 then raise exception 'Revisão obrigatória' using errcode='23514'; end if;
  select * into current_order from public.service_orders where owner_id=actor and id=p_id for update;
  if not found then raise exception 'Ordem indisponível' using errcode='42501'; end if;
  if current_order.revision<>p_revision then raise exception 'Ordem atualizada em outro dispositivo' using errcode='40001'; end if;
  next_payload:=current_order.payload;
  if p_action='edit' then
   if current_order.status=3 then raise exception 'Ordem entregue não pode ser editada' using errcode='23514'; end if;
   next_payload:=(next_payload-allowed_fields)||p_fields||jsonb_build_object('cents',calculated,'service',summary);
  elsif p_action='advance' then
   if p_fields<>'{}'::jsonb or current_order.status>=3 then raise exception 'Transição inválida' using errcode='23514'; end if;
   next_payload:=next_payload||jsonb_build_object('status',current_order.status+1);
  elsif p_action='receive' then
   if (p_fields-'amount')<>'{}'::jsonb or jsonb_typeof(p_fields->'amount') is distinct from 'number' or (p_fields->>'amount') !~ '^[0-9]{1,10}$' then raise exception 'Valor inválido' using errcode='23514'; end if;
   amount:=(p_fields->>'amount')::bigint;
   if amount<=0 or amount>(next_payload->>'cents')::bigint-coalesce((next_payload->>'paid')::bigint,0) then raise exception 'Valor fora do saldo' using errcode='23514'; end if;
   next_payload:=next_payload||jsonb_build_object('paid',coalesce((next_payload->>'paid')::bigint,0)+amount);
  end if;
  update public.service_orders set payload=next_payload where owner_id=actor and id=p_id and revision=p_revision returning * into saved;
  if not found then raise exception 'Ordem atualizada em outro dispositivo' using errcode='40001'; end if;
 end if;
 return jsonb_build_object('id',saved.id,'payload',saved.payload,'revision',saved.revision);
end;
$$;

create or replace function aroeira_private.smart_order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb,p_vehicle_id uuid,p_vehicle_revision bigint,p_customer_id uuid,p_customer_revision bigint,p_register boolean,p_catalog_ids jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); c public.customers%rowtype; s public.service_catalog%rowtype; v public.registered_vehicles%rowtype; r jsonb; old_order public.service_orders%rowtype; ids uuid[]:=array[]::uuid[]; raw jsonb; sid uuid; n integer:=0; name_snapshot text; new_c uuid; new_v uuid:=p_vehicle_id; new_v_rev bigint:=p_vehicle_revision; reg jsonb; links jsonb; old_links jsonb; matched_count integer; previous_count integer;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if p_id is null or length(p_id) not between 1 and 100 or p_action is null or p_action not in ('create','edit','advance','receive') or jsonb_typeof(p_fields) is distinct from 'object' or octet_length(p_fields::text)>32768 then raise exception 'Operação inválida' using errcode='23514';end if;
 if p_action='create' and p_revision is not null or p_action<>'create' and coalesce(p_revision,0)<1 then raise exception 'Revisão inválida' using errcode='23514';end if;
 if (p_vehicle_id is null)<>(p_vehicle_revision is null) or (p_action<>'create' and p_vehicle_id is not null) then raise exception 'Vínculo inválido' using errcode='23514';end if;
 -- Serialize account writes consistently before acquiring order, catalog or registry locks.
 perform aroeira_private.enforce_write_budget();
 if p_register is null or (p_action is distinct from 'create' and (p_register or p_customer_id is not null or p_customer_revision is not null)) or (p_customer_id is null)<>(p_customer_revision is null) or (p_register and p_vehicle_id is not null) then raise exception 'Vínculo inválido' using errcode='23514';end if;
 if p_action in ('create','edit') then
  if jsonb_typeof(p_fields->'plate') is distinct from 'string' or upper(btrim(p_fields->>'plate')) !~ '^[A-Z]{3}-?[0-9][A-Z0-9][0-9]{2}$' then raise exception 'Placa inválida' using errcode='23514';end if;
  p_fields:=jsonb_set(p_fields,'{plate}',to_jsonb(upper(btrim(p_fields->>'plate'))));
  if jsonb_typeof(p_catalog_ids) is distinct from 'array' or jsonb_typeof(p_fields->'items') is distinct from 'array' then raise exception 'Serviços inválidos' using errcode='23514';end if;
  if jsonb_array_length(p_catalog_ids)<>jsonb_array_length(p_fields->'items') or jsonb_array_length(p_catalog_ids) not between 1 and 50 then raise exception 'Serviços inválidos' using errcode='23514';end if;
  if p_action='edit' then
   select * into old_order from public.service_orders where owner_id=actor and id=p_id for update;
   if not found or old_order.revision is distinct from p_revision then raise exception 'Ordem desatualizada' using errcode='40001';end if;
   if old_order.status=3 then raise exception 'Ordem entregue não pode ser editada' using errcode='23514';end if;
   -- A linked identity cannot silently disappear through a normal edit.
   if (old_order.vehicle_id is not null or old_order.customer_id is not null) and upper(regexp_replace(p_fields->>'plate','[^a-zA-Z0-9]','','g')) is distinct from old_order.plate_key
    or old_order.customer_id is not null and lower(btrim(p_fields->>'client')) is distinct from lower(btrim(old_order.payload->>'client')) then
    raise exception 'Identificação vinculada: altere o cadastro separadamente' using errcode='23514',detail='linked_identity';
   end if;
   select coalesce(jsonb_agg(jsonb_build_object('line_position',line_position,'service_id',service_id) order by line_position),'[]'::jsonb) into old_links from public.order_service_catalog_links where owner_id=actor and order_id=p_id;
  end if;
  for raw in select value from jsonb_array_elements(p_catalog_ids) loop
   sid:=null;
   if raw<>'null'::jsonb then
    if jsonb_typeof(raw)<>'string' then raise exception 'Serviço inválido' using errcode='23514';end if;
    begin sid:=(raw#>>'{}')::uuid;exception when invalid_text_representation then raise exception 'Serviço inválido' using errcode='23514';end;
    name_snapshot:=btrim(p_fields->'items'->n->>'name');
    select * into s from public.service_catalog where owner_id=actor and id=sid for share;
    if not found then raise exception 'Serviço indisponível' using errcode='42501';end if;
    if not(s.active and s.name=name_snapshot) then
     -- A historical line may be retained/reordered and repriced, but not duplicated.
     select count(*) into previous_count from public.order_service_catalog_links l where l.owner_id=actor and l.order_id=p_id and l.service_id=sid and old_order.payload->'items'->l.line_position->>'name'=name_snapshot;
     select count(*)+1 into matched_count from generate_subscripts(ids,1) as j where ids[j]=sid and btrim(p_fields->'items'->(j-1)->>'name')=name_snapshot;
     if p_action<>'edit' or previous_count<matched_count then raise exception 'Serviço inativo ou alterado' using errcode='23514';end if;
    end if;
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
 if p_action='edit' and old_links is distinct from links then
  insert into aroeira_private.order_link_audit(owner_id,actor_id,order_id,revision,previous_links,current_links) values(actor,actor,p_id,(r->>'revision')::bigint,old_links,links);
 end if;
 return r||jsonb_build_object('order_service_catalog_links',links);
end$$;

notify pgrst,'reload schema';
commit;