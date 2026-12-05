alter table public.product add column batch_qty numeric(12,3) check (batch_qty > 0);
comment on column public.product.batch_qty is 'Manufacturing batch quantity (MI only, via field_rule).';
insert into public.field_rule (table_name, type_code, field_name, mode, label)
  values ('product','MI','batch_qty','optional','Batch qty');
