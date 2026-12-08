-- Works orders (single level). A works order makes one item (MI, SA or FG, optionally a variant) and copies that
-- item's own BOM level: materials (with option swaps resolved) and process hours (batch items: hours per batch).
-- Materials are issued (ISS) and the finished qty is booked in (WOR) as ordinary stock movements that carry the
-- works order, so reversals undo them. Sub assemblies get their own works orders (parent_work_order_id).
create table work_order_status (code text primary key, name text not null, sort_order integer not null default 0, is_open boolean not null default true);
insert into work_order_status (code, name, sort_order, is_open) values
  ('PLAN', 'Planned', 10, true), ('REL', 'Released', 20, true), ('PROG', 'In progress', 30, true), ('DONE', 'Completed', 40, false), ('CANC', 'Cancelled', 50, false);
create sequence work_order_no_seq start 1001;
create table work_order (
  id integer generated always as identity primary key,
  wo_no text not null unique default ('WO' || nextval('work_order_no_seq')),
  product_id integer not null references product(id),
  variant_id integer references product_variant(id),
  qty numeric(14,4) not null check (qty > 0),
  qty_done numeric(14,4) not null default 0,
  status text not null default 'PLAN' references work_order_status(code),
  start_date date, due_date date,
  sales_order_line_id integer references sales_order_line(id) on delete set null,
  parent_work_order_id integer references work_order(id) on delete set null,
  notes text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index work_order_product on work_order (product_id);
create index work_order_sol on work_order (sales_order_line_id);
create index work_order_parent on work_order (parent_work_order_id);
create trigger work_order_set_updated_at before update on work_order for each row execute function set_updated_at();
create table work_order_material (
  id integer generated always as identity primary key,
  work_order_id integer not null references work_order(id) on delete cascade,
  line_no integer not null,
  product_id integer not null references product(id),
  swapped_from_product_id integer references product(id),
  qty_required numeric(14,4) not null check (qty_required >= 0),
  qty_issued numeric(14,4) not null default 0
);
create index work_order_material_wo on work_order_material (work_order_id, line_no);
comment on column work_order_material.qty_required is 'Total for the works order (BOM qty per unit x works order qty).';
comment on column work_order_material.swapped_from_product_id is 'The placeholder in the BOM that the chosen option replaced.';
create table work_order_operation (
  id integer generated always as identity primary key,
  work_order_id integer not null references work_order(id) on delete cascade,
  line_no integer not null,
  process_id smallint not null references process(id),
  hours_planned numeric(14,4) not null check (hours_planned >= 0),
  hours_actual numeric(14,4) not null default 0 check (hours_actual >= 0)
);
create index work_order_operation_wo on work_order_operation (work_order_id, line_no);
comment on column work_order_operation.hours_planned is 'BOM hours x works order qty; on batch items (MI with batch qty) BOM hours are per batch, so divided by the batch qty.';

alter table stock_movement add column work_order_id integer references work_order(id);
alter table stock_movement add column work_order_material_id integer references work_order_material(id);
create index stock_movement_wo on stock_movement (work_order_id);

-- Option values that drive swaps: the works order's own variant, else the nearest parent works order's variant.
create function work_order_option_values(p_wo integer) returns integer[]
language sql stable set search_path = '' as $$
  with recursive up as (
    select id, parent_work_order_id, variant_id, 0 as d from work_order where id = p_wo
    union all select w.id, w.parent_work_order_id, w.variant_id, up.d + 1 from work_order w join up on w.id = up.parent_work_order_id where up.d < 10
  )
  select coalesce(array_agg(o.option_value_id), '{}') from product_variant_option o
  where o.variant_id = (select variant_id from up where variant_id is not null order by d limit 1)
$$;

-- Raise a works order and copy the item's own BOM level.
create function create_work_order(p_product_id integer, p_qty numeric, p_variant_id integer default null, p_due_date date default null,
  p_sales_order_line_id integer default null, p_parent_work_order_id integer default null, p_notes text default null) returns integer
language plpgsql security definer set search_path = '' as $$
declare wid integer; p record; bq numeric; vals integer[];
begin
  select pr.id, pr.sku, pr.batch_qty, t.code as type_code into p from product pr join product_type t on t.id = pr.product_type_id where pr.id = p_product_id;
  if not found then raise exception 'Item not found' using errcode = 'check_violation'; end if;
  if p.type_code not in ('MI', 'SA', 'FG') then raise exception '% is not a made item (MI, SA or FG)', p.sku using errcode = 'check_violation'; end if;
  if not exists (select 1 from bom_line where parent_product_id = p_product_id) then raise exception '% has no BOM', p.sku using errcode = 'check_violation'; end if;
  if coalesce(p_qty, 0) <= 0 then raise exception 'Qty must be more than zero' using errcode = 'check_violation'; end if;
  if p_variant_id is not null and not exists (select 1 from product_variant where id = p_variant_id and product_id = p_product_id) then
    raise exception 'That variant belongs to another item' using errcode = 'check_violation'; end if;
  if p_variant_id is null and p_parent_work_order_id is null and exists (select 1 from product_option_group where product_id = p_product_id and required) then
    raise exception '% has options: choose them first', p.sku using errcode = 'check_violation'; end if;
  insert into work_order (product_id, variant_id, qty, due_date, sales_order_line_id, parent_work_order_id, notes)
    values (p_product_id, p_variant_id, p_qty, p_due_date, p_sales_order_line_id, p_parent_work_order_id, nullif(btrim(p_notes), '')) returning id into wid;
  vals := work_order_option_values(wid);
  bq := case when p.type_code = 'MI' and coalesce(p.batch_qty, 0) > 0 then p.batch_qty else 1 end;
  insert into work_order_material (work_order_id, line_no, product_id, swapped_from_product_id, qty_required)
    select wid, row_number() over (order by b.sort_order, b.id), coalesce(s.product_id, b.component_product_id), case when s.product_id is not null then b.component_product_id end, round(b.qty * p_qty, 4)
    from bom_line b
    left join lateral (select os.product_id from option_swap os where os.placeholder_product_id = b.component_product_id and os.option_value_id = any(vals) limit 1) s on true
    where b.parent_product_id = p_product_id and b.component_product_id is not null;
  insert into work_order_operation (work_order_id, line_no, process_id, hours_planned)
    select wid, row_number() over (order by b.sort_order, b.id), b.process_id, round(b.qty * p_qty / bq, 4)
    from bom_line b where b.parent_product_id = p_product_id and b.process_id is not null;
  return wid;
end $$;

-- A works order can be deleted only while nothing has been issued or booked against it.
create function check_work_order_delete() returns trigger language plpgsql set search_path = '' as $$
begin
  if exists (select 1 from stock_movement where work_order_id = old.id) then
    raise exception 'Works order % has stock movements: cancel it instead', old.wo_no using errcode = 'check_violation';
  end if;
  return old;
end $$;
create trigger work_order_check_delete before delete on work_order for each row execute function check_work_order_delete();

-- Movements against a works order keep its issued and done quantities and its status up to date.
create function stock_movement_work_order() returns trigger language plpgsql security definer set search_path = '' as $$
declare sgn numeric; w record;
begin
  if new.work_order_id is null then return null; end if;
  sgn := case when new.reverses_id is null then 1 else -1 end;
  if new.work_order_material_id is not null then
    update work_order_material set qty_issued = qty_issued + sgn * new.qty where id = new.work_order_material_id;
  elsif new.product_id = (select product_id from work_order where id = new.work_order_id) then
    update work_order set qty_done = qty_done + sgn * new.qty where id = new.work_order_id;
  end if;
  select * into w from work_order where id = new.work_order_id;
  if w.status <> 'CANC' then
    update work_order set status = case when w.qty_done >= w.qty then 'DONE' when w.status in ('PLAN', 'REL') and sgn > 0 then 'PROG' when w.status = 'DONE' then 'PROG' else w.status end,
      start_date = coalesce(w.start_date, current_date) where id = w.id;
  end if;
  return null;
end $$;
create trigger stock_movement_work_order after insert on stock_movement for each row execute function stock_movement_work_order();

-- Runs before stock_movement_check (name order) so the works order variant and reference are filled first.
-- Checks: a works order movement must match its works order; reversals keep the works order links.
create function check_stock_movement_wo() returns trigger language plpgsql set search_path = '' as $$
declare o record; m record; w record;
begin
  if new.reverses_id is not null then
    select work_order_id, work_order_material_id into o from stock_movement where id = new.reverses_id;
    new.work_order_id := o.work_order_id; new.work_order_material_id := o.work_order_material_id; return new;
  end if;
  if new.work_order_material_id is not null then
    select * into m from work_order_material where id = new.work_order_material_id;
    if new.work_order_id is null then new.work_order_id := m.work_order_id; end if;
    if m.work_order_id <> new.work_order_id or m.product_id <> new.product_id then
      raise exception 'That material line belongs to another works order or item' using errcode = 'check_violation'; end if;
  end if;
  if new.work_order_id is not null then
    select * into w from work_order where id = new.work_order_id;
    if w.status = 'CANC' then raise exception 'Works order % is cancelled', w.wo_no using errcode = 'check_violation'; end if;
    if new.work_order_material_id is null and new.product_id = w.product_id and new.variant_id is distinct from w.variant_id then
      new.variant_id := w.variant_id; end if;
    if nullif(btrim(new.reference), '') is null then new.reference := w.wo_no; end if;
  end if;
  return new;
end $$;
create trigger stock_movement_a_check_wo before insert on stock_movement for each row execute function check_stock_movement_wo();

alter table work_order_status enable row level security;
alter table work_order enable row level security;
alter table work_order_material enable row level security;
alter table work_order_operation enable row level security;
create policy "anon read" on work_order_status for select to anon using (true);
create policy "anon read" on work_order for select to anon using (true);
create policy "anon update" on work_order for update to anon using (true) with check (true);
create policy "anon remove" on work_order for delete to anon using (true);
create policy "anon read" on work_order_material for select to anon using (true);
create policy "anon read" on work_order_operation for select to anon using (true);
create policy "anon update" on work_order_operation for update to anon using (true) with check (true);
grant select on work_order_status to anon;
grant select, update, delete on work_order to anon;
grant select on work_order_material to anon;
grant select, update on work_order_operation to anon;
grant execute on function create_work_order(integer, numeric, integer, date, integer, integer, text) to anon;
grant execute on function work_order_option_values(integer) to anon;
