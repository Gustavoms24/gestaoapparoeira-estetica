-- Part 2: staged only. Apply transactionally after testing on an isolated database.
begin;
alter table public.service_orders enable row level security;
revoke all on public.service_orders from public, anon, authenticated;
grant select on public.service_orders to authenticated;
grant insert(id,payload) on public.service_orders to authenticated;
grant update(payload) on public.service_orders to authenticated;
-- Preserve existing owner-only SELECT/INSERT/UPDATE policies.
create schema if not exists aroeira_private;
revoke all on schema aroeira_private from public, anon, authenticated;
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
 if exists(select 1 from jsonb_object_keys(p) k where k not in ('id','model','plate','service','cents','status','entry','delivery','start','finish','client','phone','color','due','items','paid','notes','quality')) then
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
 -- The server, not the device clock, sets lifecycle timestamps.
 if tg_op='INSERT' then
   if s<>0 or paid<>0 then raise exception 'Ordem deve iniciar aguardando e sem recebimentos' using errcode='23514'; end if;
   p := (p - array['entry','start','finish','delivery','quality']) || jsonb_build_object('entry',ts);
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
revoke execute on function aroeira_private.guard_order() from public,anon,authenticated;
drop trigger if exists aroeira_guard_order on public.service_orders;
create trigger aroeira_guard_order before insert or update of payload on public.service_orders for each row execute function aroeira_private.guard_order();
commit;
