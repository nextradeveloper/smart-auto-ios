-- What the handlebar-button installer takes from Supabase, so a model or a new dashboard-program
-- build needs no app update (SmartAuto/DashKeys/DashConfig.swift). Run once in Supabase › SQL
-- Editor; running it again keeps the rows you have.
--
-- 1. dash_models: the models the installer lists, in `sort` order. The app reads it (publishable
--    key, role anon) and cannot change it; edit it in Table Editor. `id` is the Thai line-up's
--    model name (as in the app's catalog), so the rider's bike and its picture match.
--      status  works    installed and used on real bikes
--              trial    zt_keyd knows this dash's builds; not yet confirmed on a bike
--              closed   the dash refuses the installer (telnet closed)
--              unknown  no report yet
--      pad     modSet   MOD and SET buttons (V1)       joystick   5-way joystick with OK (ETC)
--
-- 2. Bucket dash-config (public, read-only to the app): zt_keyd.prof, the signed profile file.
--    Upload it in Storage › dash-config, replacing the old one. The app uses it only when its
--    signature is good and its set is newer than the one it has; it sends it to the dash at the
--    next install or update. How to make one: docs/dash-button-compatibility.md.

create table if not exists public.dash_models (
  id text primary key check (length(btrim(id)) between 1 and 40),
  status text not null default 'unknown' check (status in ('works', 'trial', 'closed', 'unknown')),
  pad text not null default 'modSet' check (pad in ('modSet', 'joystick')),
  sort integer not null default 100
);

alter table public.dash_models enable row level security;

drop policy if exists "dash models: anyone reads" on public.dash_models;
create policy "dash models: anyone reads"
on public.dash_models for select to anon, authenticated
using (true);

revoke all on table public.dash_models from anon, authenticated;
grant select on table public.dash_models to anon, authenticated;

insert into public.dash_models (id, status, pad, sort) values
  ('368G',            'works',   'modSet',   10),
  -- the same ETC dash, sold under two names
  ('368G ETC (2026)', 'trial',   'joystick', 20),
  ('368E ETC',        'trial',   'joystick', 30),
  ('368K',            'trial',   'modSet',   40),
  ('368D',            'trial',   'modSet',   50),
  ('703F',            'unknown', 'modSet',   60),
  ('350E',            'closed',  'modSet',   70),
  ('350D',            'closed',  'modSet',   80),
  ('150X',            'closed',  'modSet',   90)
on conflict (id) do nothing;

-- Public: anyone with the link reads zt_keyd.prof (it holds only where each build keeps the
-- buttons, and the app checks its signature). There is no insert or update policy for it, so
-- only you, in the dashboard, can put a file there.
insert into storage.buckets (id, name, public, file_size_limit)
values ('dash-config', 'dash-config', true, 1048576)
on conflict (id) do update set public = true, file_size_limit = 1048576;
