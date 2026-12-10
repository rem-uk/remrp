-- Mirror of live migration remrp_opt_hide_sales_group (2026-12-10).
insert into remrp.field_rule (table_name, type_code, field_name, mode) select 'product', 'OPT', 'product_group_id', 'hidden'
where not exists (select 1 from remrp.field_rule where table_name = 'product' and type_code = 'OPT' and field_name = 'product_group_id');
