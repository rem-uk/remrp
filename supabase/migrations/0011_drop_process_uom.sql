-- Processes are always time based (rate is per hour), so they don't need a unit of measure.
alter table process drop column if exists product_uom_id;
