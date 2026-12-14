-- Sales order audit trail (James 2026-12-14: "will need an audit trail on SOs").
-- Triggers on sales_order, sales_order_line and sales_order_line_option write one row per changed field into
-- remrp.sales_order_audit: when, who, which line, field, old value, new value. Ids are stored as readable text
-- (customer name, item code, status name, option value name) at the time of the change.
-- Who: there are no user logins yet, so changed_by is the database role of the request: 'anon' for the web app,
-- 'postgres' for the SQL editor, 'service_role' for server jobs. Once logins exist it will pick up the user's email.
-- No foreign keys on purpose: history survives if a line or order is deleted. Only the triggers write to it.

create table if not exists remrp.sales_order_audit (
  id bigint generated always as identity primary key,
  changed_at timestamptz not null default now(),
  changed_by text not null,
  sales_order_id integer not null,
  sales_order_line_id integer,
  line_no integer,
  action text not null check (action in ('add', 'change', 'remove')),
  field text,
  old_value text,
  new_value text
);
create index if not exists sales_order_audit_order on remrp.sales_order_audit (sales_order_id, changed_at desc, id desc);

alter table remrp.sales_order_audit enable row level security;
drop policy if exists "anon read" on remrp.sales_order_audit;
create policy "anon read" on remrp.sales_order_audit for select to anon using (true);
grant select on remrp.sales_order_audit to anon;

-- Who made the change: the logged-in user's email once there are logins, otherwise the request role.
create or replace function remrp.audit_who() returns text
language sql stable set search_path = '' as $$
  select coalesce(
    nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email', ''),
    nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', ''),
    session_user::text);
$$;

-- Readable text for a stored value (ids become names / codes).
create or replace function remrp.audit_text(p_field text, p_value text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare r text;
begin
  if p_value is null then return null; end if;
  case p_field
    when 'customer_id' then select c.name into r from remrp.customer c where c.id = p_value::int;
    when 'product_id' then select p.sku || ' ' || p.description into r from remrp.product p where p.id = p_value::int;
    when 'variant_id' then select v.code into r from remrp.product_variant v where v.id = p_value::int;
    when 'status' then select s.name into r from remrp.sales_order_status s where s.code = p_value;
    when 'option_value_id' then select v.name into r from remrp.option_value v where v.id = p_value::int;
    else r := p_value;
  end case;
  return coalesce(r, p_value);
end $$;

-- Header and line changes.
create or replace function remrp.sales_order_audit_trg() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  o jsonb; n jsonb; r jsonb; k text; who text := remrp.audit_who();
  so integer; lid integer; ln integer; summary text;
  skip constant text[] := array['id', 'sales_order_id', 'order_no', 'created_at', 'updated_at'];
begin
  if tg_op <> 'INSERT' then o := to_jsonb(old); end if;
  if tg_op <> 'DELETE' then n := to_jsonb(new); end if;
  r := coalesce(n, o);
  if tg_table_name = 'sales_order' then
    so := (r ->> 'id')::int;
    summary := (r ->> 'order_no') || ' for ' || coalesce(remrp.audit_text('customer_id', r ->> 'customer_id'), '?');
  else
    so := (r ->> 'sales_order_id')::int; lid := (r ->> 'id')::int; ln := (r ->> 'line_no')::int;
    summary := coalesce(remrp.audit_text('variant_id', r ->> 'variant_id'), remrp.audit_text('product_id', r ->> 'product_id'))
      || ' × ' || trim(trailing '.' from trim(trailing '0' from (r ->> 'qty')));
  end if;

  if tg_op = 'INSERT' then
    insert into remrp.sales_order_audit (changed_by, sales_order_id, sales_order_line_id, line_no, action, new_value)
    values (who, so, lid, ln, 'add', summary);
  elsif tg_op = 'DELETE' then
    insert into remrp.sales_order_audit (changed_by, sales_order_id, sales_order_line_id, line_no, action, old_value)
    values (who, so, lid, ln, 'remove', summary);
  else
    for k in select jsonb_object_keys(n) loop
      continue when k = any(skip) or (o -> k) is not distinct from (n -> k);
      -- numeric columns: 2 and 2.0000 are the same value
      continue when jsonb_typeof(n -> k) = 'number' and jsonb_typeof(o -> k) = 'number' and (o ->> k)::numeric = (n ->> k)::numeric;
      insert into remrp.sales_order_audit (changed_by, sales_order_id, sales_order_line_id, line_no, action, field, old_value, new_value)
      values (who, so, lid, ln, 'change', k, remrp.audit_text(k, o ->> k), remrp.audit_text(k, n ->> k));
    end loop;
  end if;
  return null;
end $$;

-- Option choices on a line (Colour: Red -> Blue). Field is 'option:<group name>'.
create or replace function remrp.sales_order_line_option_audit_trg() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  who text := remrp.audit_who(); lid integer; gid integer; so integer; ln integer; g text;
begin
  lid := case when tg_op = 'DELETE' then old.sales_order_line_id else new.sales_order_line_id end;
  gid := case when tg_op = 'DELETE' then old.option_group_id else new.option_group_id end;
  select l.sales_order_id, l.line_no into so, ln from remrp.sales_order_line l where l.id = lid;
  if not found then return null; end if; -- the line itself was removed: already logged
  select og.name into g from remrp.option_group og where og.id = gid;
  g := 'option:' || coalesce(g, gid::text);
  if tg_op = 'INSERT' then
    insert into remrp.sales_order_audit (changed_by, sales_order_id, sales_order_line_id, line_no, action, field, new_value)
    values (who, so, lid, ln, 'change', g, remrp.audit_text('option_value_id', new.option_value_id::text));
  elsif tg_op = 'DELETE' then
    insert into remrp.sales_order_audit (changed_by, sales_order_id, sales_order_line_id, line_no, action, field, old_value)
    values (who, so, lid, ln, 'change', g, remrp.audit_text('option_value_id', old.option_value_id::text));
  else
    if old.option_value_id is distinct from new.option_value_id then
      insert into remrp.sales_order_audit (changed_by, sales_order_id, sales_order_line_id, line_no, action, field, old_value, new_value)
      values (who, so, lid, ln, 'change', g, remrp.audit_text('option_value_id', old.option_value_id::text), remrp.audit_text('option_value_id', new.option_value_id::text));
    end if;
    if old.surcharge is distinct from new.surcharge then
      insert into remrp.sales_order_audit (changed_by, sales_order_id, sales_order_line_id, line_no, action, field, old_value, new_value)
      values (who, so, lid, ln, 'change', g || ' surcharge', old.surcharge::text, new.surcharge::text);
    end if;
  end if;
  return null;
end $$;

drop trigger if exists sales_order_audit on remrp.sales_order;
create trigger sales_order_audit after insert or update or delete on remrp.sales_order
  for each row execute function remrp.sales_order_audit_trg();
drop trigger if exists sales_order_line_audit on remrp.sales_order_line;
create trigger sales_order_line_audit after insert or update or delete on remrp.sales_order_line
  for each row execute function remrp.sales_order_audit_trg();
drop trigger if exists sales_order_line_option_audit on remrp.sales_order_line_option;
create trigger sales_order_line_option_audit after insert or update or delete on remrp.sales_order_line_option
  for each row execute function remrp.sales_order_line_option_audit_trg();

revoke all on function remrp.sales_order_audit_trg(), remrp.sales_order_line_option_audit_trg(), remrp.audit_text(text, text) from public, anon;
