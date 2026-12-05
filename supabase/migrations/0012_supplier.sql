create table public.supplier (
  id integer generated always as identity primary key,
  name text not null check (btrim(name) <> ''),
  contact_name text,
  email text,
  phone text,
  address text,
  currency char(3) not null default 'GBP' check (currency ~ '^[A-Z]{3}$'),
  lead_time_days integer check (lead_time_days >= 0),
  xero_contact_id text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index supplier_name_ci on public.supplier (lower(btrim(name)));
create trigger supplier_set_updated_at before update on public.supplier for each row execute function public.set_updated_at();

alter table public.product add column supplier_id integer references public.supplier(id);
create index product_supplier_id on public.product (supplier_id);

-- Carry existing free-text names across; merge case variants, prefer a capitalised spelling; 'na' means none.
insert into public.supplier (name)
select distinct on (lower(btrim(supplier_name))) btrim(supplier_name)
from public.product
where nullif(btrim(supplier_name), '') is not null and lower(btrim(supplier_name)) <> 'na'
order by lower(btrim(supplier_name)), (btrim(supplier_name) ~ '^[A-Z]') desc, btrim(supplier_name);

-- Field rules: supplier_id follows supplier_name (RM only).
insert into public.field_rule (table_name, type_code, field_name, mode, label)
select table_name, type_code, 'supplier_id', mode, label from public.field_rule
where table_name = 'product' and field_name = 'supplier_name'
on conflict do nothing;

-- Keep supplier_id and supplier_name in step. supplier_name stays as a read-only mirror for now.
create or replace function public.sync_product_supplier() returns trigger
language plpgsql set search_path = '' as $$
declare s record;
begin
  if tg_op = 'UPDATE' and new.supplier_id is not distinct from old.supplier_id
     and new.supplier_name is distinct from old.supplier_name then
    new.supplier_id := null;            -- name changed on its own: resolve from name below
  end if;
  if new.supplier_id is not null then
    select id, name into s from public.supplier where id = new.supplier_id;
    new.supplier_name := s.name;
  elsif nullif(btrim(new.supplier_name), '') is not null and lower(btrim(new.supplier_name)) <> 'na' then
    select id, name into s from public.supplier where lower(btrim(name)) = lower(btrim(new.supplier_name));
    if not found then
      raise exception 'Unknown supplier "%". Add it on the Suppliers tab first.', new.supplier_name using errcode = 'foreign_key_violation';
    end if;
    new.supplier_id := s.id; new.supplier_name := s.name;
  else
    new.supplier_name := null;
  end if;
  return new;
end $$;
-- Runs after product_check_prices (alphabetical), so hidden fields are already nulled.
create trigger product_supplier_sync before insert or update on public.product
for each row execute function public.sync_product_supplier();

update public.product set supplier_name = supplier_name;  -- fires the sync: sets supplier_id, tidies names, clears 'na'

alter table public.supplier enable row level security;
create policy "anon read" on public.supplier for select to anon using (true);
create policy "anon insert" on public.supplier for insert to anon with check (true);
create policy "anon update" on public.supplier for update to anon using (true) with check (true);
grant select, insert, update on public.supplier to anon;
grant all on public.supplier to service_role;
