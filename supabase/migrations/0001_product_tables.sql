-- remrp: product master and lookups (for a dedicated Supabase project, public schema)
-- Derived from the legacy "Product Tables" design, with rules agreed with James on 2026-12-04.

create table public.product_type (
  id smallint generated always as identity primary key,
  code text not null unique,
  label text not null
);
comment on table public.product_type is 'FG finished good, RM raw material, MI manufactured item (legacy PH phantom), SA sub assembly.';

create table public.product_subtype (
  id smallint generated always as identity primary key,
  product_type_id smallint not null references public.product_type(id),
  code text not null unique,
  label text not null,
  unique (product_type_id, id)
);
comment on table public.product_subtype is 'Subtype belongs to a type: MTS/MTO for FG, MRP/KB for RM. MI and SA have none.';

create table public.product_status (
  id smallint generated always as identity primary key,
  code text not null unique,
  description text not null
);

create table public.product_group (
  id smallint generated always as identity primary key,
  code text not null unique,
  description text not null
);

create table public.product_uom (
  id smallint generated always as identity primary key,
  code text not null unique,
  description text not null
);

create table public.product (
  id integer generated always as identity primary key,
  sku text not null unique,
  description text not null,
  product_type_id smallint not null references public.product_type(id),
  product_subtype_id smallint,
  tracked boolean not null default true,
  product_status_id smallint not null references public.product_status(id),
  product_group_id smallint references public.product_group(id),
  product_uom_id smallint not null references public.product_uom(id),
  cost_price numeric(12,4) check (cost_price >= 0),
  supplier_name text,
  supplier_part_no text,
  lead_time_days integer check (lead_time_days >= 0),
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (product_type_id, product_subtype_id) references public.product_subtype(product_type_id, id)
);
create index on public.product (product_type_id);
create index on public.product (product_group_id);

create function public.set_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;
create trigger product_set_updated_at before update on public.product
  for each row execute function public.set_updated_at();

-- RM/MI: cost required. FG/SA: cost always null. Supplier fields only for RM.
create function public.check_product_prices() returns trigger
language plpgsql set search_path = '' as $$
declare t text;
begin
  select code into t from public.product_type where id = new.product_type_id;
  if t in ('RM','MI') and new.cost_price is null then
    raise exception '% need a cost price', case t when 'RM' then 'Raw materials' else 'Manufactured items' end using errcode = 'check_violation';
  end if;
  if t in ('FG','SA') then
    new.cost_price := null;
  end if;
  if t is distinct from 'RM' then
    new.supplier_name := null;
    new.supplier_part_no := null;
  end if;
  return new;
end $$;
create trigger product_check_prices before insert or update on public.product
  for each row execute function public.check_product_prices();

-- Seed lookups
insert into public.product_type (code, label) values
  ('FG','Finished Good'),('RM','Raw Material'),('MI','Manufactured Item'),('SA','Sub Assembly');
insert into public.product_subtype (product_type_id, code, label)
  select t.id, v.code, v.label from (values
    ('FG','MTS','Made to Stock'),('FG','MTO','Made to Order'),
    ('RM','MRP','MRP Tracked Comp'),('RM','KB','Non-tracked Comp')) v(type_code, code, label)
  join public.product_type t on t.code = v.type_code;
insert into public.product_status (code, description) values ('0','Inactive'),('1','Active');
insert into public.product_group (code, description) values
  ('A','Chairs'),('B','Couches'),('C','Trolleys'),('D','Styling Units'),
  ('E','Misc'),('F','Metalwork'),('G','Wood');
insert into public.product_uom (code, description) values
  ('1','Each'),('2','Roll'),('3','Kilo'),('4','Meter');

-- Access: no user logins for now (experimental). The public (anon) key can read
-- everything and add/edit products, but cannot delete or change lookups.
alter table public.product_type enable row level security;
alter table public.product_subtype enable row level security;
alter table public.product_status enable row level security;
alter table public.product_group enable row level security;
alter table public.product_uom enable row level security;
alter table public.product enable row level security;

create policy "anon read" on public.product_type for select to anon using (true);
create policy "anon read" on public.product_subtype for select to anon using (true);
create policy "anon read" on public.product_status for select to anon using (true);
create policy "anon read" on public.product_group for select to anon using (true);
create policy "anon read" on public.product_uom for select to anon using (true);
create policy "anon read" on public.product for select to anon using (true);
create policy "anon insert" on public.product for insert to anon with check (true);
create policy "anon update" on public.product for update to anon using (true) with check (true);

revoke all on public.product_type, public.product_subtype, public.product_status, public.product_group, public.product_uom, public.product from anon, authenticated;
grant select on public.product_type, public.product_subtype, public.product_status, public.product_group, public.product_uom to anon;
grant select, insert, update on public.product to anon;
