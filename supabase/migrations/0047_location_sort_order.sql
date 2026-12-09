-- remrp: location display order (MAIN, WIP, DESP, QUAR). Run in the Supabase SQL editor (project burwain). Touches only the remrp schema.
begin;
alter table remrp.location add column if not exists sort_order integer not null default 100;
update remrp.location set sort_order = case code when 'MAIN' then 10 when 'WIP' then 20 when 'DESP' then 30 when 'QUAR' then 40 else 100 end;
commit;
