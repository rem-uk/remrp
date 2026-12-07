-- Made to order hidden for now (James 2026-12-07); options allowed on any FG, Options box governed by its own field_rule.
update public.field_rule set mode = 'hidden' where table_name = 'product' and type_code = 'FG' and field_name = 'make_to_order';
insert into public.field_rule (table_name, type_code, field_name, mode, label) values ('product','FG','options','optional','Options');
create or replace function public.check_option_rows() returns trigger language plpgsql set search_path = '' as $$
declare t text; ph boolean;
begin
  if tg_table_name = 'product_option_group' then
    select pt.code into t from public.product p join public.product_type pt on pt.id = p.product_type_id where p.id = new.product_id;
    if t is distinct from 'FG' then
      raise exception 'Options are only for finished goods' using errcode = 'check_violation';
    end if;
  elsif tg_table_name = 'option_swap' then
    select is_placeholder into ph from public.product where id = new.placeholder_product_id;
    if ph is not true then raise exception 'The swapped item must be a placeholder' using errcode = 'check_violation'; end if;
    select is_placeholder into ph from public.product where id = new.product_id;
    if ph is true then raise exception 'The replacement item cannot be a placeholder' using errcode = 'check_violation'; end if;
  end if;
  return new;
end $$;
