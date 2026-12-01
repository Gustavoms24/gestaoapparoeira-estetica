-- Part 3: staged. Apply after 02_order_integrity.sql only at coordinated release.
begin;
create table aroeira_private.order_audit (
 event_id bigint generated always as identity primary key,
 owner_id uuid not null, actor_id uuid not null, order_id text not null,
 event_type text not null check(event_type in ('created','edited','status_changed','payment_recorded')),
 occurred_at timestamptz not null default clock_timestamp(),
 old_revision bigint, new_revision bigint not null, changed_fields text[] not null,
 previous_values jsonb, current_values jsonb not null
);
alter table aroeira_private.order_audit enable row level security;
revoke all on aroeira_private.order_audit from public,anon,authenticated;
create index order_audit_owner_time on aroeira_private.order_audit(owner_id,occurred_at desc);
create index order_audit_order_time on aroeira_private.order_audit(owner_id,order_id,occurred_at desc);
-- No customer names, phone numbers or free-text notes copied to audit snapshots.
create function aroeira_private.audit_snapshot(p jsonb) returns jsonb
language sql immutable security invoker set search_path='' as $$
 select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) from jsonb_each(p)
 where key in ('status','cents','paid','entry','start','finish','delivery','quality','due');
$$;
revoke execute on function aroeira_private.audit_snapshot(jsonb) from public,anon,authenticated;
create function aroeira_private.capture_order_audit() returns trigger
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); before_payload jsonb; kind text; changed text[];
begin
 if actor is null or actor is distinct from new.owner_id then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 if tg_op='INSERT' then before_payload:='{}'::jsonb;kind:='created';
 else
  before_payload:=old.payload;
  if old.payload=new.payload then return new; end if;
  kind:=case when old.status<>new.status then 'status_changed' when coalesce((old.payload->>'paid')::bigint,0)<>coalesce((new.payload->>'paid')::bigint,0) then 'payment_recorded' else 'edited' end;
 end if;
 select coalesce(array_agg(k order by k),array[]::text[]) into changed
 from (select jsonb_object_keys(before_payload) as k union select jsonb_object_keys(new.payload) as k) keys
 where (before_payload->k) is distinct from (new.payload->k);
 insert into aroeira_private.order_audit(owner_id,actor_id,order_id,event_type,old_revision,new_revision,changed_fields,previous_values,current_values)
 values(new.owner_id,actor,new.id,kind,case when tg_op='UPDATE' then old.revision else null end,new.revision,changed,
 case when tg_op='UPDATE' then aroeira_private.audit_snapshot(before_payload) else null end,aroeira_private.audit_snapshot(new.payload));
 return new;
end;
$$;
revoke execute on function aroeira_private.capture_order_audit() from public,anon,authenticated;
create trigger aroeira_order_audit after insert or update of payload on public.service_orders for each row execute function aroeira_private.capture_order_audit();
-- The private implementation intentionally has write privileges denied to the caller.
create function aroeira_private.order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); current_order public.service_orders%rowtype; saved public.service_orders%rowtype;
 next_payload jsonb; amount bigint; calculated bigint; summary text;
 allowed_fields constant text[]:=array['model','plate','client','phone','color','due','notes','items'];
begin
 if actor is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 perform aroeira_private.enforce_write_budget();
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
revoke execute on function aroeira_private.order_command(text,text,bigint,jsonb) from public,anon,authenticated;
grant usage on schema aroeira_private to authenticated;
grant execute on function aroeira_private.order_command(text,text,bigint,jsonb) to authenticated;
create function public.aroeira_order_command(p_id text,p_action text,p_revision bigint,p_fields jsonb)
returns jsonb language sql security invoker set search_path='' as $$
 select aroeira_private.order_command(p_id,p_action,p_revision,p_fields);
$$;
revoke execute on function public.aroeira_order_command(text,text,bigint,jsonb) from public,anon,authenticated;
grant execute on function public.aroeira_order_command(text,text,bigint,jsonb) to authenticated;
revoke insert,update,delete,truncate on public.service_orders from public,anon,authenticated;
revoke insert(id,payload),update(payload) on public.service_orders from public,anon,authenticated;
drop policy if exists order_insert on public.service_orders;
drop policy if exists order_update on public.service_orders;
notify pgrst,'reload schema';
commit;
