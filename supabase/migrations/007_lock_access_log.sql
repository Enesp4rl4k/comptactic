-- Close the room access log created by 005/006. The app no longer writes to it.
-- Safe to run at any time, before or after the new code is deployed.
-- Deletes no data.

do $$
begin
  if to_regclass('public.room_access_events') is not null then
    drop policy if exists "room_access_insert" on public.room_access_events;
    drop policy if exists "room_access_select" on public.room_access_events;
    alter table public.room_access_events enable row level security;
    revoke all on table public.room_access_events from public, anon, authenticated;
  end if;
end $$;
