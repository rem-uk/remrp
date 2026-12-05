-- Serial numbers: a per-item Y/N (field_rule allows it on every type; hide it per type there if needed).
alter table public.product add column serialised boolean not null default false;
insert into public.field_rule (table_name, type_code, field_name, mode, label)
select 'product', code, 'serialised', 'optional', 'Serial numbers' from public.product_type
on conflict do nothing;

-- The stock ledger. Rows are only ever added; a mistake is corrected with a reversing movement.
create table public.stock_movement (
  id bigint generated always as identity primary key,
  moved_at timestamptz not null default now(),
  movement_type_id integer not null references public.movement_type(id),
  product_id integer not null references public.product(id),
  qty numeric(14,4) not null check (qty > 0),
  from_location_id integer references public.location(id),
  to_location_id integer references public.location(id),
  unit_cost numeric(12,4) check (unit_cost >= 0),   -- standard cost at the time of the movement
  serial_no text,
  reference text,
  notes text,
  entered_by text,
  reverses_id bigint references public.stock_movement(id),
  created_at timestamptz not null default now()
);
create index stock_movement_product on public.stock_movement (product_id, moved_at);
create unique index stock_movement_one_reversal on public.stock_movement (reverses_id) where reverses_id is not null;
create index stock_movement_serial on public.stock_movement (product_id, serial_no) where serial_no is not null;

create or replace function public.check_stock_movement() returns trigger
language plpgsql set search_path = '' as $$
declare mt record; p record; o record;
begin
  if tg_op <> 'INSERT' then
    raise exception 'Stock movements cannot be changed or deleted. Post a reversing movement instead.' using errcode = 'check_violation';
  end if;
  -- A reversal copies the original and swaps its locations, so it cancels it exactly.
  if new.reverses_id is not null then
    select * into o from public.stock_movement where id = new.reverses_id;
    if not found then raise exception 'Movement % not found', new.reverses_id using errcode = 'check_violation'; end if;
    if o.reverses_id is not null then raise exception 'Movement % is itself a reversal', o.id using errcode = 'check_violation'; end if;
    if exists (select 1 from public.stock_movement where reverses_id = o.id) then raise exception 'Movement % has already been reversed', o.id using errcode = 'check_violation'; end if;
    new.movement_type_id := o.movement_type_id; new.product_id := o.product_id; new.qty := o.qty; new.unit_cost := o.unit_cost; new.serial_no := o.serial_no;
    new.from_location_id := o.to_location_id; new.to_location_id := o.from_location_id;
    new.reference := coalesce(nullif(btrim(new.reference), ''), 'Reversal of #' || o.id);
    return new;
  end if;
  select * into mt from public.movement_type where id = new.movement_type_id;
  select id, sku, tracked, serialised, cost_price into p from public.product where id = new.product_id;
  if not p.tracked then raise exception '% is not a tracked item, so it has no stock movements', p.sku using errcode = 'check_violation'; end if;
  if mt.effect = 'in' then
    if new.to_location_id is null then raise exception '% needs a location to receive into', mt.name using errcode = 'check_violation'; end if;
    new.from_location_id := null;
  elsif mt.effect = 'out' then
    if new.from_location_id is null then raise exception '% needs a location to take stock from', mt.name using errcode = 'check_violation'; end if;
    new.to_location_id := null;
  else
    if new.from_location_id is null or new.to_location_id is null or new.from_location_id = new.to_location_id then
      raise exception 'A transfer needs two different locations' using errcode = 'check_violation';
    end if;
  end if;
  if mt.reference_required and nullif(btrim(new.reference), '') is null then
    raise exception '% needs a %', mt.name, lower(coalesce(mt.reference_label, 'reference')) using errcode = 'check_violation';
  end if;
  new.serial_no := nullif(btrim(new.serial_no), '');
  if p.serialised then
    if new.serial_no is null then raise exception '% is serialised: enter a serial number', p.sku using errcode = 'check_violation'; end if;
    if new.qty <> 1 then raise exception 'A serialised item moves one at a time (qty 1)' using errcode = 'check_violation'; end if;
  else
    new.serial_no := null;
  end if;
  if new.unit_cost is null then new.unit_cost := p.cost_price; end if;
  return new;
end $$;
create trigger stock_movement_check before insert or update or delete on public.stock_movement
for each row execute function public.check_stock_movement();

-- Stock on hand by item and location, worked out from the ledger. Negative stock is allowed.
create view public.stock_on_hand with (security_invoker = true) as
select product_id, location_id, sum(qty) as qty
from (
  select product_id, to_location_id as location_id, qty from public.stock_movement where to_location_id is not null
  union all
  select product_id, from_location_id, -qty from public.stock_movement where from_location_id is not null
) m
group by product_id, location_id
having sum(qty) <> 0;

alter table public.stock_movement enable row level security;
create policy "anon read" on public.stock_movement for select to anon using (true);
create policy "anon insert" on public.stock_movement for insert to anon with check (true);
grant select, insert on public.stock_movement to anon;
grant select on public.stock_on_hand to anon;
grant all on public.stock_movement to service_role;
grant select on public.stock_on_hand to service_role;
