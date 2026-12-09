-- Option codes become their own product type OPT (replaces product.is_placeholder).
insert into remrp.product_type (code, label, sku_prefix) values ('OPT', 'Option', '5');
insert into remrp.bom_rule (parent_type_code, component_kind) values ('FG', 'OPT'), ('SA', 'OPT'), ('MI', 'OPT');
update remrp.field_rule set mode = 'hidden' where table_name = 'product' and field_name = 'is_placeholder';

-- OPT items: never tracked, no serial numbers; other fields follow field_rule (no OPT rows = hidden).
create or replace function remrp.check_product_prices()
 returns trigger language plpgsql set search_path to '' as $function$
declare t text;
begin
  select code into t from remrp.product_type where id = new.product_type_id;
  new := jsonb_populate_record(new, remrp.apply_field_rules('product', t, to_jsonb(new)));
  if t = 'OPT' then new.tracked := false; new.serialised := false; new.cost_price := null; end if;
  return new;
end $function$;

-- Variants: the option code must be an OPT item; the replacement a real RM, SA or MI.
create or replace function remrp.check_option_rows()
 returns trigger language plpgsql set search_path to '' as $function$
declare t text;
begin
  select pt.code into t from remrp.product p join remrp.product_type pt on pt.id = p.product_type_id where p.id = new.placeholder_product_id;
  if t is distinct from 'OPT' then raise exception 'The swapped item must be an option code (type OPT)' using errcode = 'check_violation'; end if;
  select pt.code into t from remrp.product p join remrp.product_type pt on pt.id = p.product_type_id where p.id = new.product_id;
  if t is null or t not in ('RM', 'SA', 'MI') then raise exception 'The replacement must be a real RM, SA or MI item' using errcode = 'check_violation'; end if;
  return new;
end $function$;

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
  return wid;
end $function$;

-- Convert the existing placeholders (4 RM rows) to OPT with new 5xxxxx codes.
with ph as (select id, sku, '5' || lpad(row_number() over (order by sku)::text, 5, '0') as nsku from remrp.product where is_placeholder),
g as (update remrp.option_group og set code = ph.nsku from ph where og.placeholder_product_id = ph.id and og.code = ph.sku returning og.id)
update remrp.product p set product_type_id = (select id from remrp.product_type where code = 'OPT'), sku = ph.nsku, is_placeholder = null, supplier_id = null, supplier_name = null
from ph where p.id = ph.id;
