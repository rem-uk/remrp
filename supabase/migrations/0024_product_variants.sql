-- Variants: an FG plus one chosen value per option group (e.g. 900100-BLK). Created on first use by get_variant().
-- Stock movements, stock on hand and sales order lines carry the variant so stock is recorded by colour.
create table public.product_variant (
  id integer generated always as identity primary key,
  product_id integer not null references public.product(id),
  code text not null unique,
  description text not null,
  option_key text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint product_variant_key unique (product_id, option_key)
);
comment on column public.product_variant.option_key is 'Sorted option_value ids, comma separated: identifies the combination.';
create table public.product_variant_option (
  variant_id integer not null references public.product_variant(id) on delete cascade,
  option_group_id integer not null,
  option_value_id integer not null,
  primary key (variant_id, option_group_id),
  constraint product_variant_option_value_fk foreign key (option_value_id, option_group_id) references public.option_value(id, option_group_id)
);
alter table public.stock_movement add column variant_id integer references public.product_variant(id);
alter table public.sales_order_line add column variant_id integer references public.product_variant(id);
create index stock_movement_variant on public.stock_movement (variant_id);
create index sales_order_line_variant on public.sales_order_line (variant_id);

-- Find or create the variant for a product and a set of option values. Returns null when no values are given and none are required.
create function public.get_variant(p_product_id integer, p_value_ids integer[]) returns integer
language plpgsql security definer set search_path = '' as $$
declare k text; vid integer; psku text; pdesc text; vcode text; vname text; ids integer[];
begin
  ids := array(select distinct x from unnest(coalesce(p_value_ids, '{}')) x where x is not null order by x);
  if exists (select 1 from unnest(ids) x(id) left join public.option_value v on v.id = x.id
             left join public.product_option_group g on g.option_group_id = v.option_group_id and g.product_id = p_product_id where g.id is null) then
    raise exception 'That option is not offered on this product' using errcode = 'check_violation';
  end if;
  if (select count(distinct option_group_id) from public.option_value where id = any(ids)) <> cardinality(ids) then
    raise exception 'Choose one value per option group' using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.product_option_group g where g.product_id = p_product_id and g.required
             and not exists (select 1 from public.option_value v where v.id = any(ids) and v.option_group_id = g.option_group_id)) then
    raise exception 'Choose a value for every required option' using errcode = 'check_violation';
  end if;
  if cardinality(ids) = 0 then return null; end if;
  k := array_to_string(ids, ',');
  select id into vid from public.product_variant where product_id = p_product_id and option_key = k;
  if vid is not null then return vid; end if;
  select sku, description into psku, pdesc from public.product where id = p_product_id;
  select string_agg(v.code, '-' order by g.sort_order, g.id), string_agg(v.name, ', ' order by g.sort_order, g.id) into vcode, vname
    from public.option_value v join public.product_option_group g on g.option_group_id = v.option_group_id and g.product_id = p_product_id where v.id = any(ids);
  insert into public.product_variant (product_id, code, description, option_key) values (p_product_id, psku || '-' || vcode, pdesc || ' · ' || vname, k)
    on conflict (product_id, option_key) do nothing returning id into vid;
  if vid is null then select id into vid from public.product_variant where product_id = p_product_id and option_key = k; return vid; end if;
  insert into public.product_variant_option (variant_id, option_group_id, option_value_id) select vid, v.option_group_id, v.id from public.option_value v where v.id = any(ids);
  return vid;
end $$;

-- Movements: a reversal copies the variant; a product with required options needs a variant; the variant must belong to the product.
create or replace function public.check_stock_movement() returns trigger language plpgsql set search_path = '' as $function$
declare mt record; p record; o record;
begin
  if tg_op <> 'INSERT' then
    raise exception 'Stock movements cannot be changed. Post a reversing movement instead.' using errcode = 'check_violation';
  end if;
  if new.reverses_id is not null then
    select * into o from public.stock_movement where id = new.reverses_id;
    if not found then raise exception 'Movement % not found', new.reverses_id using errcode = 'check_violation'; end if;
    if o.reverses_id is not null then raise exception 'Movement % is itself a reversal', o.id using errcode = 'check_violation'; end if;
    if exists (select 1 from public.stock_movement where reverses_id = o.id) then raise exception 'Movement % has already been reversed', o.id using errcode = 'check_violation'; end if;
    new.movement_type_id := o.movement_type_id; new.product_id := o.product_id; new.qty := o.qty; new.unit_cost := o.unit_cost; new.serial_no := o.serial_no; new.variant_id := o.variant_id;
    new.from_location_id := o.to_location_id; new.to_location_id := o.from_location_id;
    new.reference := coalesce(nullif(btrim(new.reference), ''), 'Reversal of #' || o.id);
    return new;
  end if;
  select * into mt from public.movement_type where id = new.movement_type_id;
  select id, sku, tracked, serialised, cost_price into p from public.product where id = new.product_id;
  if not p.tracked then raise exception '% is not a tracked item, so it has no stock movements', p.sku using errcode = 'check_violation'; end if;
  if new.variant_id is not null and not exists (select 1 from public.product_variant where id = new.variant_id and product_id = new.product_id) then
    raise exception 'That variant belongs to another item' using errcode = 'check_violation';
  end if;
  if new.variant_id is null and exists (select 1 from public.product_option_group where product_id = new.product_id and required) then
    raise exception '% has options: choose them so the stock is recorded by variant', p.sku using errcode = 'check_violation';
  end if;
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
end $function$;

create or replace view public.stock_on_hand with (security_invoker = true) as
  select product_id, location_id, sum(qty) as qty, variant_id
  from (select product_id, to_location_id as location_id, qty, variant_id from public.stock_movement where to_location_id is not null
        union all
        select product_id, from_location_id, -qty, variant_id from public.stock_movement where from_location_id is not null) m
  group by product_id, location_id, variant_id
  having sum(qty) <> 0;

alter table public.product_variant enable row level security;
alter table public.product_variant_option enable row level security;
create policy "anon read" on public.product_variant for select to anon using (true);
create policy "anon read" on public.product_variant_option for select to anon using (true);
grant select on public.product_variant, public.product_variant_option to anon;
revoke execute on function public.get_variant(integer, integer[]) from public;
grant execute on function public.get_variant(integer, integer[]) to anon;
