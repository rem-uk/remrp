-- Subtype replaced by product.tracked (Y/N).
alter table public.product add column if not exists tracked boolean not null default true;
alter table public.product drop column product_subtype_id;
drop table public.product_subtype;
