grant insert, update on public.process to anon;
create policy "anon insert" on public.process for insert to anon with check (true);
create policy "anon update" on public.process for update to anon using (true) with check (true);
