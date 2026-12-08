-- Automatic works orders: a works order for the item plus works orders for every made sub assembly / made item
-- below it (all levels, each linked to its parent works order). The manual single-level create_work_order stays.
create function create_work_order_tree(p_product_id integer, p_qty numeric, p_variant_id integer default null, p_due_date date default null,
  p_sales_order_line_id integer default null, p_parent_work_order_id integer default null, p_depth integer default 0) returns integer
language plpgsql security definer set search_path = '' as $$
declare wid integer; m record;
begin
  if p_depth > 10 then raise exception 'BOM is more than 10 levels deep (loop?)' using errcode = 'check_violation'; end if;
  wid := create_work_order(p_product_id, p_qty, p_variant_id, p_due_date, p_sales_order_line_id, p_parent_work_order_id, null);
  for m in select wm.product_id, wm.qty_required from work_order_material wm join product p on p.id = wm.product_id join product_type t on t.id = p.product_type_id
           where wm.work_order_id = wid and t.code in ('MI', 'SA') and not coalesce(p.is_placeholder, false) and wm.qty_required > 0
             and exists (select 1 from bom_line b where b.parent_product_id = p.id) order by wm.line_no loop
    perform create_work_order_tree(m.product_id, m.qty_required, null, p_due_date, null, wid, p_depth + 1);
  end loop;
  return wid;
end $$;
-- Raise works orders (with their sub works orders) for every line of a sales order that has a BOM and no works order yet.
create function create_work_orders_for_order(p_sales_order_id integer) returns integer
language plpgsql security definer set search_path = '' as $$
declare l record; n integer := 0; due date;
begin
  select required_date into due from sales_order where id = p_sales_order_id;
  for l in select sl.* from sales_order_line sl where sl.sales_order_id = p_sales_order_id
           and not exists (select 1 from work_order w where w.sales_order_line_id = sl.id)
           and exists (select 1 from bom_line b where b.parent_product_id = sl.product_id) order by sl.line_no loop
    perform create_work_order_tree(l.product_id, l.qty, l.variant_id, due, l.id, null, 0); n := n + 1;
  end loop;
  return n;
end $$;
grant execute on function create_work_order_tree(integer, numeric, integer, date, integer, integer, integer) to anon;
grant execute on function create_work_orders_for_order(integer) to anon;
