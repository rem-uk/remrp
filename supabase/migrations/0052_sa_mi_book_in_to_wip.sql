-- Mirror of live migration remrp_sa_mi_book_in_to_wip (2026-12-09): SA and MI works order completions book in to WIP.
update remrp.product_type set default_location_id = (select id from remrp.location where code = 'WIP') where code in ('SA', 'MI');
