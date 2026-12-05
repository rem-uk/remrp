-- Hide notes for every product type (James 2026-12-05: "remove notes field from all screens for now").
-- Field stays in the table; set a mode back to 'optional' to show it again.
insert into field_rule (table_name, type_code, field_name, mode, label)
select 'product', code, 'notes', 'hidden', 'Notes' from product_type
on conflict do nothing;
