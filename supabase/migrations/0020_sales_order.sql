-- Sales orders and lines. Status is a lookup table; order numbers come from a sequence (SO1001...).
create table sales_order_status (code text primary key, name text not null, sort_order integer not null default 0, is_open boolean not null default true);
insert into sales_order_status (code, name, sort_order, is_open) values
  ('DRAFT', 'Draft', 10, true), ('CONF', 'Confirmed', 20, true), ('PART', 'Part despatched', 30, true), ('DESP', 'Despatched', 40, false), ('CANC', 'Cancelled', 50, false);
create sequence sales_order_no_seq start 1001;
create table sales_order (
  id integer generated always as identity primary key,
  order_no text not null unique default ('SO' || nextval('sales_order_no_seq')),
  customer_id integer not null references customer(id),
  order_date date not null default current_date,
  required_date date, customer_ref text,
  status text not null default 'DRAFT' references sales_order_status(code),
  currency char(3) not null default 'GBP' references currency(code),
  delivery_address text, notes text, xero_id text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index sales_order_customer on sales_order (customer_id);
create trigger sales_order_set_updated_at before update on sales_order for each row execute function set_updated_at();
create table sales_order_line (
  id integer generated always as identity primary key,
  sales_order_id integer not null references sales_order(id) on delete cascade,
  line_no integer not null,
  product_id integer not null references product(id),
  description text,
  qty numeric(14,4) not null check (qty > 0),
  unit_price numeric(12,4) not null default 0 check (unit_price >= 0),
  discount_pct numeric(5,2) not null default 0 check (discount_pct between 0 and 100),
  make_to_order boolean not null default false,
  required_date date,
  qty_despatched numeric(14,4) not null default 0 check (qty_despatched >= 0),
  notes text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index sales_order_line_order on sales_order_line (sales_order_id, line_no);
create index sales_order_line_product on sales_order_line (product_id);
create trigger sales_order_line_set_updated_at before update on sales_order_line for each row execute function set_updated_at();
alter table sales_order_status enable row level security;
alter table sales_order enable row level security;
alter table sales_order_line enable row level security;
create policy "anon read" on sales_order_status for select to anon using (true);
create policy "anon read" on sales_order for select to anon using (true);
create policy "anon insert" on sales_order for insert to anon with check (true);
create policy "anon update" on sales_order for update to anon using (true) with check (true);
create policy "anon read" on sales_order_line for select to anon using (true);
create policy "anon insert" on sales_order_line for insert to anon with check (true);
create policy "anon update" on sales_order_line for update to anon using (true) with check (true);
create policy "anon remove" on sales_order_line for delete to anon using (true);
grant select on sales_order_status to anon;
grant select, insert, update on sales_order to anon;
grant select, insert, update, delete on sales_order_line to anon;
grant usage on sequence sales_order_no_seq to anon;
