-- Mirror of live migration remrp_issue_default_main (2026-12-10): issues (ISS) default from MAIN.
update remrp.movement_type set default_location_id = (select id from remrp.location where code = 'MAIN') where code = 'ISS';
