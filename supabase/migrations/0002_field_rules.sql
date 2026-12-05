-- Field rules: which fields each record type uses, held as data.
-- A field listed for a table is "governed": for each type it is required, optional or hidden.
-- A governed field with no row for a type is hidden for that type. Fields never listed are always shown.
create table public.field_rule (
  id integer generated always as identity primary key,
  table_name text not null,
  type_code text not null,
  field_name text not null,
  mode text not null check (mode in ('required','optional','hidden')),
  label text,
  unique (table_name, type_code, field_name)
);
comment on table public.field_rule is 'Per-type field rules used by input screens and enforced by triggers. Missing row for a governed field = hidden.';

-- Apply the rules to a row (as jsonb): hidden fields are cleared, required fields must have a value.
create function public.apply_field_rules(p_table text, p_type_code text, p_row jsonb) returns jsonb
language plpgsql stable set search_path = '' as $$
declare
  r jsonb := p_row;
  f record;
  v jsonb;
begin
  for f in
    select g.field_name, coalesce(x.mode, 'hidden') as mode, coalesce(x.label, g.field_name) as label
    from (select distinct field_name from public.field_rule where table_name = p_table) g
    left join public.field_rule x on x.table_name = p_table and x.field_name = g.field_name and x.type_code = p_type_code
  loop
    if not (r ? f.field_name) then continue; end if;
    v := r -> f.field_name;
    if f.mode = 'hidden' then
      r := jsonb_set(r, array[f.field_name], 'null'::jsonb);
    elsif f.mode = 'required' and (v is null or v = 'null'::jsonb or btrim(v #>> '{}') = '') then
      raise exception '% is required for type %', f.label, p_type_code using errcode = 'check_violation';
    end if;
  end loop;
  return r;
end $$;

-- product: the existing trigger function now reads the rules table.
create or replace function public.check_product_prices() returns trigger
language plpgsql set search_path = '' as $$
declare t text;
begin
  select code into t from public.product_type where id = new.product_type_id;
  new := jsonb_populate_record(new, public.apply_field_rules('product', t, to_jsonb(new)));
  return new;
end $$;
comment on function public.check_product_prices() is 'Applies public.field_rule rules for table product (by product type code).';

insert into public.field_rule (table_name, type_code, field_name, mode, label) values
  ('product','RM','cost_price','required','Cost price'),
  ('product','MI','cost_price','hidden','Cost price'),
  ('product','FG','cost_price','hidden','Cost price'),
  ('product','SA','cost_price','hidden','Cost price'),
  ('product','RM','supplier_name','optional','Supplier'),
  ('product','RM','supplier_part_no','optional','Supplier part no.'),
  ('product','RM','lead_time_days','optional','Lead time (days)');

alter table public.field_rule enable row level security;
create policy "anon read" on public.field_rule for select to anon using (true);
grant select on public.field_rule to anon;
