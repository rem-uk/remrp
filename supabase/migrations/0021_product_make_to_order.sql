-- Made to order Y/N on the stock item (FG only, governed by field_rule; null for other types).
alter table public.product add column make_to_order boolean;
comment on column public.product.make_to_order is 'Made to order (Y) or made to stock (N). FG only, governed by field_rule; null for other types.';
insert into public.field_rule (table_name, type_code, field_name, mode, label) values ('product','FG','make_to_order','required','Made to order');
update public.product p set make_to_order = false from public.product_type t where t.id = p.product_type_id and t.code = 'FG';
