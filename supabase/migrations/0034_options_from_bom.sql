-- Options come from the BOM: each option group has an option code (a placeholder item). An item offers every active
-- group whose option code appears anywhere in its BOM tree, and every offered group is required.
-- product_option_group is kept but no longer used.
alter table option_group add column placeholder_product_id integer unique references product(id);
comment on column option_group.placeholder_product_id is 'Option code: the placeholder item that stands for this choice in BOMs. Any item whose BOM tree holds it offers this group.';
update option_group g set placeholder_product_id = (select min(os.placeholder_product_id) from option_swap os join option_value v on v.id = os.option_value_id where v.option_group_id = g.id);

create function offered_option_groups(p_product_id integer) returns setof integer language sql stable set search_path = '' as $$
  with recursive t(id, d) as (
    select b.component_product_id, 1 from bom_line b where b.parent_product_id = p_product_id and b.component_product_id is not null
    union select b.component_product_id, t.d + 1 from bom_line b join t on b.parent_product_id = t.id where b.component_product_id is not null and t.d < 12)
  select g.id from option_group g where g.active and g.placeholder_product_id in (select id from t) $$;
grant execute on function offered_option_groups(integer) to anon;

create or replace function get_variant(p_product_id integer, p_value_ids integer[]) returns integer
language plpgsql security definer set search_path = '' as $$
declare k text; vid integer; psku text; pdesc text; vcode text; vname text; ids integer[]; offered integer[];
begin
  offered := array(select offered_option_groups(p_product_id));
  ids := array(select distinct x from unnest(coalesce(p_value_ids, '{}')) x where x is not null order by x);
  if exists (select 1 from unnest(ids) x(id) left join option_value v on v.id = x.id where v.id is null or not (v.option_group_id = any(offered))) then
    raise exception 'That option is not offered on this product' using errcode = 'check_violation';
  end if;
  if (select count(distinct option_group_id) from option_value where id = any(ids)) <> cardinality(ids) then
    raise exception 'Choose one value per option group' using errcode = 'check_violation';
  end if;
  if exists (select 1 from unnest(offered) g(id) where not exists (select 1 from option_value v where v.id = any(ids) and v.option_group_id = g.id)) then
    raise exception 'Choose a value for every required option' using errcode = 'check_violation';
  end if;
  if cardinality(ids) = 0 then return null; end if;
  k := array_to_string(ids, ',');
  select id into vid from product_variant where product_id = p_product_id and option_key = k;
  if vid is not null then return vid; end if;
  select sku, description into psku, pdesc from product where id = p_product_id;
  select string_agg(v.code, '-' order by g.sort_order, g.id), string_agg(v.name, ', ' order by g.sort_order, g.id) into vcode, vname
    from option_value v join option_group g on g.id = v.option_group_id where v.id = any(ids);
  insert into product_variant (product_id, code, description, option_key) values (p_product_id, psku || '-' || vcode, pdesc || ' · ' || vname, k)
    on conflict (product_id, option_key) do nothing returning id into vid;
  if vid is null then select id into vid from product_variant where product_id = p_product_id and option_key = k; return vid; end if;
  insert into product_variant_option (variant_id, option_group_id, option_value_id) select vid, v.option_group_id, v.id from option_value v where v.id = any(ids);
  return vid;
end $$;

create or replace function check_stock_movement() returns trigger language plpgsql set search_path = '' as $$
declare mt record; p record; o record;
begin
  if tg_op <> 'INSERT' then
    raise exception 'Stock movements cannot be changed. Post a reversing movement instead.' using errcode = 'check_violation';
  end if;
  if new.reverses_id is not null then
    select * into o from stock_movement where id = new.reverses_id;
    if not found then raise exception 'Movement % not found', new.reverses_id using errcode = 'check_violation'; end if;
    if o.reverses_id is not null then raise exception 'Movement % is itself a reversal', o.id using errcode = 'check_violation'; end if;
    if exists (select 1 from stock_movement where reverses_id = o.id) then raise exception 'Movement % has already been reversed', o.id using errcode = 'check_violation'; end if;
    new.movement_type_id := o.movement_type_id; new.product_id := o.product_id; new.qty := o.qty; new.unit_cost := o.unit_cost; new.serial_no := o.serial_no; new.variant_id := o.variant_id;
    new.from_location_id := o.to_location_id; new.to_location_id := o.from_location_id;
    new.reference := coalesce(nullif(btrim(new.reference), ''), 'Reversal of #' || o.id);
    return new;
  end if;
  select * into mt from movement_type where id = new.movement_type_id;
  select id, sku, tracked, serialised, cost_price into p from product where id = new.product_id;
  if not p.tracked then raise exception '% is not a tracked item, so it has no stock movements', p.sku using errcode = 'check_violation'; end if;
  if new.variant_id is not null and not exists (select 1 from product_variant where id = new.variant_id and product_id = new.product_id) then
    raise exception 'That variant belongs to another item' using errcode = 'check_violation';
  end if;
  if new.variant_id is null and exists (select 1 from offered_option_groups(new.product_id)) then
    raise exception '% has options: choose them so the stock is recorded by variant', p.sku using errcode = 'check_violation';
  end if;
  if mt.effect = 'in' then
    if new.to_location_id is null then raise exception '% needs a location to receive into', mt.name using errcode = 'check_violation'; end if;
    new.from_location_id := null;
  elsif mt.effect = 'out' then
    if new.from_location_id is null then raise exception '% needs a location to take stock from', mt.name using errcode = 'check_violation'; end if;
    new.to_location_id := null;
  else
    if new.from_location_id is null or new.to_location_id is null or new.from_location_id = new.to_location_id then
      raise exception 'A transfer needs two different locations' using errcode = 'check_violation';
    end if;
  end if;
  if mt.reference_required and nullif(btrim(new.reference), '') is null then
    raise exception '% needs a %', mt.name, lower(coalesce(mt.reference_label, 'reference')) using errcode = 'check_violation';
  end if;
  new.serial_no := nullif(btrim(new.serial_no), '');
  if p.serialised then
    if new.serial_no is null then raise exception '% is serialised: enter a serial number', p.sku using errcode = 'check_violation'; end if;
    if new.qty <> 1 then raise exception 'A serialised item moves one at a time (qty 1)' using errcode = 'check_violation'; end if;
  else
    new.serial_no := null;
  end if;
  if new.unit_cost is null then new.unit_cost := p.cost_price; end if;
  return new;
end $$;

create or replace function create_work_order(p_product_id integer, p_qty numeric, p_variant_id integer default null, p_due_date date default null,
  p_sales_order_line_id integer default null, p_parent_work_order_id integer default null, p_notes text default null) returns integer
language plpgsql security definer set search_path = '' as $$
declare wid integer; p record; bq numeric; vals integer[];
begin
  select pr.id, pr.sku, pr.batch_qty, t.code as type_code into p from product pr join product_type t on t.id = pr.product_type_id where pr.id = p_product_id;
  if not found then raise exception 'Item not found' using errcode = 'check_violation'; end if;
  if p.type_code not in ('MI', 'SA', 'FG') then raise exception '% is not a made item (MI, SA or FG)', p.sku using errcode = 'check_violation'; end if;
  if not exists (select 1 from bom_line where parent_product_id = p_product_id) then raise exception '% has no BOM', p.sku using errcode = 'check_violation'; end if;
  if coalesce(p_qty, 0) <= 0 then raise exception 'Qty must be more than zero' using errcode = 'check_violation'; end if;
  if p_variant_id is not null and not exists (select 1 from product_variant where id = p_variant_id and product_id = p_product_id) then
    raise exception 'That variant belongs to another item' using errcode = 'check_violation'; end if;
  if p_variant_id is null and p_parent_work_order_id is null and exists (select 1 from offered_option_groups(p_product_id)) then
    raise exception '% has options: choose them first', p.sku using errcode = 'check_violation'; end if;
  insert into work_order (product_id, variant_id, qty, due_date, sales_order_line_id, parent_work_order_id, notes)
    values (p_product_id, p_variant_id, p_qty, p_due_date, p_sales_order_line_id, p_parent_work_order_id, nullif(btrim(p_notes), '')) returning id into wid;
  vals := work_order_option_values(wid);
  bq := case when p.type_code = 'MI' and coalesce(p.batch_qty, 0) > 0 then p.batch_qty else 1 end;
  insert into work_order_material (work_order_id, line_no, product_id, swapped_from_product_id, qty_required)
    select wid, row_number() over (order by b.sort_order, b.id), coalesce(s.product_id, b.component_product_id), case when s.product_id is not null then b.component_product_id end, round(b.qty * p_qty, 4)
    from bom_line b
    left join lateral (select os.product_id from option_swap os where os.placeholder_product_id = b.component_product_id and os.option_value_id = any(vals) limit 1) s on true
    where b.parent_product_id = p_product_id and b.component_product_id is not null;
  -- Elapsed processes are per job, so their hours scale with the qty like any other process.
  insert into work_order_operation (work_order_id, line_no, process_id, hours_planned, seq, wait_hours, elapsed)
    select wid, row_number() over (order by b.sort_order, b.id), b.process_id, round(b.qty * p_qty / bq, 4), coalesce(b.seq, b.sort_order * 10), b.wait_hours, b.elapsed
    from bom_line b where b.parent_product_id = p_product_id and b.process_id is not null;
  if p_due_date is not null then perform schedule_work_order(wid); end if;
  return wid;
end $$;
