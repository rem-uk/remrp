-- Mirror of live migration remrp_fg_forecast (2026-12-10).
create table remrp.fg_forecast (
  product_id integer not null references remrp.product(id) on delete cascade,
  period date not null check (extract(day from period) = 1),
  qty numeric(14,4) not null default 0 check (qty >= 0),
  updated_at timestamptz not null default now(),
  primary key (product_id, period));
-- + set_updated_at trigger, RLS anon read/insert/update/delete.
-- Buying page (client side): need = open WO RM materials (at WO planned start) + open SO lines without WOs (exploded via BOM)
-- + forecast minus SO qty in the same month (spread over that month's remaining weeks, exploded via BOM, options split by
-- 12-month sales mix). Netted weekly against stock on hand + open PO lines (drafts included); shortfall rounded up to
-- product_supplier.min_order_qty; order by = need week - lead time. Create draft POs groups by default supplier.
