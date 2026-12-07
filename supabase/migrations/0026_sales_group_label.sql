-- Group is shown as Sales group on screens (James 2026-12-07).
update public.field_rule set label = 'Sales group' where table_name = 'product' and field_name = 'product_group_id';
comment on table public.product_group is 'Sales group (shown as Sales group on screens). FG only.';
