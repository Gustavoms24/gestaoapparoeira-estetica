begin;
create index appointment_drafts_customer_idx on public.appointment_drafts(owner_id,customer_id);
create index appointment_drafts_vehicle_idx on public.appointment_drafts(owner_id,vehicle_id);
create index order_photo_refs_inspection_idx on public.order_photo_refs(owner_id,inspection_id);
-- Per-account revision tokens. No client writes, and no personal data in tokens.
create table aroeira_private.sync_versions(owner_id uuid not null references auth.users(id) on delete cascade,domain text not null check(domain in ('orders','registry','catalog','company')),version bigint not null default 1,primary key(owner_id,domain));
alter table aroeira_private.sync_versions enable row level security;
revoke all on aroeira_private.sync_versions from public,anon,authenticated;
create function aroeira_private.bump_sync_version() returns trigger language plpgsql security definer set search_path='' as $$
declare actor uuid; domain_name text:=tg_argv[0];
begin
 if tg_op='DELETE' then actor:=old.owner_id;else actor:=new.owner_id;end if;
 -- Skip cascading deletion of the account itself.
 if exists(select 1 from auth.users where id=actor) then
 insert into aroeira_private.sync_versions as s(owner_id,domain,version) values(actor,domain_name,1)
 on conflict(owner_id,domain) do update set version=s.version+1;
 end if;
 return null;
end$$;
revoke execute on function aroeira_private.bump_sync_version() from public,anon,authenticated;
create trigger sync_orders after insert or update or delete on public.service_orders for each row execute function aroeira_private.bump_sync_version('orders');
create trigger sync_order_links after insert or update or delete on public.order_service_catalog_links for each row execute function aroeira_private.bump_sync_version('orders');
create trigger sync_customers after insert or update or delete on public.customers for each row execute function aroeira_private.bump_sync_version('registry');
create trigger sync_vehicles after insert or update or delete on public.registered_vehicles for each row execute function aroeira_private.bump_sync_version('registry');
create trigger sync_catalog after insert or update or delete on public.service_catalog for each row execute function aroeira_private.bump_sync_version('catalog');
create trigger sync_company after insert or update or delete on public.company_settings for each row execute function aroeira_private.bump_sync_version('company');
create function aroeira_private.sync_version(p_domain text) returns text language plpgsql stable security definer set search_path='' as $$
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if p_domain is null or p_domain not in ('orders','registry','catalog','company') then raise exception 'Domínio inválido' using errcode='23514';end if;
 return coalesce((select version::text from aroeira_private.sync_versions where owner_id=auth.uid() and domain=p_domain),'0');
end$$;
revoke execute on function aroeira_private.sync_version(text) from public,anon,authenticated;
grant execute on function aroeira_private.sync_version(text) to authenticated;
create function public.aroeira_sync_version(p_domain text) returns text language sql stable security invoker set search_path='' as $$select aroeira_private.sync_version(p_domain);$$;
revoke execute on function public.aroeira_sync_version(text) from public,anon,authenticated;
grant execute on function public.aroeira_sync_version(text) to authenticated;
notify pgrst,'reload schema';
commit;