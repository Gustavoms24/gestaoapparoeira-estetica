-- Stage 9: non-destructive company preferences and forward-only sequence control.
begin;
alter table public.company_settings
 add column logo_jpeg text check(logo_jpeg is null or length(logo_jpeg)<=213332),
 add column received_note text check(received_note is null or length(received_note)<=500),
 add column ready_note text check(ready_note is null or length(ready_note)<=500),
 add column notice_card boolean not null default true,
 add column pdf_enabled boolean not null default true;
create or replace function aroeira_private.company_command_base(p_revision bigint,p_fields jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); r public.company_settings%rowtype; action text;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 perform aroeira_private.enforce_write_budget();
 if jsonb_typeof(p_fields) is distinct from 'object' or octet_length(p_fields::text)>230000 or coalesce(p_revision,1)<1 then raise exception 'Dados inválidos' using errcode='23514';end if;
 if exists(select 1 from jsonb_object_keys(p_fields) k where k not in ('display_name','phone','address','pix_key','logo_jpeg','received_note','ready_note','notice_card','pdf_enabled')) or jsonb_typeof(p_fields->'display_name') is distinct from 'string' or length(btrim(p_fields->>'display_name')) not between 1 and 160 or exists(select 1 from jsonb_each(p_fields) e where e.key in ('phone','address') and (jsonb_typeof(e.value) not in ('string','null') or length(e.value#>>'{}')>case when e.key='phone' then 40 else 300 end)) then raise exception 'Dados inválidos' using errcode='23514';end if;
 if p_fields?'pix_key' and (jsonb_typeof(p_fields->'pix_key') not in ('string','null') or length(coalesce(p_fields->>'pix_key',''))>140 or coalesce(p_fields->>'pix_key','') ~ '[[:cntrl:]]') then raise exception 'Chave Pix inválida' using errcode='23514';end if;
 if exists(select 1 from jsonb_each(p_fields) e where e.key in ('received_note','ready_note') and (jsonb_typeof(e.value) not in ('string','null') or length(e.value#>>'{}')>500)) or exists(select 1 from jsonb_each(p_fields) e where e.key in ('notice_card','pdf_enabled') and jsonb_typeof(e.value)<>'boolean') then raise exception 'Preferências inválidas' using errcode='23514';end if;
 if p_fields?'logo_jpeg' and p_fields->>'logo_jpeg' is not null then
  if jsonb_typeof(p_fields->'logo_jpeg')<>'string' or length(p_fields->>'logo_jpeg')>213332 or p_fields->>'logo_jpeg' !~ '^[A-Za-z0-9+/]+={0,2}
  insert into public.company_settings(owner_id,display_name,phone,address,pix_key,logo_jpeg,received_note,ready_note,notice_card,pdf_enabled) values(actor,btrim(p_fields->>'display_name'),nullif(btrim(p_fields->>'phone'),''),nullif(btrim(p_fields->>'address'),''),nullif(btrim(p_fields->>'pix_key'),''),p_fields->>'logo_jpeg',nullif(btrim(p_fields->>'received_note'),''),nullif(btrim(p_fields->>'ready_note'),''),coalesce((p_fields->>'notice_card')::boolean,true),coalesce((p_fields->>'pdf_enabled')::boolean,true)) on conflict(owner_id) do nothing returning * into r;
  if not found then raise exception 'Configuração desatualizada' using errcode='40001';end if; action:='create';
 else
  update public.company_settings set display_name=btrim(p_fields->>'display_name'),phone=nullif(btrim(p_fields->>'phone'),''),address=nullif(btrim(p_fields->>'address'),''),pix_key=case when p_fields?'pix_key' then nullif(btrim(p_fields->>'pix_key'),'') else pix_key end,logo_jpeg=case when p_fields?'logo_jpeg' then p_fields->>'logo_jpeg' else logo_jpeg end,received_note=case when p_fields?'received_note' then nullif(btrim(p_fields->>'received_note'),'') else received_note end,ready_note=case when p_fields?'ready_note' then nullif(btrim(p_fields->>'ready_note'),'') else ready_note end,notice_card=coalesce((p_fields->>'notice_card')::boolean,notice_card),pdf_enabled=coalesce((p_fields->>'pdf_enabled')::boolean,pdf_enabled),revision=revision+1,updated_at=clock_timestamp() where owner_id=actor and revision=p_revision returning * into r;
  if not found then raise exception 'Configuração desatualizada' using errcode='40001';end if; action:='edit';
 end if;
 insert into aroeira_private.registry_audit(actor_id,entity,record_id,action,revision) values(actor,'company',actor,action,r.revision);
 return to_jsonb(r)-'owner_id';
end$$;

revoke execute on function aroeira_private.company_command_base(bigint,jsonb) from public,anon,authenticated;
 then raise exception 'Logo inválido' using errcode='23514';end if;
  if octet_length(decode(p_fields->>'logo_jpeg','base64')) not between 4 and 160000 or substring(decode(p_fields->>'logo_jpeg','base64') from 1 for 3)<>decode('ffd8ff','hex') or substring(decode(p_fields->>'logo_jpeg','base64') from octet_length(decode(p_fields->>'logo_jpeg','base64'))-1 for 2)<>decode('ffd9','hex') then raise exception 'Logo inválido' using errcode='23514';end if;
 end if;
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

create function aroeira_private.order_sequence(a jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare actor uuid:=auth.uid(); y int:=extract(year from clock_timestamp() at time zone 'America/Sao_Paulo'); n bigint; minimum_next bigint;
begin
 if not aroeira_private.is_allowed() then raise exception 'Conta não autorizada' using errcode='42501';end if;
 if a?'next' then
  if jsonb_typeof(a->'next') is distinct from 'number' or a->>'next' !~ '^[0-9]{1,9}$' then raise exception 'Número inválido' using errcode='23514';end if;
  minimum_next:=(a->>'next')::bigint;
  if minimum_next<1 then raise exception 'Número inválido' using errcode='23514';end if;
  perform aroeira_private.enforce_write_budget();
  if minimum_next>1 then
   insert into aroeira_private.order_number_counters as c(owner_id,year,last_number) values(actor,y,minimum_next-1)
   on conflict(owner_id,year) do update set last_number=greatest(c.last_number,excluded.last_number);
  end if;
 end if;
 select last_number into n from aroeira_private.order_number_counters where owner_id=actor and year=y;
 return jsonb_build_object('year',y,'next',coalesce(n,0)+1);
end$$;
revoke execute on function aroeira_private.order_sequence(jsonb) from public,anon,authenticated;
-- Block new issuance if disabled, but preserve historical files and snapshots.
create function aroeira_private.check_document_preference() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if exists(select 1 from public.company_settings where owner_id=new.owner_id and not pdf_enabled) then raise exception 'Emissão de documentos desabilitada' using errcode='23514';end if;
 return new;
end$$;
revoke execute on function aroeira_private.check_document_preference() from public,anon,authenticated;
create trigger check_document_preference before insert on public.order_documents for each row execute function aroeira_private.check_document_preference();
create or replace function aroeira_private.admin_request(p_token text,p_operation text,p_args jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();r jsonb;n text;
begin
 if not aroeira_private.admin_valid(p_token) then raise exception 'Sessão administrativa expirada ou bloqueada' using errcode='42501';end if;
 if jsonb_typeof(p_args) is distinct from 'object' or octet_length(p_args::text)>(case when p_operation='employee_document_save' then 1450000 when p_operation in ('product_save','company_command') then 230000 else 65536 end) then raise exception 'Dados inválidos' using errcode='23514';end if;
 case p_operation
 when 'orders' then
  select coalesce(jsonb_agg(q.row order by q.id),'[]'::jsonb) into r from (
   select o.id,jsonb_build_object('id',o.id,'payload',o.payload,'revision',o.revision,'customer_id',o.customer_id,'vehicle_id',o.vehicle_id,'order_number',num.number,'order_service_catalog_links',(select coalesce(jsonb_agg(jsonb_build_object('line_position',l.line_position,'service_id',l.service_id) order by l.line_position),'[]'::jsonb) from public.order_service_catalog_links l where l.owner_id=actor and l.order_id=o.id)) row
   from public.service_orders o left join public.order_numbers num on num.owner_id=o.owner_id and num.order_id=o.id where o.owner_id=actor and (p_args->>'after' is null or o.id>p_args->>'after') order by o.id limit 500) q;
 when 'communications' then
  select coalesce(jsonb_agg(to_jsonb(q)-'owner_id' order by q.order_id,q.kind),'[]'::jsonb) into r from (select * from public.order_communications where owner_id=actor and (p_args->>'after_id' is null or (order_id,kind)>(p_args->>'after_id',p_args->>'after_kind')) order by order_id,kind limit 500) q;
 when 'documents' then
  select coalesce(jsonb_agg(to_jsonb(q)-'owner_id' order by q.version desc),'[]'::jsonb) into r from (select * from public.order_documents where owner_id=actor and order_id=p_args->>'id' and (p_args->>'before' is null or version<(p_args->>'before')::int) order by version desc limit 100) q;
 when 'products' then r:=aroeira_private.product_list(p_args);
 when 'product_photo' then r:=aroeira_private.product_photo((p_args->>'id')::uuid);
 when 'product_movements' then r:=aroeira_private.product_movements(p_args);
 when 'product_save' then r:=aroeira_private.product_save(p_args);
 when 'product_move' then r:=aroeira_private.product_move(p_args);
 when 'expense_categories' then r:=aroeira_private.expense_categories();
 when 'expense_category_save' then r:=aroeira_private.expense_category_save(p_args);
 when 'expenses' then r:=aroeira_private.expense_list(p_args);
 when 'expense_save' then r:=aroeira_private.expense_save(p_args);
 when 'expense_summary' then r:=aroeira_private.expense_summary(p_args);
 when 'employees' then r:=aroeira_private.employee_list();
 when 'employee_save' then r:=aroeira_private.employee_save(p_args);
 when 'employee_history' then r:=aroeira_private.employee_history(p_args);
 when 'employee_advance' then r:=aroeira_private.employee_advance(p_args);
 when 'employee_document_save' then r:=aroeira_private.employee_document_save(p_args);
 when 'employee_document' then r:=aroeira_private.employee_document(p_args);
 when 'finance_detail' then r:=aroeira_private.finance_detail(p_args);
 when 'finance_summary' then r:=aroeira_private.finance_summary(p_args);
 when 'order_sequence' then r:=aroeira_private.order_sequence(p_args);
 when 'status' then r:=jsonb_build_object('ok',true);
 when 'catalog_command' then r:=aroeira_private.catalog_command_base((p_args->>'p_id')::uuid,(p_args->>'p_revision')::bigint,p_args->'p_fields');
 when 'company_command' then r:=aroeira_private.company_command_base((p_args->>'p_revision')::bigint,p_args->'p_fields');
 when 'merge_customers' then r:=aroeira_private.merge_customers_base((p_args->>'p_source')::uuid,(p_args->>'p_source_revision')::bigint,(p_args->>'p_target')::uuid,(p_args->>'p_target_revision')::bigint);
 when 'registry_command' then r:=aroeira_private.registry_command_base(p_args->>'p_entity',(p_args->>'p_id')::uuid,(p_args->>'p_revision')::bigint,p_args->'p_fields');
 when 'smart_order_command' then r:=aroeira_private.smart_order_command_base(p_args->>'p_id',p_args->>'p_action',(p_args->>'p_revision')::bigint,p_args->'p_fields',(p_args->>'p_vehicle_id')::uuid,(p_args->>'p_vehicle_revision')::bigint,(p_args->>'p_customer_id')::uuid,(p_args->>'p_customer_revision')::bigint,(p_args->>'p_register')::boolean,nullif(p_args->'p_catalog_ids','null'::jsonb));select number into n from public.order_numbers where owner_id=actor and order_id=p_args->>'p_id';r:=r||jsonb_build_object('order_number',n);
 when 'communication_command' then r:=aroeira_private.communication_command_base(p_args->>'p_order_id',p_args->>'p_kind',(p_args->>'p_confirmed')::boolean,(p_args->>'p_revision')::bigint,p_args->>'p_phone',p_args->>'p_client',p_args->>'p_plate');
 when 'issue_order_document' then r:=aroeira_private.issue_order_document_base(p_args->>'p_id',(p_args->>'p_revision')::bigint);
 else raise exception 'Operação administrativa inválida' using errcode='23514';end case;
 return r;
end$$;

revoke execute on function aroeira_private.admin_request(text,text,jsonb) from public,anon,authenticated;
grant execute on function aroeira_private.admin_request(text,text,jsonb) to authenticated;
notify pgrst,'reload schema';
commit;
