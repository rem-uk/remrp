-- remrp: merge Sub Assembly (SA) into one "Made Item" type (code MI).
-- SA and MI behaved the same apart from batch qty (MI only, still optional) and an MI BOM not holding an SA.
-- SA items move to MI and get new 7xxxxx codes (codes must match their type's prefix); ids, BOMs, stock,
-- works orders and order lines all point at ids, so nothing else changes. Run once in the rem-apps SQL editor.
begin;

-- 1. Re-type SA items, renumbering 800xxx to the next free 7xxxxx codes (in old code order).
with nxt as (select coalesce(max(substr(sku, 2)::int), 0) n from remrp.product where sku ~ '^7[0-9]{5}$'),
sa as (select p.id, row_number() over (order by p.sku) rn from remrp.product p join remrp.product_type t on t.id = p.product_type_id where t.code = 'SA')
update remrp.product p set product_type_id = (select id from remrp.product_type where code = 'MI'),
       sku = '7' || lpad((nxt.n + sa.rn)::text, 5, '0')
from sa, nxt where p.id = sa.id;

-- 2. Rules: drop the SA rows (MI already allows RM, MI, OPT and one process per BOM).
delete from remrp.bom_rule where parent_type_code = 'SA' or component_kind = 'SA';
delete from remrp.field_rule where type_code = 'SA';

-- 3. One type left.
delete from remrp.product_type where code = 'SA';
update remrp.product_type set label = 'Made Item' where code = 'MI';

-- Functions that list ('MI','SA') keep working unchanged; SA simply never matches now.

commit;

-- Check: should list no SA anywhere.
select t.code, count(*) from remrp.product p join remrp.product_type t on t.id = p.product_type_id group by 1 order by 1;
