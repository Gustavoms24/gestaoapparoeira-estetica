begin;
create table public.order_communications(
 owner_id uuid not null, order_id text not null, kind text not null check(kind in ('received','ready')),
 confirmed boolean not null, confirmed_at timestamptz, revision bigint not null default 1 check(revision>0),
 updated_at timestamptz not null default clock_timestamp(),
 primary key(owner_id,order_id,kind),foreign key(owner_id,order_id) references public.service_orders(owner_id,id) on delete cascade,
 check(confirmed=(confirmed_at is not null))
);
alter table public.order_communications enable row level security;
revoke all on public.order_communications from public,anon,authenticated;
grant select on public.order_communications to authenticated;
create policy communications_owner_read on public.order_communications for select to authenticated using(owner_id=(select auth.uid()) and (select aroeira_private.is_allowed()));
create table aroeira_private.communication_audit(
 event_id bigint generated always as identity primary key, owner_id uuid not null,actor_id uuid,order_id text not null,kind text not null check(kind in ('received','ready')),action text not null check(action in ('confirm','undo','identity_changed')),revision bigint not null,occurred_at timestamptz not null default clock_timestamp()
);
alter table aroeira_private.communication_audit enable row level security;
revoke all on aroeira_private.communication_audit from public,anon,authenticated;
create index communication_audit_order_idx on aroeira_private.communication_audit(owner_id,order_id,occurred_at desc);
create trigger sync_communications after insert or update or delete on public.order_communications for each row execute function aroeira_private.bump_sync_version('orders');
create function aroeira_private.communication_phone(p text) returns text language sql immutable set search_path='' as $$select case when length(n) in (10,11) then '55'||n else n end from (select regexp_replace(coalesce(p,''),'[^0-9]','','g') n) s;$$;
revoke execute on function aroeira_private.communication_phone(text) from public,anon,authenticated;
create function aroeira_private.communication_command(p_order_id text,p_kind text,p_confirmed boolean,p_revision bigint,p_phone text,p_client text,p_plate text) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); o public.service_orders%rowtype;c public.order_communications%rowtype;phone text;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if p_order_id is null or length(p_order_id) not between 1 and 100 or p_kind is null or p_kind not in ('received','ready') or p_confirmed is null or p_revision is null or p_revision<0 or length(coalesce(p_phone,''))>160 or length(coalesce(p_client,''))>160 or length(coalesce(p_plate,''))>8 then raise exception 'Dados inválidos' using errcode='23514';end if;
 perform aroeira_private.enforce_write_budget();
 select * into o from public.service_orders where owner_id=actor and id=p_order_id for update;
 if not found then raise exception 'Ordem não disponível' using errcode='42501';end if;
 phone:=aroeira_private.communication_phone(o.payload->>'phone');
 if p_kind='ready' and o.status<2 then raise exception 'Veículo ainda não está pronto' using errcode='23514';end if;
 if p_confirmed and (phone !~ '^55[0-9]{10,11}$' or phone is distinct from aroeira_private.communication_phone(p_phone) or lower(btrim(coalesce(o.payload->>'client',''))) is distinct from lower(btrim(coalesce(p_client,''))) or o.plate_key is distinct from upper(regexp_replace(coalesce(p_plate,''),'[^a-zA-Z0-9]','','g'))) then raise exception 'Identificação ou telefone alterado' using errcode='40001';end if;
 select * into c from public.order_communications where owner_id=actor and order_id=p_order_id and kind=p_kind;
 if coalesce(c.revision,0)<>p_revision then raise exception 'Aviso desatualizado' using errcode='40001';end if;
 if c.revision is not null and c.confirmed=p_confirmed then return to_jsonb(c)-'owner_id';end if;
 if c.revision is null and not p_confirmed then raise exception 'Aviso não registrado' using errcode='23514';end if;
 insert into public.order_communications as t(owner_id,order_id,kind,confirmed,confirmed_at) values(actor,p_order_id,p_kind,p_confirmed,case when p_confirmed then clock_timestamp() end)
 on conflict(owner_id,order_id,kind) do update set confirmed=excluded.confirmed,confirmed_at=excluded.confirmed_at,revision=t.revision+1,updated_at=clock_timestamp() returning * into c;
 insert into aroeira_private.communication_audit(owner_id,actor_id,order_id,kind,action,revision) values(actor,actor,p_order_id,p_kind,case when p_confirmed then 'confirm' else 'undo' end,c.revision);
 return to_jsonb(c)-'owner_id';
end$$;
revoke execute on function aroeira_private.communication_command(text,text,boolean,bigint,text,text,text) from public,anon,authenticated;
grant execute on function aroeira_private.communication_command(text,text,boolean,bigint,text,text,text) to authenticated;
create function public.aroeira_communication_command(p_order_id text,p_kind text,p_confirmed boolean,p_revision bigint,p_phone text,p_client text,p_plate text) returns jsonb language sql security invoker set search_path='' as $$select aroeira_private.communication_command(p_order_id,p_kind,p_confirmed,p_revision,p_phone,p_client,p_plate);$$;
revoke execute on function public.aroeira_communication_command(text,text,boolean,bigint,text,text,text) from public,anon,authenticated;
grant execute on function public.aroeira_communication_command(text,text,boolean,bigint,text,text,text) to authenticated;
create function aroeira_private.reset_communication_identity() returns trigger language plpgsql security definer set search_path='' as $$
declare c public.order_communications%rowtype;
begin
 if aroeira_private.communication_phone(old.payload->>'phone') is distinct from aroeira_private.communication_phone(new.payload->>'phone') or lower(btrim(coalesce(old.payload->>'client',''))) is distinct from lower(btrim(coalesce(new.payload->>'client',''))) or old.plate_key is distinct from new.plate_key then
 for c in update public.order_communications set confirmed=false,confirmed_at=null,revision=revision+1,updated_at=clock_timestamp() where owner_id=new.owner_id and order_id=new.id and confirmed returning * loop
 insert into aroeira_private.communication_audit(owner_id,actor_id,order_id,kind,action,revision) values(new.owner_id,auth.uid(),new.id,c.kind,'identity_changed',c.revision);
 end loop;
 end if;return null;
end$$;
revoke execute on function aroeira_private.reset_communication_identity() from public,anon,authenticated;
create trigger reset_communication_identity after update of payload on public.service_orders for each row execute function aroeira_private.reset_communication_identity();
notify pgrst,'reload schema';
commit;