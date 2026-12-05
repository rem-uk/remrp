insert into public.bom_rule values ('SA','SA'),('SA','MI'),('SA','RM'),('SA','PROCESS'),('MI','MI'),('MI','RM'),('MI','PROCESS') on conflict do nothing;
-- save_bom v2: the parent can be any type that bom_rule allows to have a BOM (FG, SA, MI), not just FG.
-- p.fg.product_type_id sets the parent's type for a new parent (default FG). Existing parents keep their type.
create or replace function public.save_bom(p jsonb) returns integer
language plpgsql security invoker set search_path = '' as $$
declare
  fg jsonb := p -> 'fg';
  fg_id integer;
  fg_type smallint;
  l jsonb;
  comp integer;
  n integer := 0;
begin
  fg_type := coalesce(nullif(fg ->> 'product_type_id', '')::smallint, (select id from public.product_type where code = 'FG'));
  if not exists (select 1 from public.bom_rule r join public.product_type t on t.code = r.parent_type_code where t.id = fg_type) then
    raise exception 'That type cannot have a BOM' using errcode = 'check_violation';
  end if;
  if nullif(fg ->> 'id', '') is null then
    insert into public.product (sku, description, product_type_id, product_status_id, product_group_id, product_uom_id, tracked, batch_qty, notes)
    values (fg ->> 'sku', fg ->> 'description', fg_type, (fg ->> 'product_status_id')::smallint, nullif(fg ->> 'product_group_id', '')::smallint,
            (fg ->> 'product_uom_id')::smallint, coalesce((fg ->> 'tracked')::boolean, true), nullif(fg ->> 'batch_qty', '')::numeric, nullif(fg ->> 'notes', ''))
    returning id into fg_id;
  else
    fg_id := (fg ->> 'id')::integer;
    update public.product set sku = fg ->> 'sku', description = fg ->> 'description', product_status_id = (fg ->> 'product_status_id')::smallint,
      product_group_id = nullif(fg ->> 'product_group_id', '')::smallint, product_uom_id = (fg ->> 'product_uom_id')::smallint,
      tracked = coalesce((fg ->> 'tracked')::boolean, true), batch_qty = nullif(fg ->> 'batch_qty', '')::numeric, notes = nullif(fg ->> 'notes', '')
    where id = fg_id
      and product_type_id in (select t.id from public.product_type t join public.bom_rule r on r.parent_type_code = t.code);
    if not found then raise exception 'Item % not found or cannot have a BOM', fg_id using errcode = 'no_data_found'; end if;
  end if;

  delete from public.bom_line where parent_product_id = fg_id;

  for l in select value from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) loop
    n := n + 1;
    comp := null;
    if l ? 'new_product' then
      insert into public.product (sku, description, product_type_id, product_status_id, product_group_id, product_uom_id, tracked,
                                 cost_price, supplier_name, supplier_part_no, lead_time_days, batch_qty, notes)
      select r.sku, r.description, r.product_type_id, r.product_status_id, r.product_group_id, r.product_uom_id, coalesce(r.tracked, true),
             r.cost_price, r.supplier_name, r.supplier_part_no, r.lead_time_days, r.batch_qty, r.notes
      from jsonb_populate_record(null::public.product, l -> 'new_product') r
      returning id into comp;
    elsif nullif(l ->> 'component_product_id', '') is not null then
      comp := (l ->> 'component_product_id')::integer;
    end if;
    insert into public.bom_line (parent_product_id, component_product_id, process_id, qty, sort_order)
    values (fg_id, comp, nullif(l ->> 'process_id', '')::smallint, (l ->> 'qty')::numeric, n);
  end loop;
  return fg_id;
end $$;

create or replace function public.check_bom_line() returns trigger
language plpgsql set search_path = '' as $$
declare p text; c text;
begin
  select code into p from public.product_type t join public.product x on x.product_type_id = t.id where x.id = new.parent_product_id;
  if new.process_id is not null then c := 'PROCESS';
  else select code into c from public.product_type t join public.product x on x.product_type_id = t.id where x.id = new.component_product_id; end if;
  if not exists (select 1 from public.bom_rule where parent_type_code = p and component_kind = c) then
    raise exception 'A % item cannot have % in its BOM', p, case c when 'PROCESS' then 'a process' else 'a ' || c || ' item' end using errcode = 'check_violation';
  end if;
  if new.component_product_id is not null and exists (
    with recursive d(id) as (
      select b.component_product_id from public.bom_line b where b.parent_product_id = new.component_product_id and b.component_product_id is not null
      union
      select b.component_product_id from public.bom_line b join d on b.parent_product_id = d.id where b.component_product_id is not null)
    select 1 from d where d.id = new.parent_product_id) then
    raise exception 'That would make a circular BOM (the item already contains this one)' using errcode = 'check_violation';
  end if;
  new.updated_at := now();
  return new;
end $$;
