-- The announcement the app shows when it opens (SmartAuto/Announcement.swift), so news needs no
-- app update. Run once in Supabase > SQL Editor; running it again keeps the rows you have.
--
-- To announce something:
-- 1. Storage > announcements: upload the picture (jpg or png, 4:3, under 2 MB). Give every new
--    picture a new name: phones keep the old one under its name.
-- 2. Table Editor > announcements > Insert row:
--      id         a new word for every announcement, e.g. 2027-01-camera. A rider sees each id
--                 once; to show one to everybody again, change its id.
--      title      Thai. title_en is what every other language shows (Thai when it is empty).
--      body       Thai, one or two short lines; body_en as above.
--      image      the picture's name in the bucket, e.g. update-1.jpg, or empty.
--      link       an https address for the "see more" button, or empty.
--      min_build, max_build   only these TestFlight builds, or empty for all. For "please
--                 update", set max_build to the last old build.
--      starts_at, ends_at     when it shows; ends_at may be empty.
-- 3. Tick `active`. Untick it to stop. Of several, the app shows the newest starts_at.

create table if not exists public.announcements (
  id text primary key check (length(btrim(id)) between 1 and 60),
  active boolean not null default false,
  title text not null check (length(btrim(title)) between 1 and 80),
  title_en text check (length(title_en) <= 80),
  body text check (length(body) <= 400),
  body_en text check (length(body_en) <= 400),
  image text check (image ~ '^[A-Za-z0-9._-]+$'),
  link text check (link ~ '^https://'),
  min_build integer,
  max_build integer,
  starts_at timestamptz not null default now(),
  ends_at timestamptz
);

alter table public.announcements enable row level security;

-- Drafts, and what is over or still to come, cannot be read with the app's key.
drop policy if exists "announcements: anyone reads the current ones" on public.announcements;
create policy "announcements: anyone reads the current ones"
on public.announcements for select to anon, authenticated
using (active and starts_at <= now() and (ends_at is null or ends_at > now()));

revoke all on table public.announcements from anon, authenticated;
grant select on table public.announcements to anon, authenticated;

-- Public: anyone with the link sees a picture. No insert or update policy, so only you, in the
-- dashboard, can put one there.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('announcements', 'announcements', true, 2097152, array['image/jpeg', 'image/png'])
on conflict (id) do update set public = true, file_size_limit = 2097152,
  allowed_mime_types = array['image/jpeg', 'image/png'];

-- The first one, as a draft: upload update-1.jpg, then tick `active`.
insert into public.announcements (id, title, title_en, body, body_en, image) values
  ('2026-12-dash-carplay',
   'CarPlay บนจอรถมาแล้ว',
   'CarPlay on your dash',
   '• ZONTES 368G: CarPlay รันบนจอรถ ไม่ต้องเปิดแอป
• กล้องหลังขึ้นจอตอนเปิดไฟเลี้ยวและไฟฉุกเฉิน
• จอที่ยังติดตั้งไม่ได้: CarPlay ผ่านมือถือ (iOS 27.3 ลงไป)

ขี่รุ่นอื่นอยู่ใช่ไหม ช่วยส่งไฟล์จอรถให้เราที่ บัญชี › ส่งไฟล์จอรถ เพื่อทำให้รุ่นของคุณใช้ได้',
   '• ZONTES 368G: CarPlay runs on the dash, no app needed
• Rear camera on the dash with the turn signals and hazard lights
• Dash not supported yet: CarPlay from iPhone (iOS 27.3 and earlier)

Ride another model? Send us your dash files in Account › Send dash files, so we can support it.',
   'update-1.jpg')
on conflict (id) do nothing;
