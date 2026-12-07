-- Sub assemblies can be placeholders too; a swap must replace like with like (RM for RM, SA for SA).
insert into public.field_rule (table_name, type_code, field_name, mode, label) values ('product','SA','is_placeholder','optional','Placeholder');
create or replace function public.check_option_rows() returns trigger language plpgsql set search_path = '' as $$
declare t text; ph boolean; t1 integer; t2 integer;
begin
  if tg_table_name = 'product_option_group' then
    select pt.code into t from public.product p join public.product_type pt on pt.id = p.product_type_id where p.id = new.product_id;
    if t is distinct from 'FG' then
      raise exception 'Options are only for finished goods' using errcode = 'check_violation';
    end if;
  elsif tg_table_name = 'option_swap' then
    select is_placeholder, product_type_id into ph, t1 from public.product where id = new.placeholder_product_id;
    if ph is not true then raise exception 'The swapped item must be a placeholder' using errcode = 'check_violation'; end if;
    select is_placeholder, product_type_id into ph, t2 from public.product where id = new.product_id;
    if ph is true then raise exception 'The replacement item cannot be a placeholder' using errcode = 'check_violation'; end if;
    if t1 is distinct from t2 then raise exception 'The replacement must be the same type as the placeholder (RM for RM, SA for SA)' using errcode = 'check_violation'; end if;
  end if;
  return new;
end $$;
