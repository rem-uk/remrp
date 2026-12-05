-- Customers: standalone for now, linked only to currency.
create table customer (
  id integer generated always as identity primary key,
  name text not null check (btrim(name) <> ''),
  contact_name text, email text, phone text, address text, delivery_address text,
  currency char(3) not null default 'GBP' references currency(code),
  xero_contact_id text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index customer_name_ci on customer (lower(btrim(name)));
create trigger customer_set_updated_at before update on customer for each row execute function set_updated_at();
alter table customer enable row level security;
create policy "anon read" on customer for select to anon using (true);
create policy "anon insert" on customer for insert to anon with check (true);
create policy "anon update" on customer for update to anon using (true) with check (true);
grant select, insert, update on customer to anon;
grant all on customer to service_role;
