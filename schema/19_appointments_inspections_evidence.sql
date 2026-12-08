-- Appointments, immutable inspections and private vehicle evidence.
begin;
create table aroeira_private.appointments(
 owner_id uuid not null references aroeira_private.allowed_accounts(user_id), id uuid not null,
 customer_id uuid not null, vehicle_id uuid not null, starts_at timestamptz not null, ends_at timestamptz not null,
 notes text not null default '' check(length(notes)<=1000), state text not null default 'scheduled' check(state in ('scheduled','confirmed','cancelled','converted')),
 order_id text, revision bigint not null default 1, actor_id uuid not null, updated_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,id), foreign key(owner_id,customer_id) references public.customers(owner_id,id),
 foreign key(owner_id,vehicle_id) references public.registered_vehicles(owner_id,id),
 foreign key(owner_id,order_id) references public.service_orders(owner_id,id),
 unique(owner_id,order_id),check(ends_at>starts_at and ends_at<=starts_at+interval '12 hours'),check((state='converted')=(order_id is not null)));
create index appointments_period on aroeira_private.appointments(owner_id,starts_at);
create table aroeira_private.vehicle_inspections(
 owner_id uuid not null, order_id text not null, phase text not null check(phase in ('entry','exit')),
 items jsonb not null, notes text not null check(length(notes)<=2000), actor_id uuid not null,
 created_at timestamptz not null default clock_timestamp(), primary key(owner_id,order_id,phase),
 foreign key(owner_id,order_id) references public.service_orders(owner_id,id));
create table aroeira_private.vehicle_evidence(
 owner_id uuid not null, id uuid not null, order_id text not null, phase text not null check(phase in ('entry','exit')),
 caption text not null check(length(caption)<=200), contents bytea not null check(octet_length(contents) between 5 and 400000),
 actor_id uuid not null, created_at timestamptz not null default clock_timestamp(), primary key(owner_id,id),
 foreign key(owner_id,order_id) references public.service_orders(owner_id,id));
create index vehicle_evidence_order on aroeira_private.vehicle_evidence(owner_id,order_id,phase);
alter table aroeira_private.appointments enable row level security;
alter table aroeira_private.vehicle_inspections enable row level security;
alter table aroeira_private.vehicle_evidence enable row level security;
revoke all on aroeira_private.appointments,aroeira_private.vehicle_inspections,aroeira_private.vehicle_evidence from public,anon,authenticated;
create function aroeira_private.operations_request(op text,a jsonb,token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare w uuid:=aroeira_private.workspace_owner(); actor uuid:=auth.uid(); admin boolean:=coalesce(aroeira_private.admin_valid(token),false);
 k uuid; cid uuid; vid uuid; start_at timestamptz; end_at timestamptz; d date; n text; st text; rev bigint; p aroeira_private.appointments%rowtype;
 c public.customers%rowtype; v public.registered_vehicles%rowtype; s public.service_catalog%rowtype; o public.service_orders%rowtype;
 oid text; phase_key text; fields jsonb; ids jsonb; items jsonb:='[]'; item jsonb; key text; price bigint; result jsonb;
 photo bytea; evidence aroeira_private.vehicle_evidence%rowtype; inspection aroeira_private.vehicle_inspections%rowtype;
 keys text[]:=array['body','glass','wheels','interior','lights','accessories'];
begin
 if w is null or actor is null then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if jsonb_typeof(a) is distinct from 'object' or octet_length(a::text)>(case when op='photo_save' then 550000 else 32768 end) then raise exception 'Dados inválidos' using errcode='23514';end if;
 if op='agenda_list' then
  d:=(a->>'day')::date;if d is null then raise exception 'Data inválida' using errcode='23514';end if;
  return coalesce((select jsonb_agg(q.row order by q.starts_at,q.id) from (select ap.id,ap.starts_at,to_jsonb(ap)-'owner_id'-'actor_id'||jsonb_build_object('client',cc.name,'plate',vv.plate,'model',vv.model,'category',vv.category) row from aroeira_private.appointments ap join public.customers cc on (cc.owner_id,cc.id)=(ap.owner_id,ap.customer_id) join public.registered_vehicles vv on (vv.owner_id,vv.id)=(ap.owner_id,ap.vehicle_id) where ap.owner_id=w and ap.starts_at<((d+1)::timestamp at time zone 'America/Sao_Paulo') and ap.ends_at>(d::timestamp at time zone 'America/Sao_Paulo') order by ap.starts_at,ap.id limit 201) q),'[]');
 elsif op in ('agenda_save','agenda_state','agenda_convert') then
  k:=(a->>'id')::uuid;rev:=(a->>'revision')::bigint;
  if k is null then raise exception 'Identificador inválido' using errcode='23514';end if;
  -- Serialize workspace mutations in the same order as the existing order RPC.
  perform aroeira_private.enforce_write_budget();
  perform pg_advisory_xact_lock(hashtextextended(w::text,190012));
  select * into p from aroeira_private.appointments where owner_id=w and id=k for update;
  if op='agenda_convert' and p.state='converted' then return jsonb_build_object('order_id',p.order_id);end if;
  if p.id is not null and p.revision is distinct from rev or p.id is null and (rev is not null or op<>'agenda_save') then raise exception 'Agendamento desatualizado' using errcode='40001';end if;
  if p.state in ('cancelled','converted') then raise exception 'Agendamento encerrado' using errcode='23514';end if;
  if op='agenda_save' then
   cid:=(a->>'customer_id')::uuid;vid:=(a->>'vehicle_id')::uuid;start_at:=(a->>'starts_at')::timestamptz;end_at:=(a->>'ends_at')::timestamptz;n:=coalesce(btrim(a->>'notes'),'');
   if cid is null or vid is null or start_at is null or end_at is null or start_at<clock_timestamp()-interval '5 minutes' or start_at>clock_timestamp()+interval '365 days' or end_at<=start_at or end_at>start_at+interval '12 hours' or length(n)>1000 then raise exception 'Horário inválido' using errcode='23514';end if;
   if not exists(select 1 from public.registered_vehicles vv join public.customers cc on (cc.owner_id,cc.id)=(vv.owner_id,vv.customer_id) where vv.owner_id=w and vv.id=vid and cc.id=cid and vv.active and cc.active) then raise exception 'Vínculo indisponível' using errcode='23514';end if;
   if exists(select 1 from aroeira_private.appointments x where x.owner_id=w and x.vehicle_id=vid and x.id<>k and x.state in ('scheduled','confirmed') and x.starts_at<end_at and x.ends_at>start_at) then raise exception 'Veículo já agendado neste horário' using errcode='23505';end if;
   if p.id is null then insert into aroeira_private.appointments(owner_id,id,customer_id,vehicle_id,starts_at,ends_at,notes,actor_id) values(w,k,cid,vid,start_at,end_at,n,actor) returning * into p;
   else update aroeira_private.appointments set customer_id=cid,vehicle_id=vid,starts_at=start_at,ends_at=end_at,notes=n,state='scheduled',actor_id=actor,revision=revision+1,updated_at=clock_timestamp() where owner_id=w and id=k returning * into p;end if;
  elsif op='agenda_state' then
   st:=a->>'state';if st is null or st not in ('confirmed','cancelled') then raise exception 'Estado inválido' using errcode='23514';end if;
   update aroeira_private.appointments set state=st,actor_id=actor,revision=revision+1,updated_at=clock_timestamp() where owner_id=w and id=k returning * into p;
  else
   select * into v from public.registered_vehicles where owner_id=w and id=p.vehicle_id and active for share;
   select * into c from public.customers where owner_id=w and id=p.customer_id and active for share;
   if v.id is null or c.id is null or v.customer_id is distinct from c.id or v.category is null then raise exception 'Confira cadastro e categoria do veículo' using errcode='23514';end if;
   ids:=a->'catalog_ids';if jsonb_typeof(ids) is distinct from 'array' or jsonb_array_length(ids) not between 1 and 50 then raise exception 'Selecione serviços' using errcode='23514';end if;
   for item in select value from jsonb_array_elements(ids) loop
    select * into s from public.service_catalog where owner_id=w and id=(item#>>'{}')::uuid and active for share;
    price:=case v.category when 'moto' then s.moto_cents when 'small' then s.small_cents when 'medium' then s.medium_cents end;
    if s.id is null or price is null then raise exception 'Serviço sem preço' using errcode='23514';end if;
    items:=items||jsonb_build_array(jsonb_build_object('name',s.name,'cents',price));
   end loop;
   -- The current catalog price must match what the operator explicitly reviewed.
   if items is distinct from a->'items' then raise exception 'Catálogo alterado; revise os valores' using errcode='40001';end if;
   oid:='appointment-'||k::text;
   fields:=jsonb_build_object('plate',v.plate,'model',v.model,'client',c.name,'phone',coalesce(c.phone,''),'color',coalesce(v.color,''),'vehicleCategory',v.category,'items',items,'notes',p.notes);
   result:=aroeira_private.smart_order_command_base(oid,'create',null,fields,v.id,v.revision,c.id,c.revision,false,ids);
   update aroeira_private.appointments set state='converted',order_id=oid,actor_id=actor,revision=revision+1,updated_at=clock_timestamp() where owner_id=w and id=k;
   return jsonb_build_object('order_id',oid);
  end if;
  return to_jsonb(p)-'owner_id'-'actor_id';
 end if;
 oid:=a->>'order_id';phase_key:=a->>'phase';
 select * into o from public.service_orders where owner_id=w and id=oid;
 if o.id is null or (not admin and not aroeira_private.operator_order_access(oid)) then raise exception 'Ordem indisponível' using errcode='42501';end if;
 if op='evidence_list' then
  return jsonb_build_object('inspections',coalesce((select jsonb_agg(to_jsonb(i)-'owner_id'-'actor_id' order by i.phase) from aroeira_private.vehicle_inspections i where i.owner_id=w and i.order_id=oid),'[]'),
   'photos',coalesce((select jsonb_agg(to_jsonb(e)-'owner_id'-'actor_id'-'contents' order by e.created_at,e.id) from aroeira_private.vehicle_evidence e where e.owner_id=w and e.order_id=oid),'[]'));
 elsif op='photo_get' then
  select * into evidence from aroeira_private.vehicle_evidence where owner_id=w and order_id=oid and id=(a->>'id')::uuid;
  if not found then raise exception 'Foto indisponível' using errcode='42501';end if;
  return jsonb_build_object('contents',replace(encode(evidence.contents,'base64'),E'\n',''));
 end if;
 if op not in ('inspection_save','photo_save') or phase_key is null or phase_key not in ('entry','exit') then raise exception 'Operação inválida' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 select * into o from public.service_orders where owner_id=w and id=oid for update;
 if not found or o.status=3 or (phase_key='entry' and o.status not in (0,1)) or (phase_key='exit' and o.status<>2) then raise exception 'Fase encerrada ou indisponível' using errcode='23514';end if;
 if op='inspection_save' then
  fields:=a->'items';n:=coalesce(btrim(a->>'notes'),'');
  if jsonb_typeof(fields) is distinct from 'object' or length(n)>2000 or (select count(*) from jsonb_object_keys(fields))<>6 then raise exception 'Checklist inválido' using errcode='23514';end if;
  foreach key in array keys loop
   if fields->>key is null or fields->>key not in ('ok','damage','na') then raise exception 'Item inválido' using errcode='23514';end if;
  end loop;
  if exists(select 1 from jsonb_each_text(fields) j where j.value='damage') and n='' then raise exception 'Descreva as avarias' using errcode='23514';end if;
  select * into inspection from aroeira_private.vehicle_inspections i where i.owner_id=w and i.order_id=oid and i.phase=phase_key;
  if found then
   if inspection.items=fields and inspection.notes=n then return jsonb_build_object('ok',true);end if;
   raise exception 'Checklist já finalizado' using errcode='40001';
  end if;
  insert into aroeira_private.vehicle_inspections(owner_id,order_id,phase,items,notes,actor_id) values(w,oid,phase_key,fields,n,actor);
 else
  k:=(a->>'id')::uuid;n:=coalesce(btrim(a->>'caption'),'');
  if k is null or length(n)>200 or a->>'contents' is null or length(a->>'contents')>533336 then raise exception 'Foto inválida' using errcode='23514';end if;
  photo:=decode(a->>'contents','base64');
  if octet_length(photo) not between 5 and 400000 or substring(photo from 1 for 3)<>decode('ffd8ff','hex') or substring(photo from octet_length(photo)-1 for 2)<>decode('ffd9','hex') then raise exception 'JPEG inválido' using errcode='23514';end if;
  select * into evidence from aroeira_private.vehicle_evidence where owner_id=w and id=k;
  if found then
   if evidence.order_id=oid and evidence.phase=phase_key and evidence.caption=n and evidence.contents=photo then return jsonb_build_object('ok',true);end if;
   raise exception 'Identificador já utilizado' using errcode='23514';
  end if;
  if (select count(*) from aroeira_private.vehicle_evidence e where e.owner_id=w and e.order_id=oid and e.phase=phase_key)>=8 then raise exception 'Limite de fotos por fase' using errcode='23514';end if;
  insert into aroeira_private.vehicle_evidence(owner_id,id,order_id,phase,caption,contents,actor_id) values(w,k,oid,phase_key,n,photo,actor);
 end if;
 return jsonb_build_object('ok',true);
end$$;
revoke execute on function aroeira_private.operations_request(text,jsonb,text) from public,anon,authenticated;
grant execute on function aroeira_private.operations_request(text,jsonb,text) to authenticated;
create function public.aroeira_operations_request(p_operation text,p_args jsonb,p_token text default null) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.operations_request(p_operation,p_args,p_token)$$;
revoke execute on function public.aroeira_operations_request(text,jsonb,text) from public,anon,authenticated;
grant execute on function public.aroeira_operations_request(text,jsonb,text) to authenticated;
notify pgrst,'reload schema';
commit;
