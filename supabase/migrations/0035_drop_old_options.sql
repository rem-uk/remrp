-- remrp: remove the old per-product option setup (replaced by option codes in the BOM).
-- Run in the Supabase SQL editor (project burwain). Touches only the remrp schema.
begin;

-- 1. Old link table: which option groups each FG offered (5 rows, no longer read by the app).
drop table if exists remrp.product_option_group;   -- also drops its trigger product_option_group_check

-- 2. Shared check function: keep the option_swap checks, drop the old branch.
create or replace function remrp.check_option_rows()
 returns trigger language plpgsql set search_path to '' as $function$
declare ph boolean; t1 integer; t2 integer;
begin
  select is_placeholder, product_type_id into ph, t1 from remrp.product where id = new.placeholder_product_id;
  if ph is not true then raise exception 'The swapped item must be a placeholder' using errcode = 'check_violation'; end if;
  select is_placeholder, product_type_id into ph, t2 from remrp.product where id = new.product_id;
  if ph is true then raise exception 'The replacement item cannot be a placeholder' using errcode = 'check_violation'; end if;
  if t1 is distinct from t2 then raise exception 'The replacement must be the same type as the placeholder (RM for RM, SA for SA)' using errcode = 'check_violation'; end if;
  return new;
end $function$;

-- 3. Field rule for the old Options box on the FG product card.
delete from remrp.field_rule where table_name = 'product' and field_name = 'options';

commit;
