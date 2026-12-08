-- Standard nested BOM structure: a rule can cap how many lines of a kind a BOM may hold (null = no limit).
-- SA and MI BOMs hold exactly one process: the next process is another SA or MI.
alter table bom_rule add column max_count smallint check (max_count > 0);
comment on column bom_rule.max_count is 'Most lines of this kind one BOM of this parent type may hold. Null = no limit.';
update bom_rule set max_count = 1 where parent_type_code in ('SA', 'MI') and component_kind = 'PROCESS';
create function check_bom_line_count() returns trigger language plpgsql set search_path = '' as $$
declare k text; mx smallint; pt text;
begin
  select t.code into pt from remrp.product p join remrp.product_type t on t.id = p.product_type_id where p.id = new.parent_product_id;
  k := case when new.process_id is not null then 'PROCESS' else (select t.code from remrp.product p join remrp.product_type t on t.id = p.product_type_id where p.id = new.component_product_id) end;
  select max_count into mx from remrp.bom_rule where parent_type_code = pt and component_kind = k;
  if mx is not null and (select count(*) from remrp.bom_line b left join remrp.product c on c.id = b.component_product_id left join remrp.product_type ct on ct.id = c.product_type_id
      where b.parent_product_id = new.parent_product_id and b.id <> new.id and case when b.process_id is not null then 'PROCESS' else ct.code end = k) >= mx then
    raise exception 'A % BOM can hold only % % line(s)', pt, mx, case when k = 'PROCESS' then 'process' else k end using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger bom_line_count after insert or update on bom_line for each row execute function check_bom_line_count();
