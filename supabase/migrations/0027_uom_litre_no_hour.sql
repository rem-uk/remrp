-- UOM changes (James 2026-12-07): Roll renamed Litre; Hour removed (run in SQL editor: sql/remove_uom_hour.sql).
update public.product_uom set description = 'Litre' where description = 'Roll';
delete from public.product_uom where description = 'Hour' and not exists (select 1 from public.product p where p.product_uom_id = public.product_uom.id);
