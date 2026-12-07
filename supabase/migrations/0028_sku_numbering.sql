-- Structured product codes (James 2026-12-07): 6 digits, first digit per type (data in product_type.sku_prefix), next code given on insert.
alter table public.product_type add column sku_prefix text check (sku_prefix ~ '^[0-9]$');
update public.product_type set sku_prefix = case code when 'RM' then '1' when 'MI' then '7' when 'SA' then '8' when 'FG' then '9' end where code in ('RM','MI','SA','FG');
create function public.assign_sku() returns trigger language plpgsql set search_path = '' as $$
declare pre text; lbl text; nxt integer;
begin
  select sku_prefix, label into pre, lbl from public.product_type where id = new.product_type_id;
  if pre is null then return new; end if;
  new.sku := nullif(btrim(new.sku), '');
  if tg_op = 'INSERT' and new.sku is null then
    perform pg_advisory_xact_lock(hashtext('remrp_sku_' || pre));
    select coalesce(max(substr(sku, 2)::integer), 0) + 1 into nxt from public.product where sku ~ ('^' || pre || '[0-9]{5}$');
    if nxt > 99999 then raise exception 'No % codes left', lbl using errcode = 'check_violation'; end if;
    new.sku := pre || lpad(nxt::text, 5, '0');
    return new;
  end if;
  if tg_op = 'UPDATE' and new.sku is not distinct from old.sku and new.product_type_id = old.product_type_id then return new; end if;
  if new.sku is null or new.sku !~ ('^' || pre || '[0-9]{5}$') then
    raise exception '% codes must be 6 digits starting with %', lbl, pre using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger product_assign_sku before insert or update of sku, product_type_id on public.product for each row execute function public.assign_sku();
create function public.next_sku(p_type_id integer) returns text language sql stable set search_path = '' as $$
  select t.sku_prefix || lpad((coalesce(max(substr(p.sku, 2)::integer), 0) + 1)::text, 5, '0')
  from public.product_type t left join public.product p on p.sku ~ ('^' || t.sku_prefix || '[0-9]{5}$') where t.id = p_type_id and t.sku_prefix is not null group by t.sku_prefix $$;
grant execute on function public.next_sku(integer) to anon;
-- Existing codes that don't fit: see sql/renumber_product_codes.sql (run by hand).
