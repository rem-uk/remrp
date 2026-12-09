-- Mirror of live migrations remrp_asap_capacity_scheduling + remrp_plan_work_order_alias_fix (applied 2026-12-09).
-- ASAP finite-capacity scheduling (James 2026-12-09).
-- Today and the next working day are frozen: auto planning never puts work there (manual planned starts may).
-- Each WO is planned forward from the first open day; sub WOs first; each process uses that process's free
-- hours per working day (Availability), spilling into later days; Elapsed processes take clock time but no capacity.
-- latest_start stays the backward calculation from the due date.

create table if not exists remrp.wo_op_load (
  operation_id integer not null references remrp.work_order_operation(id) on delete cascade,
  day date not null,
  hours numeric(9,3) not null default 0,
  primary key (operation_id, day));
comment on table remrp.wo_op_load is 'Hours of each works order process planned on each day (ASAP capacity scheduling). Zero rows are ignored.';
alter table remrp.wo_op_load enable row level security;
create policy "anon read" on remrp.wo_op_load for select to anon using (true);
grant select on remrp.wo_op_load to anon;

alter table remrp.work_order add column if not exists planned_end date;
comment on column remrp.work_order.planned_end is 'Planned finish date from capacity scheduling; later than due_date = late.';

-- Last frozen day = the next working day after today; first open day = the working day after that.
create or replace function remrp.first_open_day(p_today date default current_date)
 returns date language sql stable set search_path to '' as $function$
  select d::date from generate_series(p_today + 1, p_today + 14, interval '1 day') d where extract(isodow from d) < 6 order by d offset 1 limit 1 $function$;

-- Backward pass now only sets latest_start (planned dates come from plan_work_order).
create or replace function remrp.schedule_work_order(p_wo integer, p_end_hour numeric default null::numeric)
 returns numeric language plpgsql security definer set search_path to '' as $function$
declare e numeric; cur numeric; smin numeric; st numeric; fin numeric; s record; o record; ls numeric;
begin
  select coalesce(p_end_hour, remrp.wh_end(due_date)) into e from remrp.work_order where id = p_wo;
  if e is null then update remrp.work_order set latest_start = null where id = p_wo; return null; end if;
  cur := e;
  for s in select distinct seq from remrp.work_order_operation where work_order_id = p_wo order by seq desc loop
    smin := cur;
    for o in select * from remrp.work_order_operation where work_order_id = p_wo and seq = s.seq loop
      fin := cur - coalesce(o.wait_hours, 0); st := fin - greatest(coalesce(o.hours_planned, 0), 0);
      ls := least(coalesce(ls, st), st); smin := least(smin, st);
    end loop;
    cur := smin;
  end loop;
  update remrp.work_order set latest_start = case when ls is null then remrp.wh_date(e, true) else remrp.wh_date(ls, false) end where id = p_wo;
  return cur;
end $function$;

-- Plan one works order (and its open sub works orders first) forward with capacity. Returns the hour (working-hour
-- clock) when its parent may start: last process finish plus that process's buffer.
-- p_from: a manual planned start (may be a frozen day); null = auto, from the first open day.
create or replace function remrp.plan_work_order(p_wo integer, p_from date default null)
 returns numeric language plpgsql security definer set search_path to '' as $function$
declare
  e date := remrp.first_open_day(); z date; cur numeric; c record; s record; o record; d date; n integer;
  left_h numeric; avail numeric; used numeric; take numeric; st_h numeric; fin numeric; smax numeric; stepstart numeric;
  wo_start numeric; wo_end numeric;
begin
  z := case when p_from is null then e else least(e, p_from) end;   -- loads before z are fixed
  cur := remrp.wh_end(case when p_from is null then e else p_from end) - 8;
  for c in select w.id from remrp.work_order w join remrp.work_order_status ws on ws.code = w.status
           where w.parent_work_order_id = p_wo and ws.is_open order by w.id loop
    if p_from is null then cur := greatest(cur, remrp.plan_work_order(c.id, null)); else perform remrp.plan_work_order(c.id, null); end if;
  end loop;
  update remrp.wo_op_load l set hours = 0 from remrp.work_order_operation op where op.id = l.operation_id and op.work_order_id = p_wo and l.day >= z and l.hours <> 0;
  for s in select distinct seq from remrp.work_order_operation where work_order_id = p_wo order by seq loop
    stepstart := cur; smax := cur;
    for o in select * from remrp.work_order_operation where work_order_id = p_wo and seq = s.seq order by line_no loop
      left_h := greatest(greatest(coalesce(o.hours_planned, 0) - coalesce(o.hours_actual, 0), 0)
                - coalesce((select sum(l.hours) from remrp.wo_op_load l where l.operation_id = o.id and l.day < z), 0), 0);
      st_h := null;
      if o.elapsed or left_h <= 0.0001 then
        st_h := stepstart; fin := stepstart + case when o.elapsed then left_h else 0 end;
      else
        d := remrp.wh_date(stepstart, false); n := 0;
        loop
          if extract(isodow from d) < 6 then
            avail := remrp.process_hours_available(o.process_id, d);
            select coalesce(sum(l.hours), 0) into used from remrp.wo_op_load l join remrp.work_order_operation x on x.id = l.operation_id
              join remrp.work_order w on w.id = x.work_order_id join remrp.work_order_status ws on ws.code = w.status
              where x.process_id = o.process_id and l.day = d and ws.is_open;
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
          if n > 400 then  -- no capacity found within the horizon: park the rest on this day
            insert into remrp.wo_op_load (operation_id, day, hours) values (o.id, d, left_h)
              on conflict (operation_id, day) do update set hours = remrp.wo_op_load.hours + excluded.hours;
            st_h := coalesce(st_h, remrp.wh_end(d) - 8); fin := remrp.wh_end(d); exit;
          end if;
        end loop;
      end if;
      update remrp.work_order_operation set planned_start = remrp.wh_date(st_h, false), planned_date = remrp.wh_date(greatest(fin, st_h + 0.0001), true) where id = o.id;
      wo_start := least(coalesce(wo_start, st_h), st_h); wo_end := greatest(coalesce(wo_end, fin), fin);
      smax := greatest(smax, fin + coalesce(o.wait_hours, 0));
    end loop;
    cur := smax;
  end loop;
  update remrp.work_order set start_date = remrp.wh_date(coalesce(wo_start, cur), false),
    planned_end = remrp.wh_date(greatest(coalesce(wo_end, cur), coalesce(wo_start, cur) + 0.0001), true) where id = p_wo;
  return cur;
end $function$;

-- Re-plan every open works order: free all unfrozen capacity, then plan top-level works orders oldest first.
create or replace function remrp.replan_all_work_orders()
 returns integer language plpgsql security definer set search_path to '' as $function$
declare e date := remrp.first_open_day(); w record; n integer := 0;
begin
  update remrp.wo_op_load set hours = 0 where day >= e and hours <> 0;
  for w in select x.id from remrp.work_order x join remrp.work_order_status ws on ws.code = x.status
           where x.parent_work_order_id is null and ws.is_open order by x.id loop
    perform remrp.plan_work_order(w.id, null); n := n + 1;
  end loop;
  return n;
end $function$;

-- New trees are planned as soon as they are created (top level only).
create or replace function remrp.build_work_order_tree(p_product_id integer, p_qty numeric, p_variant_id integer, p_due_date date, p_end_hour numeric, p_sales_order_line_id integer, p_parent_work_order_id integer, p_depth integer)
 returns integer language plpgsql security definer set search_path to '' as $function$
declare wid integer; m record; s numeric;
begin
  if p_depth > 10 then raise exception 'BOM is more than 10 levels deep (loop?)' using errcode = 'check_violation'; end if;
  wid := remrp.create_work_order(p_product_id, p_qty, p_variant_id, p_due_date, p_sales_order_line_id, p_parent_work_order_id, null);
  s := case when p_end_hour is not null or p_due_date is not null then remrp.schedule_work_order(wid, p_end_hour) end;
  for m in select wm.product_id, wm.qty_required from remrp.work_order_material wm join remrp.product p on p.id = wm.product_id join remrp.product_type t on t.id = p.product_type_id
           where wm.work_order_id = wid and t.code in ('MI', 'SA') and wm.qty_required > 0
             and exists (select 1 from remrp.bom_line b where b.parent_product_id = p.id) order by wm.line_no loop
    perform remrp.build_work_order_tree(m.product_id, m.qty_required, null, case when s is null then null else remrp.wh_date(s, true) end, s, null, wid, p_depth + 1);
  end loop;
  if p_depth = 0 and p_parent_work_order_id is null then perform remrp.plan_work_order(wid, null); end if;
  return wid;
end $function$;

-- Due-date changes recompute latest start only (planned dates are capacity-based).
create or replace function remrp.reschedule_work_order_tree(p_wo integer, p_end_hour numeric default null)
 returns void language plpgsql security definer set search_path to '' as $function$
declare s numeric; c record;
begin
  s := remrp.schedule_work_order(p_wo, p_end_hour);
  for c in select id from remrp.work_order where parent_work_order_id = p_wo loop
    if s is not null then update remrp.work_order set due_date = remrp.wh_date(s, true) where id = c.id; end if;
    perform remrp.reschedule_work_order_tree(c.id, s);
  end loop;
end $function$;

-- run once: select remrp.reschedule_work_order_tree(id) from remrp.work_order where parent_work_order_id is null and due_date is not null;
-- run once: select remrp.replan_all_work_orders();
