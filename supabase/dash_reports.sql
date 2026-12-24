-- Dash data for building the handlebar-button installer on more models: one report per model.
-- Run once in Supabase › SQL Editor. The private bucket `dash-reports` is made by the app's
-- tools (or create it: private, 40 MB limit, application/zip only).
--
-- The app (publishable key, role anon) may only add a new file named <model>.zip. It cannot
-- read, list, replace or delete one, so the first report of a model is kept and every later
-- upload of that model fails as a duplicate. To ask for a model again, delete its file in
-- Storage › dash-reports. The files of a whole dash come as part-<md5>.zip, shared by all dashes that
-- have the same block, and one <model>-files-<md5>.zip that lists them.

drop policy if exists "dash reports: add one per model" on storage.objects;
create policy "dash reports: add one per model"
on storage.objects for insert to anon, authenticated
with check (
  bucket_id = 'dash-reports'
  and name ~ '^[A-Za-z0-9]+(-[A-Za-z0-9]+)*\.zip$'
);

-- Which models are in already, so the app does not ask riders for those. Names only.
create or replace function public.dash_report_models()
returns setof text
language sql
stable
security definer
set search_path = ''
as $$
  select regexp_replace(o.name, '\.zip$', '')
  from storage.objects o
  where o.bucket_id = 'dash-reports';
$$;

revoke all on function public.dash_report_models() from public;
grant execute on function public.dash_report_models() to anon, authenticated;
