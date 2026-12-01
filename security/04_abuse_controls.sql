-- Apply after 02 and 03 in the coordinated release.
begin;
create table aroeira_private.allowed_accounts(user_id uuid primary key references auth.users(id) on delete cascade, granted_at timestamptz not null default now());
alter table aroeira_private.allowed_accounts enable row level security;
revoke all on aroeira_private.allowed_accounts from public,anon,authenticated;
-- Preserve the single confirmed account existing at release. Future accounts require explicit approval.
insert into aroeira_private.allowed_accounts(user_id) select id from auth.users where email_confirmed_at is not null and not coalesce(is_anonymous,false);
create function aroeira_private.is_allowed() returns boolean language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and coalesce(auth.jwt()->>'is_anonymous','false')<>'true' and exists(select 1 from aroeira_private.allowed_accounts where user_id=auth.uid());
$$;
revoke execute on function aroeira_private.is_allowed() from public,anon,authenticated;
grant execute on function aroeira_private.is_allowed() to authenticated;
-- Restrictive policy ANDs the existing owner-specific SELECT policy.
create policy approved_account_only on public.service_orders as restrictive for select to authenticated using ((select aroeira_private.is_allowed()));
create table aroeira_private.write_budget(user_id uuid primary key references aroeira_private.allowed_accounts(user_id) on delete cascade, minute_bucket bigint not null, used integer not null check(used between 1 and 60));
alter table aroeira_private.write_budget enable row level security;
revoke all on aroeira_private.write_budget from public,anon,authenticated;
create function aroeira_private.enforce_write_budget() returns void language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); bucket bigint:=floor(extract(epoch from clock_timestamp())/60)::bigint; n integer;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501'; end if;
 insert into aroeira_private.write_budget as b(user_id,minute_bucket,used) values(actor,bucket,1)
 on conflict(user_id) do update set minute_bucket=excluded.minute_bucket,used=case when b.minute_bucket=excluded.minute_bucket then b.used+1 else 1 end
 where b.minute_bucket<>excluded.minute_bucket or b.used<60 returning used into n;
 if not found then raise exception 'Limite de operações atingido' using errcode='P0001'; end if;
end;
$$;
revoke execute on function aroeira_private.enforce_write_budget() from public,anon,authenticated;
commit;
