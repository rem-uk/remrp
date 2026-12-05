-- Group applies to finished goods only (James 2026-12-05).
insert into field_rule (table_name, type_code, field_name, mode, label)
select 'product', code, 'product_group_id', case when code = 'FG' then 'optional' else 'hidden' end, 'Group' from product_type
on conflict do nothing;
