-- remrp: process flow inside one item's BOM (James 2026-12-27).
-- A made item or FG can now hold a chain (or tree) of process steps. Each process line has a step_no (unique within its item);
-- every line can say which step it feeds (feeds_step):
--   material / made item line -> the step that uses it (null = not tied to a step)
--   process line              -> the next step (null = it makes the item itself)
-- Works orders copy these, and planning starts each step once every step feeding it is finished plus its buffer.
-- Existing BOMs and open works orders become straight chains in their current order, materials on step 1, so nothing moves.
-- Run once in the rem-apps SQL editor.
begin;

-- 1. Columns
alter table remrp.bom_line add column if not exists step_no smallint, add column if not exists feeds_step smallint;
alter table remrp.work_order_operation add column if not exists step_no smallint, add column if not exists feeds_step smallint;
alter table remrp.work_order_material add column if not exists feeds_step smallint;
comment on column remrp.bom_line.step_no is 'Process lines: step number within this item (1, 2, ...).';
comment on column remrp.bom_line.feeds_step is 'Step this line feeds: for a material, the step that uses it; for a process, the next step (null = makes the item).';

-- 2. A process can now appear more than once in one item (e.g. two CNC steps), and an item can go in at more than one step
--    (e.g. screws at step 1 and step 3). Steps are unique instead, and an item once per step.
alter table remrp.bom_line drop constraint if exists bom_line_parent_product_id_process_id_key;
alter table remrp.bom_line drop constraint if exists bom_line_parent_product_id_component_product_id_key;
create unique index if not exists bom_line_parent_component_step_key on remrp.bom_line (parent_product_id, component_product_id, coalesce(feeds_step, 0)) where component_product_id is not null;
alter table remrp.bom_line drop constraint if exists bom_line_step_only_on_process;
alter table remrp.bom_line add constraint bom_line_step_only_on_process check (step_no is null or process_id is not null);
create unique index if not exists bom_line_parent_step_key on remrp.bom_line (parent_product_id, step_no) where step_no is not null;

-- 3. Made items may hold more than one process now.
update remrp.bom_rule set max_count = null where component_kind = 'PROCESS';

-- 4. Backfill BOMs: processes chain in their current order; materials go on step 1.
with s as (select id, row_number() over (partition by parent_product_id order by sort_order, id) n,
                  count(*) over (partition by parent_product_id) c
           from remrp.bom_line where process_id is not null)
update remrp.bom_line b set step_no = s.n, feeds_step = case when s.n < s.c then s.n + 1 end from s where b.id = s.id and b.step_no is null;
update remrp.bom_line b set feeds_step = 1
where b.process_id is null and b.feeds_step is null
  and exists (select 1 from remrp.bom_line x where x.parent_product_id = b.parent_product_id and x.process_id is not null);

-- 5. Backfill works orders the same way (seq order).
with s as (select id, row_number() over (partition by work_order_id order by seq, line_no) n,
                  count(*) over (partition by work_order_id) c
           from remrp.work_order_operation)
update remrp.work_order_operation o set step_no = s.n, feeds_step = case when s.n < s.c then s.n + 1 end from s where o.id = s.id and o.step_no is null;
update remrp.work_order_material m set feeds_step = 1
where m.feeds_step is null and exists (select 1 from remrp.work_order_operation o where o.work_order_id = m.work_order_id);

-- 6. save_bom: also writes buffer, elapsed and the step links; checks the steps make a proper flow.
create or replace function remrp.save_bom(p jsonb)
returns integer language plpgsql set search_path = '' as $$
declare
  fg jsonb := p -> 'fg';
  fg_id integer;
  fg_type smallint;
  l jsonb;
  comp integer;
  n integer := 0;
begin
  fg_type := coalesce(nullif(fg ->> 'product_type_id', '')::smallint, (select id from remrp.product_type where code = 'FG'));
  if not exists (select 1 from remrp.bom_rule r join remrp.product_type t on t.code = r.parent_type_code where t.id = fg_type) then
    raise exception 'That type cannot have a BOM' using errcode = 'check_violation';
  end if;
  if nullif(fg ->> 'id', '') is null then
    insert into remrp.product (sku, description, product_type_id, product_status_id, product_group_id, product_uom_id, tracked, batch_qty, notes)
    values (fg ->> 'sku', fg ->> 'description', fg_type, (fg ->> 'product_status_id')::smallint, nullif(fg ->> 'product_group_id', '')::smallint,
            (fg ->> 'product_uom_id')::smallint, coalesce((fg ->> 'tracked')::boolean, true), nullif(fg ->> 'batch_qty', '')::numeric, nullif(fg ->> 'notes', ''))
    returning id into fg_id;
  else
    fg_id := (fg ->> 'id')::integer;
    update remrp.product set sku = fg ->> 'sku', description = fg ->> 'description', product_status_id = (fg ->> 'product_status_id')::smallint,
      product_group_id = nullif(fg ->> 'product_group_id', '')::smallint, product_uom_id = (fg ->> 'product_uom_id')::smallint,
      tracked = coalesce((fg ->> 'tracked')::boolean, true), batch_qty = nullif(fg ->> 'batch_qty', '')::numeric, notes = nullif(fg ->> 'notes', '')
    where id = fg_id
      and product_type_id in (select t.id from remrp.product_type t join remrp.bom_rule r on r.parent_type_code = t.code);
    if not found then raise exception 'Item % not found or cannot have a BOM', fg_id using errcode = 'no_data_found'; end if;
  end if;

  delete from remrp.bom_line where parent_product_id = fg_id;

  for l in select value from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) loop
    n := n + 1;
    comp := null;
    if l ? 'new_product' then
      insert into remrp.product (sku, description, product_type_id, product_status_id, product_group_id, product_uom_id, tracked,
                                 cost_price, supplier_name, supplier_part_no, lead_time_days, batch_qty, notes)
      select r.sku, r.description, r.product_type_id, r.product_status_id, r.product_group_id, r.product_uom_id, coalesce(r.tracked, true),
             r.cost_price, r.supplier_name, r.supplier_part_no, r.lead_time_days, r.batch_qty, r.notes
      from jsonb_populate_record(null::remrp.product, l -> 'new_product') r
      returning id into comp;
    elsif nullif(l ->> 'component_product_id', '') is not null then
      comp := (l ->> 'component_product_id')::integer;
    end if;
    insert into remrp.bom_line (parent_product_id, component_product_id, process_id, qty, sort_order, wait_hours, elapsed, step_no, feeds_step)
    values (fg_id, comp, nullif(l ->> 'process_id', '')::smallint, (l ->> 'qty')::numeric, n,
            coalesce(nullif(l ->> 'wait_hours', '')::numeric, 0), coalesce((l ->> 'elapsed')::boolean, false),
            case when nullif(l ->> 'process_id', '') is not null then nullif(l ->> 'step_no', '')::smallint end,
            nullif(l ->> 'feeds_step', '')::smallint);
  end loop;

  -- Sent without any step numbers (old screen): chain the processes in line order and put the materials on step 1, as before.
  if not exists (select 1 from remrp.bom_line where parent_product_id = fg_id and step_no is not null) then
    with s as (select id, row_number() over (order by sort_order) n, count(*) over () c from remrp.bom_line where parent_product_id = fg_id and process_id is not null)
    update remrp.bom_line b set step_no = s.n, feeds_step = case when s.n < s.c then s.n + 1 end from s where b.id = s.id;
    update remrp.bom_line set feeds_step = 1 where parent_product_id = fg_id and process_id is null
      and exists (select 1 from remrp.bom_line x where x.parent_product_id = fg_id and x.process_id is not null);
  end if;
  -- Any other process line without a number goes after the others, making the item.
  with s as (select id, (select coalesce(max(step_no), 0) from remrp.bom_line where parent_product_id = fg_id) + row_number() over (order by sort_order) n
             from remrp.bom_line where parent_product_id = fg_id and process_id is not null and step_no is null)
  update remrp.bom_line b set step_no = s.n from s where b.id = s.id;
  -- Links to steps that don't exist are dropped.
  update remrp.bom_line b set feeds_step = null where b.parent_product_id = fg_id and b.feeds_step is not null
    and not exists (select 1 from remrp.bom_line x where x.parent_product_id = fg_id and x.step_no = b.feeds_step);
  if exists (select 1 from remrp.bom_line where parent_product_id = fg_id and step_no is not null and step_no = feeds_step) then
    raise exception 'A step cannot feed itself' using errcode = 'check_violation'; end if;
  if exists (with recursive w(start, cur, d) as (
               select step_no, feeds_step, 1 from remrp.bom_line where parent_product_id = fg_id and step_no is not null and feeds_step is not null
               union all
               select w.start, b.feeds_step, w.d + 1 from w join remrp.bom_line b on b.parent_product_id = fg_id and b.step_no = w.cur
               where b.feeds_step is not null and w.d < 100 and w.cur <> w.start)
             select 1 from w where w.cur = w.start) then
    raise exception 'The process steps go round in a loop' using errcode = 'check_violation'; end if;
  return fg_id;
end $$;

-- 7. Works orders copy the step links.
create or replace function remrp.create_work_order(p_product_id integer, p_qty numeric, p_variant_id integer default null, p_due_date date default null,
  p_sales_order_line_id integer default null, p_parent_work_order_id integer default null, p_notes text default null)
returns integer language plpgsql security definer set search_path = '' as $$
declare wid integer; p record; bq numeric; q numeric; vals integer[];
begin
  perform remrp.require_app_user();
  select pr.id, pr.sku, pr.batch_qty, t.code as type_code into p from remrp.product pr join remrp.product_type t on t.id = pr.product_type_id where pr.id = p_product_id;
  if not found then raise exception 'Item not found' using errcode = 'check_violation'; end if;
  if p.type_code not in ('MI', 'FG') then raise exception '% is not a made item (MI or FG)', p.sku using errcode = 'check_violation'; end if;
  if not exists (select 1 from remrp.bom_line where parent_product_id = p_product_id) then raise exception '% has no BOM', p.sku using errcode = 'check_violation'; end if;
  if coalesce(p_qty, 0) <= 0 then raise exception 'Qty must be more than zero' using errcode = 'check_violation'; end if;
  if p_variant_id is not null and not exists (select 1 from remrp.product_variant where id = p_variant_id and product_id = p_product_id) then
    raise exception 'That variant belongs to another item' using errcode = 'check_violation'; end if;
  if p_variant_id is null and p_parent_work_order_id is null and exists (select 1 from remrp.offered_option_groups(p_product_id)) then
    raise exception '% has options: choose them first', p.sku using errcode = 'check_violation'; end if;
  if p_variant_id is null and p_parent_work_order_id is not null then p_variant_id := remrp.variant_from_parent(p_product_id, p_parent_work_order_id); end if;
  bq := case when p.type_code = 'MI' and coalesce(p.batch_qty, 0) > 0 then p.batch_qty else 1 end;
  q := case when bq > 1 then ceil(p_qty / bq) * bq else p_qty end;   -- whole batches
  insert into remrp.work_order (product_id, variant_id, qty, due_date, sales_order_line_id, parent_work_order_id, notes)
    values (p_product_id, p_variant_id, q, p_due_date, p_sales_order_line_id, p_parent_work_order_id, nullif(btrim(p_notes), '')) returning id into wid;
  vals := remrp.work_order_option_values(wid);
  insert into remrp.work_order_material (work_order_id, line_no, product_id, swapped_from_product_id, qty_required, feeds_step)
    select wid, row_number() over (order by b.sort_order, b.id), coalesce(s.product_id, b.component_product_id), case when s.product_id is not null then b.component_product_id end, round(b.qty * q, 4), b.feeds_step
    from remrp.bom_line b
    left join lateral (select os.product_id from remrp.option_swap os where os.placeholder_product_id = b.component_product_id and os.option_value_id = any(vals) limit 1) s on true
    where b.parent_product_id = p_product_id and b.component_product_id is not null;
  insert into remrp.work_order_operation (work_order_id, line_no, process_id, hours_planned, seq, wait_hours, elapsed, step_no, feeds_step)
    select wid, row_number() over (order by b.sort_order, b.id), b.process_id, round(b.qty * q / bq, 4), b.sort_order * 10, b.wait_hours, b.elapsed, b.step_no, b.feeds_step
    from remrp.bom_line b where b.parent_product_id = p_product_id and b.process_id is not null;
  if p_due_date is not null then perform remrp.schedule_work_order(wid); end if;
  return wid;
end $$;

-- 8. Flow order of a works order's steps. depth = longest path from a first step (forward) or to the last step (backward).
create or replace function remrp.wo_op_order(p_wo integer, p_backward boolean default false)
returns table (operation_id integer, depth integer) language sql stable set search_path = '' as $$
  with recursive ops as (select id, step_no, feeds_step from remrp.work_order_operation where work_order_id = p_wo),
  f(id, d) as (
    select o.id, 0 from ops o where case when p_backward
      then o.feeds_step is null or not exists (select 1 from ops n where n.step_no = o.feeds_step)
      else o.step_no is null or not exists (select 1 from ops x where x.feeds_step = o.step_no) end
    union all
    select n.id, f.d + 1 from f join ops c on c.id = f.id
      join ops n on case when p_backward then n.feeds_step = c.step_no else n.step_no = c.feeds_step end
    where f.d < 100)
  select id, max(d)::integer from f group by id
$$;

-- 9. Forward planning (ASAP, finite capacity): as before, but each step starts once all steps feeding it are done (+ buffer).
create or replace function remrp.plan_work_order(p_wo integer, p_from date default null)
returns numeric language plpgsql security definer set search_path = '' as $$
declare
  e date := remrp.first_open_day(); z date; cur numeric; c record; o record; d date; n integer;
  left_h numeric; avail numeric; used numeric; take numeric; st_h numeric; fin numeric; stepstart numeric;
  wo_start numeric; wo_end numeric; ready jsonb := '{}'; fin_all numeric;
begin
  perform remrp.require_app_user();
  z := case when p_from is null then e else least(e, p_from) end;
  cur := remrp.wh_end(case when p_from is null then e else p_from end) - 8;
  for c in select w.id, w.fixed_start as fixed_from from remrp.work_order w join remrp.work_order_status ws on ws.code = w.status
           where (w.parent_work_order_id = p_wo or w.id in (select m.supply_work_order_id from remrp.work_order_material m where m.work_order_id = p_wo)) and ws.is_open order by w.id loop
    if p_from is null then cur := greatest(cur, remrp.plan_work_order(c.id, c.fixed_from)); else perform remrp.plan_work_order(c.id, c.fixed_from); end if;
  end loop;
  update remrp.wo_op_load l set hours = 0 from remrp.work_order_operation op where op.id = l.operation_id and op.work_order_id = p_wo and l.day >= z and l.hours <> 0;
  fin_all := cur;
  for o in select op.* from remrp.work_order_operation op join remrp.wo_op_order(p_wo) f on f.operation_id = op.id where op.work_order_id = p_wo order by f.depth, op.line_no loop
    -- a step waits for every step that feeds it (their finish + buffer)
    stepstart := greatest(cur, coalesce((select max((ready ->> x.step_no::text)::numeric) from remrp.work_order_operation x
                                          where x.work_order_id = p_wo and x.feeds_step = o.step_no and o.step_no is not null), cur));
    left_h := greatest(greatest(coalesce(o.hours_planned, 0) - coalesce(o.hours_actual, 0), 0)
              - coalesce((select sum(l.hours) from remrp.wo_op_load l where l.operation_id = o.id and l.day < z), 0), 0);
    st_h := null;
    if o.elapsed or left_h <= 0.0001 then
      st_h := stepstart; fin := stepstart + case when o.elapsed then left_h else 0 end;
      -- work already loaded on frozen days: report its real dates, not the first open day (2026-12-13)
      if not o.elapsed and exists (select 1 from remrp.wo_op_load l where l.operation_id = o.id and l.day < z and l.hours > 0) then
        select remrp.wh_end(min(l.day)) - 8, remrp.wh_end(max(l.day)) into st_h, fin from remrp.wo_op_load l where l.operation_id = o.id and l.day < z and l.hours > 0;
      end if;
    else
      d := remrp.wh_date(stepstart, false); n := 0;
      loop
        if extract(isodow from d) < 6 then
          avail := remrp.process_hours_available(o.process_id, d);
          select coalesce(sum(l.hours), 0) into used from remrp.wo_op_load l join remrp.work_order_operation x on x.id = l.operation_id
            join remrp.work_order w on w.id = x.work_order_id join remrp.work_order_status ws on ws.code = w.status
            where x.process_id = o.process_id and l.day = d and ws.is_open;
          -- fixed start: no earlier than p_from, using spare capacity from that day (James 2026-12-09)
          if avail - used > 0.0001 then
            take := least(avail - used, left_h);
            insert into remrp.wo_op_load (operation_id, day, hours) values (o.id, d, take)
              on conflict (operation_id, day) do update set hours = remrp.wo_op_load.hours + excluded.hours;
            if st_h is null then st_h := greatest(stepstart, remrp.wh_end(d) - 8 + 8 * used / avail); end if;
            left_h := left_h - take;
            if left_h <= 0.0001 then fin := greatest(st_h, remrp.wh_end(d) - 8 + 8 * (used + take) / avail); exit; end if;
          end if;
        end if;
        d := d + 1; n := n + 1;
        if n > 400 then
          insert into remrp.wo_op_load (operation_id, day, hours) values (o.id, d, left_h)
            on conflict (operation_id, day) do update set hours = remrp.wo_op_load.hours + excluded.hours;
          st_h := coalesce(st_h, remrp.wh_end(d) - 8); fin := remrp.wh_end(d); exit;
        end if;
      end loop;
    end if;
    update remrp.work_order_operation set planned_start = remrp.wh_date(st_h, false), planned_date = remrp.wh_date(greatest(fin, st_h + 0.0001), true) where id = o.id;
    wo_start := least(coalesce(wo_start, st_h), st_h); wo_end := greatest(coalesce(wo_end, fin), fin);
    if o.step_no is not null then ready := ready || jsonb_build_object(o.step_no::text, fin + coalesce(o.wait_hours, 0)); end if;
    fin_all := greatest(fin_all, fin + coalesce(o.wait_hours, 0));
  end loop;
  cur := fin_all;
  update remrp.work_order set start_fixed = (p_from is not null), fixed_start = p_from, start_date = coalesce((select min(l.day) from remrp.wo_op_load l join remrp.work_order_operation x on x.id = l.operation_id where x.work_order_id = p_wo and l.hours > 0), remrp.wh_date(coalesce(wo_start, cur), false)),
    planned_end = remrp.wh_date(greatest(coalesce(wo_end, cur), coalesce(wo_start, cur) + 0.0001), true) where id = p_wo;
  return cur;
end $$;

-- 10. Backward schedule (latest start): each step must finish, plus its buffer, before the step it feeds starts.
create or replace function remrp.schedule_work_order(p_wo integer, p_end_hour numeric default null)
returns numeric language plpgsql security definer set search_path = '' as $$
declare e numeric; cur numeric; st numeric; fin numeric; o record; ls numeric; lstart jsonb := '{}';
begin
  perform remrp.require_app_user();
  select coalesce(p_end_hour, remrp.wh_end(due_date)) into e from remrp.work_order where id = p_wo;
  if e is null then update remrp.work_order set latest_start = null where id = p_wo; return null; end if;
  cur := e;
  for o in select op.* from remrp.work_order_operation op join remrp.wo_op_order(p_wo, true) f on f.operation_id = op.id where op.work_order_id = p_wo order by f.depth, op.line_no loop
    fin := coalesce((lstart ->> o.feeds_step::text)::numeric, e) - coalesce(o.wait_hours, 0);
    st := fin - greatest(coalesce(o.hours_planned, 0), 0);
    if o.step_no is not null then lstart := lstart || jsonb_build_object(o.step_no::text, least(coalesce((lstart ->> o.step_no::text)::numeric, st), st)); end if;
    ls := least(coalesce(ls, st), st); cur := least(cur, st);
  end loop;
  update remrp.work_order set latest_start = case when ls is null then remrp.wh_date(e, true) else remrp.wh_date(ls, false) end where id = p_wo;
  return cur;
end $$;

grant execute on function remrp.wo_op_order(integer, boolean) to authenticated;

commit;

-- Check: every process line has a step; no process line without one.
select count(*) filter (where process_id is not null and step_no is null) as steps_missing,
       count(*) filter (where process_id is not null) as process_lines,
       count(*) filter (where process_id is null and feeds_step is not null) as materials_on_steps
from remrp.bom_line;
