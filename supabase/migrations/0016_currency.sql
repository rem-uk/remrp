-- Currency lookup for suppliers. RMB uses its ISO code CNY (what Xero expects).
create table currency (
  code char(3) primary key check (code ~ '^[A-Z]{3}$'),
  name text not null,
  symbol text,
  active boolean not null default true
);
insert into currency (code, name, symbol) values
  ('GBP', 'Pound sterling', '£'), ('EUR', 'Euro', '€'), ('USD', 'US dollar', '$'), ('CNY', 'Chinese yuan (RMB)', '¥');
alter table supplier add constraint supplier_currency_fkey foreign key (currency) references currency(code);
alter table currency enable row level security;
create policy "anon read" on currency for select to anon using (true);
grant select on currency to anon;
grant all on currency to service_role;
