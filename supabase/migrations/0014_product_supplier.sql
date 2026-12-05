-- Several suppliers per product, each with its own cost price, part no. and lead time; one is the default.
-- product.supplier_id / supplier_name / supplier_part_no / lead_time_days / cost_price now mirror the default row,
-- so lists, costs and the BOM screens keep working unchanged.
create table public.product_supplier (
  id integer generated always as identity primary key,
  product_id integer not null references public.product(id) on delete cascade,
  supplier_id integer not null references public.supplier(id),
  cost_price numeric(12,4) not null check (cost_price >= 0),
  supplier_part_no text,
  lead_time_days integer check (lead_time_days >= 0),
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (product_id, supplier_id)
);
create unique index product_supplier_one_default on public.product_supplier (product_id) where is_default;
create index product_supplier_supplier on public.product_supplier (supplier_id);
create trigger product_supplier_set_updated_at before update on public.product_supplier for each row execute function public.set_updated_at();

-- Only types whose rules allow a supplier (RM today) may have supplier rows.
create or replace function public.check_product_supplier() returns trigger
language plpgsql set search_path = '' as $$
declare t text;
begin
  select pt.code into t from public.product p join public.product_type pt on pt.id = p.product_type_id where p.id = new.product_id;
  if not exists (select 1 from public.field_rule where table_name = 'product' and field_name = 'supplier_id' and type_code = t and mode <> 'hidden') then
    raise exception 'A % item cannot have suppliers', t using errcode = 'check_violation';
  end if;
  if new.is_default then  -- making this one the default clears the old default first
    update public.product_supplier set is_default = false where product_id = new.product_id and is_default and id is distinct from new.id;
  end if;
  return new;
end $$;
create trigger product_supplier_check before insert or update on public.product_supplier
for each row execute function public.check_product_supplier();

-- After any change: make sure a product with suppliers has exactly one default, then copy it onto the product.
create or replace function public.product_supplier_after() returns trigger
language plpgsql set search_path = '' as $$
declare pid integer; d record;
begin
  if pg_trigger_depth() > 1 then return null; end if;  -- nested changes made by these triggers themselves
  for pid in select distinct x from unnest(array[case when tg_op <> 'INSERT' then old.product_id end, case when tg_op <> 'DELETE' then new.product_id end]) x where x is not null loop
    if not exists (select 1 from public.product_supplier where product_id = pid and is_default) then
      update public.product_supplier set is_default = true
      where id = (select id from public.product_supplier where product_id = pid order by id limit 1);
    end if;
    select supplier_id, supplier_part_no, lead_time_days, cost_price into d from public.product_supplier where product_id = pid and is_default;
    if not found then  -- no suppliers left: clear the supplier fields, keep the last cost price
      update public.product set supplier_id = null, supplier_name = null, supplier_part_no = null, lead_time_days = null where id = pid and supplier_id is not null;
    else
      update public.product set supplier_id = d.supplier_id, supplier_name = null, supplier_part_no = d.supplier_part_no, lead_time_days = d.lead_time_days, cost_price = d.cost_price
      where id = pid and (supplier_id, supplier_part_no, lead_time_days, cost_price) is distinct from (d.supplier_id, d.supplier_part_no, d.lead_time_days, d.cost_price);
    end if;
  end loop;
  return null;
end $$;
create trigger product_supplier_after after insert or update or delete on public.product_supplier
for each row execute function public.product_supplier_after();

-- When a product is saved with a supplier directly (BOM new-item form, older screens), record it as that product's default supplier.
create or replace function public.product_to_supplier_row() returns trigger
language plpgsql set search_path = '' as $$
begin
  if pg_trigger_depth() > 1 or new.supplier_id is null then return null; end if;
  if tg_op = 'UPDATE' and (new.supplier_id, new.supplier_part_no, new.lead_time_days, new.cost_price) is not distinct from (old.supplier_id, old.supplier_part_no, old.lead_time_days, old.cost_price) then return null; end if;
  update public.product_supplier set cost_price = coalesce(new.cost_price, 0), supplier_part_no = new.supplier_part_no, lead_time_days = new.lead_time_days, is_default = true
  where product_id = new.id and supplier_id = new.supplier_id;
  if not found then
    insert into public.product_supplier (product_id, supplier_id, cost_price, supplier_part_no, lead_time_days, is_default)
    values (new.id, new.supplier_id, coalesce(new.cost_price, 0), new.supplier_part_no, new.lead_time_days, true);
  end if;
  return null;
end $$;
create trigger product_to_supplier_row after insert or update on public.product
for each row execute function public.product_to_supplier_row();

-- Carry today's single supplier across as each product's default.
insert into public.product_supplier (product_id, supplier_id, cost_price, supplier_part_no, lead_time_days, is_default)
select id, supplier_id, coalesce(cost_price, 0), supplier_part_no, lead_time_days, true from public.product where supplier_id is not null;

alter table public.product_supplier enable row level security;
create policy "anon read" on public.product_supplier for select to anon using (true);
create policy "anon insert" on public.product_supplier for insert to anon with check (true);
create policy "anon update" on public.product_supplier for update to anon using (true) with check (true);
create policy "anon delete" on public.product_supplier for delete to anon using (true);
grant select, insert, update, delete on public.product_supplier to anon;
grant all on public.product_supplier to service_role;
