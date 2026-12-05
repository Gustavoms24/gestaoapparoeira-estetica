-- Stage 3. Apply after 10 and 11. No guessed prices or historical rewrites.
begin;
alter table public.service_catalog add column moto_cents bigint check(moto_cents between 0 and 1000000000), add column small_cents bigint check(small_cents between 0 and 1000000000), add column medium_cents bigint check(medium_cents between 0 and 1000000000);
alter table public.registered_vehicles add column category text check(category in ('moto','small','medium'));
create or replace function aroeira_private.guard_order()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 p jsonb := new.payload;
 old_status integer;
 s integer;
 ts bigint := floor(extract(epoch from clock_timestamp())*1000)::bigint;
 total bigint;
 paid bigint;
 line jsonb;
 calculated bigint := 0;
begin
 if auth.uid() is null or new.owner_id is distinct from auth.uid() then
   raise exception 'Operação não autorizada' using errcode='42501';
 end if;
 if jsonb_typeof(p) is distinct from 'object' or octet_length(p::text)>32768 then
   raise exception 'Dados da ordem inválidos' using errcode='23514';
 end if;
 if exists(select 1 from jsonb_object_keys(p) k where k not in ('id','model','plate','service','cents','status','entry','delivery','start','finish','client','phone','color','due','items','paid','notes','quality','vehicleCategory')) then
   raise exception 'Campo não permitido' using errcode='23514';
 end if;
 if jsonb_typeof(p->'id') is distinct from 'string' or p->>'id' is distinct from new.id
   or jsonb_typeof(p->'model') is distinct from 'string' or length(btrim(p->>'model')) not between 1 and 120
   or jsonb_typeof(p->'plate') is distinct from 'string' or upper(regexp_replace(p->>'plate','[^a-zA-Z0-9]','','g')) !~ '^[A-Z]{3}[0-9][A-Z0-9][0-9]{2}$'
   or jsonb_typeof(p->'client') is distinct from 'string' or length(btrim(p->>'client')) not between 1 and 160 then
   raise exception 'Identificação inválida' using errcode='23514';
 end if;
 if jsonb_typeof(p->'status') is distinct from 'number' or (p->>'status') !~ '^[0-3]$'
   or jsonb_typeof(p->'cents') is distinct from 'number' or (p->>'cents') !~ '^[0-9]{1,10}$'
   or (p ? 'paid' and (jsonb_typeof(p->'paid') is distinct from 'number' or (p->>'paid') !~ '^[0-9]{1,10}$')) then
   raise exception 'Valores ou status inválidos' using errcode='23514';
 end if;
 s := (p->>'status')::integer;
 total := (p->>'cents')::bigint;
 paid := coalesce((p->>'paid')::bigint,0);
 if total>1000000000 or paid>total then raise exception 'Valor financeiro inválido' using errcode='23514'; end if;
 if jsonb_typeof(p->'items') is distinct from 'array' then raise exception 'Informe os serviços' using errcode='23514'; end if;
 if jsonb_array_length(p->'items') not between 1 and 50 then raise exception 'Quantidade de serviços inválida' using errcode='23514'; end if;
 for line in select value from jsonb_array_elements(p->'items') loop
   if jsonb_typeof(line) is distinct from 'object' or jsonb_typeof(line->'name') is distinct from 'string'
     or length(btrim(line->>'name')) not between 1 and 200 or jsonb_typeof(line->'cents') is distinct from 'number'
     or (line->>'cents') !~ '^[0-9]{1,10}$' then raise exception 'Serviço inválido' using errcode='23514'; end if;
   calculated := calculated+(line->>'cents')::bigint;
 end loop;
 if calculated<>total then raise exception 'Total diferente da soma dos serviços' using errcode='23514'; end if;
 if exists(select 1 from jsonb_each(p) e where e.key in ('phone','color','notes') and (jsonb_typeof(e.value)<>'string' or length(e.value#>>'{}')>case when e.key='notes' then 4000 else 160 end)) then
   raise exception 'Texto inválido' using errcode='23514';
 end if;
 if p ? 'due' and (jsonb_typeof(p->'due') is distinct from 'number' or (p->>'due') !~ '^[0-9]{1,14}$') then raise exception 'Prazo inválido' using errcode='23514'; end if;
 if p?'vehicleCategory' and (jsonb_typeof(p->'vehicleCategory') is distinct from 'string' or p->>'vehicleCategory' not in ('moto','small','medium')) then raise exception 'Categoria inválida' using errcode='23514';end if;
 -- The server, not the device clock, sets lifecycle timestamps.
 if tg_op='INSERT' then
   if s<>0 or paid<>0 then raise exception 'Estado de criação inválido ou recebimento antecipado' using errcode='23514'; end if;
   p := (p - array['entry','start','finish','delivery','quality']) || jsonb_build_object('entry',ts,'start',ts,'status',1);
 else
   old_status := (old.payload->>'status')::integer;
   if s<old_status or s>old_status+1 then raise exception 'Transição de status inválida' using errcode='23514'; end if;
   if paid<coalesce((old.payload->>'paid')::bigint,0) then raise exception 'Estorno requer operação específica' using errcode='23514'; end if;
   if old_status=3 and (p - array['paid','entry','start','finish','delivery','quality']) is distinct from (old.payload - array['paid','entry','start','finish','delivery','quality']) then
     raise exception 'Ordem entregue não pode ser editada' using errcode='23514';
   end if;
   p := p - array['entry','start','finish','delivery','quality'];
   p := p || (select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) from jsonb_each(old.payload) where key in ('entry','start','finish','delivery','quality'));
   if s=old_status+1 then
     if s=1 then p:=p||jsonb_build_object('start',ts);
     elsif s=2 then p:=p||jsonb_build_object('finish',ts,'quality',true);
     elsif s=3 then p:=p||jsonb_build_object('delivery',ts);
     end if;
   end if;
 end if;
 new.payload:=p;
 return new;
end;
$$;


create or replace function aroeira_private.order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); current_order public.service_orders%rowtype; saved public.service_orders%rowtype;
 next_payload jsonb; amount bigint; calculated bigint; summary text;
 allowed_fields constant text[]:=array['model','plate','client','phone','color','due','notes','items','vehicleCategory'];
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


create or replace function aroeira_private.catalog_command_base(p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); s public.service_catalog%rowtype; action text; price bigint; motorcycle bigint; small_price bigint; medium_price bigint; price_key text;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 perform aroeira_private.enforce_write_budget();
 if jsonb_typeof(p_fields) is distinct from 'object' or octet_length(p_fields::text)>10000 or (p_id is null)<>(p_revision is null) or coalesce(p_revision,1)<1 then raise exception 'Dados inválidos' using errcode='23514';end if;
 if exists(select 1 from jsonb_object_keys(p_fields) k where k not in ('name','description','default_cents','active','moto_cents','small_cents','medium_cents')) or jsonb_typeof(p_fields->'name') is distinct from 'string' or length(btrim(p_fields->>'name')) not between 1 and 200 or jsonb_typeof(p_fields->'default_cents') is distinct from 'number' or (p_fields->>'default_cents') !~ '^[0-9]{1,10}$' or jsonb_typeof(p_fields->'active') is distinct from 'boolean' or (p_fields?'description' and jsonb_typeof(p_fields->'description') not in ('string','null')) or length(coalesce(p_fields->>'description',''))>2000 then raise exception 'Serviço inválido' using errcode='23514';end if;
 if not(p_fields?'moto_cents' and p_fields?'small_cents' and p_fields?'medium_cents') then raise exception 'Informe os preços por categoria' using errcode='23514';end if;
 foreach price_key in array array['moto_cents','small_cents','medium_cents'] loop
 if jsonb_typeof(p_fields->price_key) not in ('number','null') or (p_fields->>price_key is not null and ((p_fields->>price_key) !~ '^[0-9]{1,10}$' or (p_fields->>price_key)::bigint>1000000000)) then raise exception 'Preço por categoria inválido' using errcode='23514';end if;
 end loop;
 motorcycle:=(p_fields->>'moto_cents')::bigint;small_price:=(p_fields->>'small_cents')::bigint;medium_price:=(p_fields->>'medium_cents')::bigint;
 if (p_fields->>'active')::boolean and coalesce(motorcycle,small_price,medium_price) is null then raise exception 'Informe ao menos um preço para ativar' using errcode='23514';end if;
 price:=coalesce(small_price,medium_price,motorcycle,0);
 if price>1000000000 then raise exception 'Preço inválido' using errcode='23514';end if;
 if p_id is null then
  insert into public.service_catalog(owner_id,name,description,default_cents,active,moto_cents,small_cents,medium_cents) values(actor,btrim(p_fields->>'name'),nullif(btrim(p_fields->>'description'),''),price,(p_fields->>'active')::boolean,motorcycle,small_price,medium_price) returning * into s;action:='create';
 else
  update public.service_catalog set name=btrim(p_fields->>'name'),description=nullif(btrim(p_fields->>'description'),''),default_cents=price,moto_cents=motorcycle,small_cents=small_price,medium_cents=medium_price,active=(p_fields->>'active')::boolean,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=p_id and revision=p_revision returning * into s;
  if not found then raise exception 'Cadastro desatualizado' using errcode='40001';end if;action:='edit';
 end if;
 insert into aroeira_private.registry_audit(actor_id,entity,record_id,action,revision) values(actor,'service',s.id,action,s.revision);
 return to_jsonb(s)-'owner_id';
end$$;

create or replace function aroeira_private.registry_command_base(p_entity text,p_id uuid,p_revision bigint,p_fields jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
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
  if exists(select 1 from jsonb_object_keys(p_fields) k where k not in ('plate','model','brand','color','customer_id','category')) or jsonb_typeof(p_fields->'plate') is distinct from 'string' or jsonb_typeof(p_fields->'model') is distinct from 'string' or length(btrim(p_fields->>'model')) not between 1 and 120 or exists(select 1 from jsonb_each(p_fields) e where e.key in ('brand','color') and (jsonb_typeof(e.value) not in ('string','null') or length(e.value#>>'{}')>80)) or (p_fields ? 'customer_id' and jsonb_typeof(p_fields->'customer_id') not in ('string','null')) then raise exception 'Veículo inválido' using errcode='23514';end if;
  if p_fields?'category' and (jsonb_typeof(p_fields->'category') not in ('string','null') or (p_fields->>'category' is not null and p_fields->>'category' not in ('moto','small','medium'))) then raise exception 'Categoria inválida' using errcode='23514';end if;
  normalized_plate:=upper(replace(btrim(p_fields->>'plate'),'-',''));
  if normalized_plate !~ '^[A-Z]{3}[0-9][A-Z0-9][0-9]{2}$' then raise exception 'Placa inválida' using errcode='23514';end if;
  if nullif(p_fields->>'customer_id','') is not null then
   begin cid:=(p_fields->>'customer_id')::uuid;exception when invalid_text_representation then raise exception 'Cliente inválido' using errcode='23514';end;
   if not exists(select 1 from public.customers where owner_id=actor and id=cid and active) then raise exception 'Cliente indisponível' using errcode='42501';end if;
  end if;
  if p_id is null then insert into public.registered_vehicles(owner_id,customer_id,plate,model,brand,color,category) values(actor,cid,substr(normalized_plate,1,3)||'-'||substr(normalized_plate,4),btrim(p_fields->>'model'),nullif(btrim(p_fields->>'brand'),''),nullif(btrim(p_fields->>'color'),''),p_fields->>'category') returning * into v;
  else update public.registered_vehicles set customer_id=cid,plate=substr(normalized_plate,1,3)||'-'||substr(normalized_plate,4),model=btrim(p_fields->>'model'),brand=nullif(btrim(p_fields->>'brand'),''),color=nullif(btrim(p_fields->>'color'),''),category=case when p_fields?'category' then p_fields->>'category' else category end,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and id=p_id and revision=p_revision returning * into v;
   if not found then raise exception 'Cadastro indisponível ou desatualizado' using errcode='40001';end if;
  end if;
  rid:=v.id;rev:=v.revision;result:=to_jsonb(v)-'owner_id';
 end if;
 insert into aroeira_private.registry_audit(actor_id,entity,record_id,action,revision) values(actor,p_entity,rid,action,rev);
 return result;
end$$;

create or replace function aroeira_private.smart_order_command_base(p_id text,p_action text,p_revision bigint,p_fields jsonb,p_vehicle_id uuid,p_vehicle_revision bigint,p_customer_id uuid,p_customer_revision bigint,p_register boolean,p_catalog_ids jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); c public.customers%rowtype; s public.service_catalog%rowtype; v public.registered_vehicles%rowtype; r jsonb; old_order public.service_orders%rowtype; ids uuid[]:=array[]::uuid[]; raw jsonb; sid uuid; n integer:=0; name_snapshot text; new_c uuid; new_v uuid:=p_vehicle_id; new_v_rev bigint:=p_vehicle_revision; reg jsonb; links jsonb; old_links jsonb; matched_count integer; previous_count integer; category text; expected_price bigint; item jsonb; historic boolean; legacy boolean:=false; previous_ids jsonb; registered_category text;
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
  category:=p_fields->>'vehicleCategory';
  if p_action='edit' and not(old_order.payload?'vehicleCategory') then
   legacy:=true;
   select jsonb_agg(to_jsonb(l.service_id) order by i.n) into previous_ids from jsonb_array_elements(old_order.payload->'items') with ordinality i(value,n) left join public.order_service_catalog_links l on l.owner_id=actor and l.order_id=p_id and l.line_position=i.n-1;
   if p_fields?'vehicleCategory' or p_fields->'items' is distinct from old_order.payload->'items' or p_catalog_ids is distinct from previous_ids then raise exception 'Serviços de ordem anterior são preservados' using errcode='23514',detail='legacy_prices';end if;
  else
   if category is null or category not in ('moto','small','medium') or jsonb_typeof(p_fields->'vehicleCategory') is distinct from 'string' then raise exception 'Selecione a categoria do veículo' using errcode='23514',detail='vehicle_category';end if;
   if p_action='edit' and category is distinct from old_order.payload->>'vehicleCategory' then raise exception 'Categoria da ordem não pode ser alterada' using errcode='23514',detail='vehicle_category';end if;
   if p_action='create' then
    select rv.category into registered_category from public.registered_vehicles rv where rv.owner_id=actor and rv.plate_key=upper(replace(p_fields->>'plate','-','')) and rv.active for share;
    if registered_category is not null and registered_category<>category then raise exception 'Categoria divergente do veículo' using errcode='23514',detail='vehicle_category';end if;
   end if;
  end if;
  for raw in select value from jsonb_array_elements(p_catalog_ids) loop
   sid:=null;item:=p_fields->'items'->n;
   if not legacy and raw='null'::jsonb then raise exception 'Selecione serviços cadastrados' using errcode='23514',detail='catalog_required';end if;
   if raw<>'null'::jsonb then
    if jsonb_typeof(raw)<>'string' then raise exception 'Serviço inválido' using errcode='23514';end if;
    begin sid:=(raw#>>'{}')::uuid;exception when invalid_text_representation then raise exception 'Serviço inválido' using errcode='23514';end;
    name_snapshot:=btrim(p_fields->'items'->n->>'name');
    select * into s from public.service_catalog where owner_id=actor and id=sid for share;
    if not found then raise exception 'Serviço indisponível' using errcode='42501';end if;
    if not legacy then
     if sid=any(ids) then raise exception 'Serviço duplicado' using errcode='23514',detail='catalog_required';end if;
     historic:=p_action='edit' and exists(select 1 from public.order_service_catalog_links l where l.owner_id=actor and l.order_id=p_id and l.service_id=sid);
     if historic then
      if not exists(select 1 from public.order_service_catalog_links l where l.owner_id=actor and l.order_id=p_id and l.service_id=sid and old_order.payload->'items'->l.line_position=item) then raise exception 'Preço histórico protegido' using errcode='23514',detail='catalog_price';end if;
     else
      expected_price:=case category when 'moto' then s.moto_cents when 'small' then s.small_cents when 'medium' then s.medium_cents end;
      if not s.active or expected_price is null or s.name is distinct from name_snapshot or item->'cents' is distinct from to_jsonb(expected_price) then raise exception 'Preço ou serviço desatualizado' using errcode='40001',detail='catalog_price';end if;
     end if;
    end if;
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
  reg:=aroeira_private.registry_command('vehicle',null,null,jsonb_build_object('plate',p_fields->>'plate','model',p_fields->>'model','color',coalesce(p_fields->>'color',''),'customer_id',new_c,'category',category));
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


revoke execute on function aroeira_private.guard_order() from public,anon,authenticated;
revoke execute on function aroeira_private.order_command(text,text,bigint,jsonb) from public,anon,authenticated;
revoke execute on function aroeira_private.catalog_command_base(uuid,bigint,jsonb) from public,anon,authenticated;
revoke execute on function aroeira_private.registry_command_base(text,uuid,bigint,jsonb) from public,anon,authenticated;
revoke execute on function aroeira_private.smart_order_command_base(text,text,bigint,jsonb,uuid,bigint,uuid,bigint,boolean,jsonb) from public,anon,authenticated;
notify pgrst,'reload schema';
commit;
