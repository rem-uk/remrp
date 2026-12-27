# remrp

Knowledge, system design and early experiments for a replacement ERP for a salon-furniture manufacturer (manufacturing, material requisitions, delivery scheduling, Xero integration).

## Stock items page (experimental)

`docs/` is a single-page stock item input screen, served by GitHub Pages. It talks straight to a Supabase project through its REST API after the user signs in with an emailed link. Only emails in `rem_forecast.app_user` (the access list shared with the sales forecast app) can read or change anything; the database enforces this.

- `docs/index.html`: the page
- `docs/config.js`: Supabase URL, public key and schema
- `supabase/migrations/0001_product_tables.sql`, `0002_field_rules.sql` … `0008_bom_uom_and_save.sql`: tables, rules and access for a fresh Supabase project (for later)

The page uses the `remrp` schema in the rem-apps Supabase project (organisation rem). That schema must be listed under Exposed schemas in the project's Data API settings.

### Field rules

Which fields each type uses is held as data in the `field_rule` table, not in code. Each row is `table_name`, `type_code`, `field_name`, `mode` (`required`, `optional` or `hidden`) and a `label`. A field named in the rules for a table is governed: a type with no row for it gets it hidden. Fields never named are always shown. The input screen reads this table to show, hide and require fields, and a database trigger (`apply_field_rules`) enforces the same rules on every save. To change a rule, edit the rows in Supabase: no code change is needed. To govern another field on the screen, its input needs a `data-field` attribute naming the column.

### Rules the database enforces

- Every item has Tracked (Y/N), default Y. (Subtype was removed.)
- RM: cost price is required; lead time is optional. Other types have neither.
- MI: batch qty (optional). Other types do not have it.
- FG and MI (made item): cost price is always empty. Sub assemblies (SA) were merged into MI in migration 0063.
- Supplier and supplier part no. are only for RM.
- The input screen only shows the fields that apply to the chosen type.
- Nothing can be read or changed without signing in as someone on the access list (`0062_sign_in.sql`).

### BOM

`bom_line` links a parent product to component products or processes, each with a `qty`. The qty multiplies the component's unit of measure: the product's UOM, or the process's UOM (normally Hour). Each line has exactly one of `component_product_id` or `process_id`, and a component can appear only once per parent. Which links are allowed is data in `bom_rule` (`parent_type_code`, `component_kind`, where the kind is a product type code or `PROCESS`). Today: FG can contain MI, RM, OPT and processes; MI can contain MI, RM, OPT and one process. FG cannot contain FG, and no other type has a BOM yet. A trigger enforces the rules on every save.

**Process flow (migration 0064).** Each process line has a `step_no` (unique within its item), and every line can name the step it feeds (`feeds_step`): a material or made item names the step that uses it, a process names the next step, and null means it makes the item itself. Steps can branch and join. Works orders copy the links (`work_order_operation.step_no/feeds_step`, `work_order_material.feeds_step`); `plan_work_order` starts a step once every step feeding it has finished plus its buffer, and `schedule_work_order` plans back the same way. The BOM editor builds the flow directly: + input, + step before, + next process, Give output a code (the step and everything upstream become a new made item), Fold in (the reverse), and drag to move a material or step to another step.

The **BOMs** tab lists finished goods with a BOM, each opening into a tree (nested if a component has its own BOM). **New BOM** creates a new FG, or starts from an existing FG with no BOM. You can pick existing MI/RM items and processes, or create new MI/RM items on the fly. The new item form follows `field_rule`. Saving calls `save_bom(p jsonb)`, which writes the FG, new items and all lines in one transaction, replacing the FG's previous lines.
