-- Exchange rates (James 2026-12-14): rate = units of the currency per £1 (GBP is always 1). Maintained on Setup > Currencies.
-- Rates seeded below are approximate; update them on the Setup screen.
alter table currency add column rate numeric(14,6) check (rate > 0),
  add column rate_date date,
  add column sort_order integer not null default 100;
alter table currency add constraint currency_gbp_rate_check check (code <> 'GBP' or rate = 1);
update currency set rate = 1, rate_date = current_date, sort_order = 1 where code = 'GBP';
update currency set rate = 1.15, rate_date = current_date, sort_order = 2 where code = 'EUR';
update currency set rate = 1.33, rate_date = current_date, sort_order = 3 where code = 'USD';
update currency set rate = 9.60, rate_date = current_date, sort_order = 4 where code = 'CNY';
create policy "anon write" on currency for insert to anon with check (true);
create policy "anon update" on currency for update to anon using (true) with check (true);
grant insert, update on currency to anon;
