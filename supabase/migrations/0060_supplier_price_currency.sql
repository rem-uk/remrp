-- Supplier prices are in the supplier's currency; the item's cost price (std cost) is in £ (James 2026-12-14).
-- product.cost_price = default supplier's price ÷ the currency's rate per £1. Kept in step when a supplier price,
-- a currency rate or a supplier's currency changes. Editing the £ cost on an item converts back to the supplier's currency.
set search_path = remrp;

-- Units of currency c per £1 (1 for GBP or when no rate is held).
create or replace function remrp.currency_rate(c text) returns numeric language sql stable set search_path = '' as $$
  select coalesce((select nullif(rate, 0) from remrp.currency where code = c), 1) $$;

create or replace function remrp.product_supplier_after() returns trigger language plpgsql set search_path = '' as $function$
declare pid integer; d record;
begin
  if pg_trigger_depth() > 1 then return null; end if;  -- nested changes made by these triggers themselves
  for pid in select distinct x from unnest(array[case when tg_op <> 'INSERT' then old.product_id end, case when tg_op <> 'DELETE' then new.product_id end]) x where x is not null loop
    if not exists (select 1 from remrp.product_supplier where product_id = pid and is_default) then
      update remrp.product_supplier set is_default = true
      where id = (select id from remrp.product_supplier where product_id = pid order by id limit 1);
    end if;
    select ps.supplier_id, ps.supplier_part_no, ps.lead_time_days, round(ps.cost_price / remrp.currency_rate(s.currency), 4) as cost_price into d
      from remrp.product_supplier ps join remrp.supplier s on s.id = ps.supplier_id where ps.product_id = pid and ps.is_default;
    if not found then  -- no suppliers left: clear the supplier fields, keep the last cost price
      update remrp.product set supplier_id = null, supplier_name = null, supplier_part_no = null, lead_time_days = null where id = pid and supplier_id is not null;
    else
      update remrp.product set supplier_id = d.supplier_id, supplier_name = null, supplier_part_no = d.supplier_part_no, lead_time_days = d.lead_time_days, cost_price = d.cost_price
      where id = pid and (supplier_id, supplier_part_no, lead_time_days, cost_price) is distinct from (d.supplier_id, d.supplier_part_no, d.lead_time_days, d.cost_price);
    end if;
  end loop;
  return null;
end $function$;

create or replace function remrp.product_to_supplier_row() returns trigger language plpgsql set search_path = '' as $function$
declare r numeric; cost_changed boolean;
begin
  if pg_trigger_depth() > 1 or new.supplier_id is null then return null; end if;
  if tg_op = 'UPDATE' and (new.supplier_id, new.supplier_part_no, new.lead_time_days, new.cost_price) is not distinct from (old.supplier_id, old.supplier_part_no, old.lead_time_days, old.cost_price) then return null; end if;
  select remrp.currency_rate(currency) into r from remrp.supplier where id = new.supplier_id;
  cost_changed := tg_op = 'INSERT' or new.cost_price is distinct from old.cost_price;
  update remrp.product_supplier set cost_price = case when cost_changed then round(coalesce(new.cost_price, 0) * r, 4) else cost_price end,
    supplier_part_no = new.supplier_part_no, lead_time_days = new.lead_time_days, is_default = true
  where product_id = new.id and supplier_id = new.supplier_id;
  if not found then
    insert into remrp.product_supplier (product_id, supplier_id, cost_price, supplier_part_no, lead_time_days, is_default)
    values (new.id, new.supplier_id, round(coalesce(new.cost_price, 0) * r, 4), new.supplier_part_no, new.lead_time_days, true);
  end if;
  return null;
end $function$;

-- Re-derive £ cost prices for items whose default supplier uses currency c (or is supplier sid).
create or replace function remrp.refresh_supplier_costs(c text, sid integer default null) returns integer language plpgsql set search_path = '' as $function$
declare n integer;
begin
  update remrp.product p set cost_price = round(ps.cost_price / remrp.currency_rate(s.currency), 4)
  from remrp.product_supplier ps join remrp.supplier s on s.id = ps.supplier_id
  where ps.product_id = p.id and ps.is_default and (s.currency = c or s.id = sid)
    and p.cost_price is distinct from round(ps.cost_price / remrp.currency_rate(s.currency), 4);
  get diagnostics n = row_count; return n;
end $function$;

create or replace function remrp.currency_rate_changed() returns trigger language plpgsql set search_path = '' as $function$
begin perform remrp.refresh_supplier_costs(new.code); return null; end $function$;
drop trigger if exists currency_rate_changed on remrp.currency;
create trigger currency_rate_changed after update of rate on remrp.currency for each row
  when (new.rate is distinct from old.rate) execute function remrp.currency_rate_changed();

create or replace function remrp.supplier_currency_changed() returns trigger language plpgsql set search_path = '' as $function$
begin perform remrp.refresh_supplier_costs(null, new.id); return null; end $function$;
drop trigger if exists supplier_currency_changed on remrp.supplier;
create trigger supplier_currency_changed after update of currency on remrp.supplier for each row
  when (new.currency is distinct from old.currency) execute function remrp.supplier_currency_changed();
