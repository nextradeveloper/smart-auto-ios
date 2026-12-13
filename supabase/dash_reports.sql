-- Dash compatibility reports are unique by model and Launcher checksum.
-- Run once in Supabase › SQL Editor. The private bucket `dash-reports` is made by the app's
-- tools (or create it: private, 40 MB limit, application/zip only).
--
-- Full reports use <model>-fw-<checksum>-r2.zip. Connection diagnostics use
-- <model>-diag-r2-<build>-<reason>.zip. All legacy names still fit the insert policy.
-- An anonymous client can add a file once.
-- It cannot read, replace or delete a report. The RPC below returns names only.

drop policy if exists "dash reports: add one per model" on storage.objects;
create policy "dash reports: add one per model"
on storage.objects for insert to anon, authenticated
with check (
  bucket_id = 'dash-reports'
  and name ~ '^[A-Za-z0-9]+(-[A-Za-z0-9]+)*\.zip$'
);

-- Keep the original RPC for older clients. New clients check the full versioned key.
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
