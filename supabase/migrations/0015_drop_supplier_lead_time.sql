-- Lead time is per product supplier, not per supplier.
alter table supplier drop column if exists lead_time_days;
