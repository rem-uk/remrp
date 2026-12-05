create table public.process (
  id smallint generated always as identity primary key,
  process text not null unique,
  cost_per_hour numeric(10,2) not null check (cost_per_hour >= 0)
);
comment on table public.process is 'Manufacturing processes (work centres) and their hourly cost.';
insert into public.process (process, cost_per_hour) values
  ('CNC1',20),('CNC2',20),('EDGE',20),('GERB',20),('UPH',20),('SEW',20),('CUT',20),('JOIN',20),('ASSY',20),('PACK',20);
alter table public.process enable row level security;
create policy "anon read" on public.process for select to anon using (true);
grant select on public.process to anon;
