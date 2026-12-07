-- Product options (e.g. upholstery colour). One FG + one base BOM; options picked on the sales order line.
-- A colour swaps a placeholder item in the BOM for a real item at the same qty, and may carry a surcharge.
alter table public.product add column is_placeholder boolean;
comment on column public.product.is_placeholder is 'RM that stands in a BOM for an option-dependent item (e.g. Vinyl (colour)). Not stocked or purchased. RM only, governed by field_rule.';
insert into public.field_rule (table_name, type_code, field_name, mode, label) values ('product','RM','is_placeholder','optional','Placeholder');

create table public.option_group (
  id integer generated always as identity primary key,
  code text not null unique constraint option_group_code_check check (code ~ '^[A-Z0-9+_-]+$'),
  name text not null,
  sort_order integer not null default 0,
  active boolean not null default true
);
create table public.option_value (
  id integer generated always as identity primary key,
  option_group_id integer not null references public.option_group(id) on delete cascade,
  code text not null constraint option_value_code_check check (code ~ '^[A-Z0-9+_-]+$'),
  name text not null,
  surcharge numeric(12,2) not null default 0 check (surcharge >= 0),
  sort_order integer not null default 0,
  active boolean not null default true,
  constraint option_value_code_key unique (option_group_id, code),
  constraint option_value_id_group_key unique (id, option_group_id)
);
-- Choosing the value swaps the placeholder item in the BOM for the real item, same qty.
create table public.option_swap (
  id integer generated always as identity primary key,
  option_value_id integer not null references public.option_value(id) on delete cascade,
  placeholder_product_id integer not null references public.product(id),
  product_id integer not null references public.product(id),
  constraint option_swap_key unique (option_value_id, placeholder_product_id),
  check (placeholder_product_id <> product_id)
);
-- Which option groups a made-to-order FG offers.
create table public.product_option_group (
  id integer generated always as identity primary key,
  product_id integer not null references public.product(id) on delete cascade,
  option_group_id integer not null references public.option_group(id),
  required boolean not null default true,
  sort_order integer not null default 0,
  constraint product_option_group_key unique (product_id, option_group_id)
);
-- The value picked for each group on a sales order line; surcharge copied at order time.
create table public.sales_order_line_option (
  id integer generated always as identity primary key,
  sales_order_line_id integer not null references public.sales_order_line(id) on delete cascade,
  option_group_id integer not null,
  option_value_id integer not null,
  surcharge numeric(12,2) not null default 0 check (surcharge >= 0),
  constraint sales_order_line_option_key unique (sales_order_line_id, option_group_id),
  constraint sales_order_line_option_value_fk foreign key (option_value_id, option_group_id) references public.option_value(id, option_group_id)
);
create index option_swap_placeholder on public.option_swap (placeholder_product_id);
create index product_option_group_group on public.product_option_group (option_group_id);
create index sales_order_line_option_value on public.sales_order_line_option (option_value_id);

create function public.check_option_rows() returns trigger language plpgsql set search_path = '' as $$
declare t text; m boolean; ph boolean;
begin
  if tg_table_name = 'product_option_group' then
    select pt.code, p.make_to_order into t, m from public.product p join public.product_type pt on pt.id = p.product_type_id where p.id = new.product_id;
    if t is distinct from 'FG' or m is not true then
      raise exception 'Options are only for finished goods that are made to order' using errcode = 'check_violation';
    end if;
  elsif tg_table_name = 'option_swap' then
    select is_placeholder into ph from public.product where id = new.placeholder_product_id;
    if ph is not true then raise exception 'The swapped item must be a placeholder' using errcode = 'check_violation'; end if;
    select is_placeholder into ph from public.product where id = new.product_id;
    if ph is true then raise exception 'The replacement item cannot be a placeholder' using errcode = 'check_violation'; end if;
  end if;
  return new;
end $$;
create trigger product_option_group_check before insert or update on public.product_option_group for each row execute function public.check_option_rows();
create trigger option_swap_check before insert or update on public.option_swap for each row execute function public.check_option_rows();

alter table public.option_group enable row level security;
alter table public.option_value enable row level security;
alter table public.option_swap enable row level security;
alter table public.product_option_group enable row level security;
alter table public.sales_order_line_option enable row level security;
create policy "anon all" on public.option_group for all to anon using (true) with check (true);
create policy "anon all" on public.option_value for all to anon using (true) with check (true);
create policy "anon all" on public.option_swap for all to anon using (true) with check (true);
create policy "anon all" on public.product_option_group for all to anon using (true) with check (true);
create policy "anon all" on public.sales_order_line_option for all to anon using (true) with check (true);
grant select, insert, update, delete on public.option_group, public.option_value, public.option_swap, public.product_option_group, public.sales_order_line_option to anon;
