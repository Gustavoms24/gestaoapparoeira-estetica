-- Stage 2: apply after stage 1 in coordinated release. Existing orders are not rewritten.
begin;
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

revoke execute on function aroeira_private.guard_order() from public,anon,authenticated;
alter table public.company_settings add column pix_key text check(pix_key is null or (length(pix_key) between 1 and 140 and pix_key !~ '[[:cntrl:]]'));
create or replace function aroeira_private.company_command_base(p_revision bigint,p_fields jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); r public.company_settings%rowtype; action text;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 perform aroeira_private.enforce_write_budget();
 if jsonb_typeof(p_fields) is distinct from 'object' or octet_length(p_fields::text)>4096 or coalesce(p_revision,1)<1 then raise exception 'Dados inválidos' using errcode='23514';end if;
 if exists(select 1 from jsonb_object_keys(p_fields) k where k not in ('display_name','phone','address','pix_key')) or jsonb_typeof(p_fields->'display_name') is distinct from 'string' or length(btrim(p_fields->>'display_name')) not between 1 and 160 or exists(select 1 from jsonb_each(p_fields) e where e.key in ('phone','address') and (jsonb_typeof(e.value) not in ('string','null') or length(e.value#>>'{}')>case when e.key='phone' then 40 else 300 end)) then raise exception 'Dados inválidos' using errcode='23514';end if;
 if p_fields?'pix_key' and (jsonb_typeof(p_fields->'pix_key') not in ('string','null') or length(coalesce(p_fields->>'pix_key',''))>140 or coalesce(p_fields->>'pix_key','') ~ '[[:cntrl:]]') then raise exception 'Chave Pix inválida' using errcode='23514';end if;
 if p_revision is null then
  insert into public.company_settings(owner_id,display_name,phone,address,pix_key) values(actor,btrim(p_fields->>'display_name'),nullif(btrim(p_fields->>'phone'),''),nullif(btrim(p_fields->>'address'),''),nullif(btrim(p_fields->>'pix_key'),'')) on conflict(owner_id) do nothing returning * into r;
  if not found then raise exception 'Configuração desatualizada' using errcode='40001';end if; action:='create';
 else
  update public.company_settings set display_name=btrim(p_fields->>'display_name'),phone=nullif(btrim(p_fields->>'phone'),''),address=nullif(btrim(p_fields->>'address'),''),pix_key=case when p_fields?'pix_key' then nullif(btrim(p_fields->>'pix_key'),'') else pix_key end,revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and revision=p_revision returning * into r;
  if not found then raise exception 'Configuração desatualizada' using errcode='40001';end if; action:='edit';
 end if;
 insert into aroeira_private.registry_audit(actor_id,entity,record_id,action,revision) values(actor,'company',actor,action,r.revision);
 return to_jsonb(r)-'owner_id';
end$$;

revoke execute on function aroeira_private.company_command_base(bigint,jsonb) from public,anon,authenticated;
notify pgrst,'reload schema';
commit;
