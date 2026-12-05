-- BOM: a parent product is linked to component products and/or processes, each with a qty.
-- Which links are allowed is data (bom_rule), not code.
create table public.bom_rule (
  parent_type_code text not null,
  component_kind text not null,   -- a product type code (SA, MI, RM, ...) or 'PROCESS'
  primary key (parent_type_code, component_kind)
);
comment on table public.bom_rule is 'Allowed BOM links: which component kinds (product type codes or PROCESS) each parent product type may have.';
insert into public.bom_rule values ('FG','SA'),('FG','MI'),('FG','RM'),('FG','PROCESS');

create table public.bom_line (
  id integer generated always as identity primary key,
  parent_product_id integer not null references public.product(id),
  component_product_id integer references public.product(id),
  process_id smallint references public.process(id),
  qty numeric(12,4) not null check (qty > 0),
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((component_product_id is null) <> (process_id is null)),
  check (component_product_id is distinct from parent_product_id),
  unique (parent_product_id, component_product_id),
  unique (parent_product_id, process_id)
);
comment on table public.bom_line is 'BOM lines. Exactly one of component_product_id or process_id. qty = quantity of the component per parent (for a process: hours, assumed).';
create index on public.bom_line (parent_product_id);
create index on public.bom_line (component_product_id);
create index on public.bom_line (process_id);

create function public.check_bom_line() returns trigger
language plpgsql set search_path = '' as $$
declare p text; c text;
begin
  select code into p from public.product_type t join public.product x on x.product_type_id = t.id where x.id = new.parent_product_id;
  if new.process_id is not null then
    c := 'PROCESS';
  else
    select code into c from public.product_type t join public.product x on x.product_type_id = t.id where x.id = new.component_product_id;
  end if;
  if not exists (select 1 from public.bom_rule where parent_type_code = p and component_kind = c) then
    raise exception 'A % item cannot have % in its BOM', p, case c when 'PROCESS' then 'a process' else 'a ' || c || ' item' end
      using errcode = 'check_violation';
  end if;
  new.updated_at := now();
  return new;
end $$;
create trigger bom_line_check before insert or update on public.bom_line
  for each row execute function public.check_bom_line();

alter table public.bom_rule enable row level security;
alter table public.bom_line enable row level security;
create policy "anon read" on public.bom_rule for select to anon using (true);
create policy "anon read" on public.bom_line for select to anon using (true);
create policy "anon insert" on public.bom_line for insert to anon with check (true);
create policy "anon update" on public.bom_line for update to anon using (true) with check (true);
create policy "anon delete" on public.bom_line for delete to anon using (true);
grant select on public.bom_rule to anon;
grant select, insert, update, delete on public.bom_line to anon;
