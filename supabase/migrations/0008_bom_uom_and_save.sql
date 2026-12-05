-- BOM qty is a multiplier of the component's unit of measure, so processes get a UOM too (default Hour).
insert into public.product_uom (code, description) values ('5','Hour');
alter table public.process add column product_uom_id smallint references public.product_uom(id);
update public.process set product_uom_id = (select id from public.product_uom where description = 'Hour');
alter table public.process alter column product_uom_id set not null;
comment on column public.process.product_uom_id is 'Unit the BOM qty multiplies (normally Hour).';
comment on column public.bom_line.qty is 'Multiplier of the component''s unit of measure (product UOM, or process UOM such as Hour).';

-- Save a whole BOM in one transaction: the FG (new or existing), any new component products, and all lines.
-- p = {fg: {id?, sku, description, product_status_id, product_group_id, product_uom_id, tracked, notes},
--      lines: [{qty, component_product_id} | {qty, process_id} | {qty, new_product: {sku, description, product_type_id, ...}}]}
-- Lines replace the FG's existing lines. Runs as the caller, so all grants, policies and triggers apply.
create function public.save_bom(p jsonb) returns integer
language plpgsql security invoker set search_path = '' as $$
declare
  fg jsonb := p -> 'fg';
  fg_id integer;
  fg_type smallint;
  l jsonb;
  comp integer;
  n integer := 0;
begin
  select id into fg_type from public.product_type where code = 'FG';
  if nullif(fg ->> 'id', '') is null then
    insert into public.product (sku, description, product_type_id, product_status_id, product_group_id, product_uom_id, tracked, notes)
    values (fg ->> 'sku', fg ->> 'description', fg_type, (fg ->> 'product_status_id')::smallint, nullif(fg ->> 'product_group_id', '')::smallint,
            (fg ->> 'product_uom_id')::smallint, coalesce((fg ->> 'tracked')::boolean, true), nullif(fg ->> 'notes', ''))
    returning id into fg_id;
  else
    fg_id := (fg ->> 'id')::integer;
    update public.product set sku = fg ->> 'sku', description = fg ->> 'description', product_status_id = (fg ->> 'product_status_id')::smallint,
      product_group_id = nullif(fg ->> 'product_group_id', '')::smallint, product_uom_id = (fg ->> 'product_uom_id')::smallint,
      tracked = coalesce((fg ->> 'tracked')::boolean, true), notes = nullif(fg ->> 'notes', '')
    where id = fg_id and product_type_id = fg_type;
    if not found then raise exception 'Finished good % not found', fg_id using errcode = 'no_data_found'; end if;
  end if;

  delete from public.bom_line where parent_product_id = fg_id;

  for l in select value from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) loop
    n := n + 1;
    comp := null;
    if l ? 'new_product' then
      insert into public.product (sku, description, product_type_id, product_status_id, product_group_id, product_uom_id, tracked,
                                 cost_price, supplier_name, supplier_part_no, lead_time_days, batch_qty, notes)
      select r.sku, r.description, r.product_type_id, r.product_status_id, r.product_group_id, r.product_uom_id, coalesce(r.tracked, true),
             r.cost_price, r.supplier_name, r.supplier_part_no, r.lead_time_days, r.batch_qty, r.notes
      from jsonb_populate_record(null::public.product, l -> 'new_product') r
      returning id into comp;
    elsif nullif(l ->> 'component_product_id', '') is not null then
      comp := (l ->> 'component_product_id')::integer;
    end if;
    insert into public.bom_line (parent_product_id, component_product_id, process_id, qty, sort_order)
    values (fg_id, comp, nullif(l ->> 'process_id', '')::smallint, (l ->> 'qty')::numeric, n);
  end loop;
  return fg_id;
end $$;
revoke all on function public.save_bom(jsonb) from public;
grant execute on function public.save_bom(jsonb) to anon;
