-- Mirror of live migration remrp_fixed_planned_starts (2026-12-09).
alter table remrp.work_order add column if not exists start_fixed boolean not null default false;
comment on column remrp.work_order.start_fixed is 'Planned start set by hand (WO card or drag and drop): kept by Re-plan all and placed regardless of other works orders.';
create or replace function remrp.plan_work_order(p_wo integer, p_from date default null)
 returns numeric language plpgsql security definer set search_path to '' as $function$
declare
  e date := remrp.first_open_day(); z date; cur numeric; c record; s record; o record; d date; n integer;
  left_h numeric; avail numeric; used numeric; take numeric; st_h numeric; fin numeric; smax numeric; stepstart numeric;
  wo_start numeric; wo_end numeric;
begin
  z := case when p_from is null then e else least(e, p_from) end;   
  cur := remrp.wh_end(case when p_from is null then e else p_from end) - 8;
  for c in select w.id, case when w.start_fixed then w.start_date end as fixed_from from remrp.work_order w join remrp.work_order_status ws on ws.code = w.status
           where w.parent_work_order_id = p_wo and ws.is_open order by w.id loop
    if p_from is null then cur := greatest(cur, remrp.plan_work_order(c.id, c.fixed_from)); else perform remrp.plan_work_order(c.id, c.fixed_from); end if;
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
            if p_from is not null then used := 0; end if;  -- fixed (manual) start: placed on the day regardless of other works orders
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
  update remrp.work_order set start_fixed = (p_from is not null), start_date = remrp.wh_date(coalesce(wo_start, cur), false),
    planned_end = remrp.wh_date(greatest(coalesce(wo_end, cur), coalesce(wo_start, cur) + 0.0001), true) where id = p_wo;
  return cur;
end $function$;

create or replace function remrp.replan_all_work_orders()
 returns integer language plpgsql security definer set search_path to '' as $function$
declare e date := remrp.first_open_day(); w record; n integer := 0;
begin
  update remrp.wo_op_load set hours = 0 where day >= e and hours <> 0;
  -- fixed (manual) starts first, then everything else oldest first
  for w in select x.id, x.start_date from remrp.work_order x join remrp.work_order_status ws on ws.code = x.status
           where x.start_fixed and x.start_date is not null and ws.is_open order by x.start_date, x.id loop
    perform remrp.plan_work_order(w.id, w.start_date); n := n + 1;
  end loop;
  for w in select x.id from remrp.work_order x join remrp.work_order_status ws on ws.code = x.status
           where x.parent_work_order_id is null and not x.start_fixed and ws.is_open order by x.id loop
    perform remrp.plan_work_order(w.id, null); n := n + 1;
  end loop;
  return n;
end $function$;
