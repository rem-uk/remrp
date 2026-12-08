-- Scheduling step 1: process lines carry a step (seq; lines with the same step run side by side), a wait after (hours)
-- and an elapsed flag (hours stretch over the calendar at 8 h a day). Works orders copy them and are backward scheduled
-- from the due date on a working-hour clock (Mon-Fri, 8 h a day). Sub works orders are due before their parent starts.
alter table bom_line add column seq smallint, add column wait_hours numeric(8,2) not null default 0 check (wait_hours >= 0), add column elapsed boolean not null default false;
comment on column bom_line.seq is 'Process lines: step order. Lines with the same step can run side by side. Null = list order.';
comment on column bom_line.wait_hours is 'Process lines: hours to wait after this process before the next step (e.g. curing). 8 h = one working day.';
comment on column bom_line.elapsed is 'Process lines: the hours take calendar time (8 h a working day) rather than fitting within the day.';
alter table work_order_operation add column seq smallint, add column wait_hours numeric(8,2) not null default 0, add column elapsed boolean not null default false,
  add column planned_start date, add column planned_date date;
comment on column work_order_operation.planned_date is 'Backward scheduled finish date (the process load shows its hours on this date).';

-- Working-hour clock: hour 0 = Monday 6 Jan 2020 00:00 working time; 8 working hours a day, Mon-Fri.
create function wh_end(d date) returns numeric language sql immutable set search_path = '' as $$
  select 8 * (5 * ((d - date '2020-01-06') / 7) + least((d - date '2020-01-06') % 7 + 1, 5))::numeric $$;
create function wh_date(h numeric, finish boolean) returns date language sql immutable set search_path = '' as $$
  select date '2020-01-06' + 7 * (i / 5) + i % 5 from (select case when finish then ceil(h / 8)::int - 1 else floor(h / 8)::int end as i) x $$;

-- Backward schedule one works order to finish at p_end_hour (default: end of its due date). Returns its start hour.
create function schedule_work_order(p_wo integer, p_end_hour numeric default null) returns numeric
language plpgsql security definer set search_path = '' as $$
declare e numeric; cur numeric; smin numeric; st numeric; fin numeric; s record; o record;
begin
  select coalesce(p_end_hour, wh_end(due_date)) into e from work_order where id = p_wo;
  if e is null then update work_order_operation set planned_start = null, planned_date = null where work_order_id = p_wo; return null; end if;
  cur := e;
  for s in select distinct seq from work_order_operation where work_order_id = p_wo order by seq desc loop
    smin := cur;
    for o in select * from work_order_operation where work_order_id = p_wo and seq = s.seq loop
      fin := cur - o.wait_hours; st := fin - case when o.elapsed then o.hours_planned else 0 end;
      update work_order_operation set planned_date = wh_date(fin, true), planned_start = case when st < fin then wh_date(st, false) else wh_date(fin, true) end where id = o.id;
      smin := least(smin, st);
    end loop;
    cur := smin;
  end loop;
  update work_order set start_date = coalesce((select min(planned_start) from work_order_operation where work_order_id = p_wo), wh_date(e, true)) where id = p_wo;
  return cur;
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
  if p_variant_id is null and p_parent_work_order_id is null and exists (select 1 from product_option_group where product_id = p_product_id and required) then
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

-- Works order tree with scheduling: each sub works order must finish by the hour its parent starts.
create function build_work_order_tree(p_product_id integer, p_qty numeric, p_variant_id integer, p_due_date date, p_end_hour numeric,
  p_sales_order_line_id integer, p_parent_work_order_id integer, p_depth integer) returns integer
language plpgsql security definer set search_path = '' as $$
declare wid integer; m record; s numeric;
begin
  if p_depth > 10 then raise exception 'BOM is more than 10 levels deep (loop?)' using errcode = 'check_violation'; end if;
  wid := create_work_order(p_product_id, p_qty, p_variant_id, p_due_date, p_sales_order_line_id, p_parent_work_order_id, null);
  s := case when p_end_hour is not null or p_due_date is not null then schedule_work_order(wid, p_end_hour) end;
  for m in select wm.product_id, wm.qty_required from work_order_material wm join product p on p.id = wm.product_id join product_type t on t.id = p.product_type_id
           where wm.work_order_id = wid and t.code in ('MI', 'SA') and not coalesce(p.is_placeholder, false) and wm.qty_required > 0
             and exists (select 1 from bom_line b where b.parent_product_id = p.id) order by wm.line_no loop
    perform build_work_order_tree(m.product_id, m.qty_required, null, case when s is null then null else wh_date(s, true) end, s, null, wid, p_depth + 1);
  end loop;
  return wid;
end $$;
create or replace function create_work_order_tree(p_product_id integer, p_qty numeric, p_variant_id integer default null, p_due_date date default null,
  p_sales_order_line_id integer default null, p_parent_work_order_id integer default null, p_depth integer default 0) returns integer
language plpgsql security definer set search_path = '' as $$
begin return build_work_order_tree(p_product_id, p_qty, p_variant_id, p_due_date, null, p_sales_order_line_id, p_parent_work_order_id, p_depth); end $$;

grant execute on function schedule_work_order(integer, numeric) to anon;
grant execute on function wh_end(date) to anon;
grant execute on function wh_date(numeric, boolean) to anon;
