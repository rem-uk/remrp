-- Selling price matrix (James 2026-12-07): named price bands (one default), price per product per band, customer price band.
create table public.price_band (
  id integer generated always as identity primary key,
  code text not null unique constraint price_band_code_check check (code ~ '^[A-Z0-9+_-]+$'),
  name text not null,
  currency char(3) not null default 'GBP' references public.currency(code),
  is_default boolean not null default false,
  sort_order integer not null default 0,
  active boolean not null default true
);
create unique index price_band_one_default on public.price_band (is_default) where is_default;
insert into public.price_band (code, name, is_default, sort_order) values ('STD', 'Standard', true, 1);
create table public.product_price (
  product_id integer not null references public.product(id) on delete cascade,
  price_band_id integer not null references public.price_band(id) on delete cascade,
  price numeric(12,2) not null check (price >= 0),
  updated_at timestamptz not null default now(),
  primary key (product_id, price_band_id)
);
create index product_price_band on public.product_price (price_band_id);
alter table public.customer add column price_band_id integer references public.price_band(id);
alter table public.price_band enable row level security;
alter table public.product_price enable row level security;
create policy "anon all" on public.price_band for all to anon using (true) with check (true);
create policy "anon all" on public.product_price for all to anon using (true) with check (true);
grant select, insert, update, delete on public.price_band, public.product_price to anon;
