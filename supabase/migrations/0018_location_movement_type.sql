create table location (
  id integer generated always as identity primary key,
  code text not null unique check (code ~ '^[A-Z0-9_-]{1,12}$'),
  name text not null check (btrim(name) <> ''),
  location_type text not null default 'stores' check (location_type in ('stores', 'wip', 'despatch', 'quarantine', 'other')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger location_set_updated_at before update on location for each row execute function set_updated_at();
insert into location (code, name, location_type) values
  ('MAIN', 'Main stores', 'stores'), ('WIP', 'Production', 'wip'), ('DESP', 'Despatch', 'despatch'), ('QUAR', 'Quarantine', 'quarantine');
-- effect: in = into to_location, out = out of from_location, transfer = from -> to.
create table movement_type (
  id integer generated always as identity primary key,
  code text not null unique check (code ~ '^[A-Z0-9+_-]{1,8}$'),
  name text not null check (btrim(name) <> ''),
  effect text not null check (effect in ('in', 'out', 'transfer')),
  reference_label text,
  reference_required boolean not null default false,
  sort_order integer not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger movement_type_set_updated_at before update on movement_type for each row execute function set_updated_at();
insert into movement_type (code, name, effect, reference_label, reference_required, sort_order) values
  ('GRN', 'Goods received from supplier', 'in', 'PO number', false, 10),
  ('ISS', 'Issue to works order', 'out', 'Works order number', false, 20),
  ('WOR', 'Works order completion', 'in', 'Works order number', false, 30),
  ('DSP', 'Despatch to customer', 'out', 'Sales order number', false, 40),
  ('TRF', 'Transfer between locations', 'transfer', null, false, 50),
  ('ADJ+', 'Adjustment in', 'in', 'Reason', true, 60),
  ('ADJ-', 'Adjustment out', 'out', 'Reason', true, 70),
  ('RTS', 'Return to supplier', 'out', 'PO number', false, 80),
  ('CRT', 'Customer return', 'in', 'Sales order number', false, 90);
alter table location enable row level security;
alter table movement_type enable row level security;
create policy "anon read" on location for select to anon using (true);
create policy "anon insert" on location for insert to anon with check (true);
create policy "anon update" on location for update to anon using (true) with check (true);
create policy "anon read" on movement_type for select to anon using (true);
create policy "anon insert" on movement_type for insert to anon with check (true);
create policy "anon update" on movement_type for update to anon using (true) with check (true);
grant select, insert, update on location, movement_type to anon;
grant all on location, movement_type to service_role;
