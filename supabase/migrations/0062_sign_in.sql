-- remrp: require sign-in. Run once in the rem project (rem-apps), after the remrp schema has been copied there.
-- Everything the public (anon) role could do moves to signed-in people on the access list (rem_forecast.app_user).
-- Touches only the remrp schema. Do NOT run on burwain: the old page has no sign-in and would stop working.

create or replace function remrp.is_app_user() returns boolean
language sql stable set search_path = '' as $$ select coalesce(rem_forecast.is_app_user(), false) $$;
comment on function remrp.is_app_user() is 'True when the signed-in email is on the access list shared with the sales forecast app.';

-- Used inside security definer functions, which skip row level security. The SQL editor (no web role) is let through.
create or replace function remrp.require_app_user() returns void
language plpgsql stable set search_path = '' as $$
begin
  if coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '') in ('anon', 'authenticated')
     and not remrp.is_app_user() then
    raise exception 'You are not on the access list for remrp.' using errcode = '42501';
  end if;
end $$;

do $do$
declare r record; d text;
begin
  -- 1. Row rules: same rules, now for signed-in people on the list.
  for r in select * from pg_policies where schemaname = 'remrp' and roles && array['anon', 'public']::name[] loop
    if coalesce(r.qual, 'true') <> 'true' or coalesce(r.with_check, 'true') <> 'true' then
      raise exception 'Policy % on % has its own condition: convert it by hand', r.policyname, r.tablename; end if;
    execute format('alter policy %I on remrp.%I to authenticated %s %s', r.policyname, r.tablename,
      case when r.qual is not null then 'using ((select remrp.is_app_user()))' end,
      case when r.with_check is not null then 'with check ((select remrp.is_app_user()))' end);
    if r.policyname like 'anon %' then
      execute format('alter policy %I on remrp.%I rename to %I', r.policyname, r.tablename, 'user ' || substr(r.policyname, 6)); end if;
  end loop;

  -- 2. Table, view and sequence permissions.
  for r in select c.relname, c.relkind, x.privilege_type from pg_class c, aclexplode(c.relacl) x
           where c.relnamespace = 'remrp'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'S') and x.grantee = 'anon'::regrole loop
    execute format('grant %s on %s remrp.%I to authenticated', r.privilege_type, case when r.relkind = 'S' then 'sequence' else 'table' end, r.relname);
  end loop;
  revoke all on all tables in schema remrp from anon, public;
  revoke all on all sequences in schema remrp from anon, public;

  -- 3. Functions. Those that skip row level security get the access check as their first step.
  for r in select p.oid, p.oid::regprocedure::text sig, p.prosecdef, l.lanname, p.prorettype = 'trigger'::regtype is_trigger
           from pg_proc p join pg_language l on l.oid = p.prolang
           where p.pronamespace = 'remrp'::regnamespace and p.prokind in ('f', 'p')
             and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute')) loop
    if r.prosecdef and not r.is_trigger then
      if r.lanname <> 'plpgsql' then -- can't take the check: only other functions call it, so nobody gets to call it directly
        execute format('revoke all on function %s from anon, authenticated, public', r.sig); continue; end if;
      d := pg_get_functiondef(r.oid);
      if d !~ 'require_app_user' then
        d := regexp_replace(d, '\mbegin\M', E'begin\n  perform remrp.require_app_user();', 'i');
        execute d; end if;
    end if;
    execute format('grant execute on function %s to authenticated', r.sig);
    execute format('revoke all on function %s from anon, public', r.sig);
  end loop;

  revoke all on schema remrp from anon, public;
  grant usage on schema remrp to authenticated;

  -- 4. Close any way round the access list, or stop and undo everything.
  for r in select relname from pg_class where relnamespace = 'remrp'::regnamespace and relkind in ('r', 'p') and not relrowsecurity loop
    execute format('alter table remrp.%I enable row level security', r.relname); end loop; -- backup tables: no rules, so nobody in the app sees them
  for r in select relname from pg_class where relnamespace = 'remrp'::regnamespace and relkind = 'v'
           and not coalesce(reloptions @> array['security_invoker=true'] or reloptions @> array['security_invoker=on'], false) loop
    raise exception 'View remrp.% skips row level security', r.relname; end loop;
end $do$;
