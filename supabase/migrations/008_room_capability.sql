-- Rooms, room history and share links: readable only by someone who already has
-- the id, never listable; only the room creator can rename, re-permission or
-- delete a room. Run after schema.sql + 002 + 003 + 004, together with the
-- deploy of the matching app code (older clients stop syncing to the database).
-- Deletes no existing data.

begin;

-- 1. No direct table access to rooms or history.
drop policy if exists "rooms_all" on public.rooms;
drop policy if exists "room_versions_select" on public.room_versions;
drop policy if exists "room_versions_insert" on public.room_versions;
revoke all on table public.rooms from public, anon, authenticated;
revoke all on table public.room_versions from public, anon, authenticated;

-- SHA-256 of the creator's secret. Rooms that predate this column are claimed by
-- the first write that carries a key.
alter table public.rooms add column if not exists owner_key_hash bytea;

-- 2. Access goes through functions that require the id.
create or replace function public.get_room(p_room_id text)
returns table (id text, title text, policy jsonb, policy_version bigint)
language sql stable security definer set search_path = public
as $$
  select r.id, r.title, r.policy, r.policy_version from public.rooms r where r.id = p_room_id;
$$;

create or replace function public.save_room(
  p_room_id text,
  p_owner_key text,
  p_title text default null,
  p_policy jsonb default null
)
returns boolean
language plpgsql security definer set search_path = public
as $$
declare
  v_hash bytea;
begin
  if p_room_id is null or p_room_id !~ '^[A-Za-z0-9_-]{6,64}$' then
    raise exception 'invalid room id';
  end if;
  if p_owner_key is null or length(p_owner_key) not between 32 and 128 then
    raise exception 'invalid owner key';
  end if;
  if p_title is not null and length(p_title) > 120 then
    raise exception 'title too long';
  end if;
  if p_policy is not null then
    if jsonb_typeof(p_policy) <> 'object' or octet_length(p_policy::text) > 65536 then
      raise exception 'invalid policy';
    end if;
    if (p_policy - array['roomId', 'hostId', 'defaultRole', 'memberRoles', 'version']) <> '{}'::jsonb
       or p_policy ->> 'roomId' is distinct from p_room_id
       or coalesce(p_policy ->> 'defaultRole', '') not in ('editor', 'viewer')
       or coalesce(jsonb_typeof(p_policy -> 'memberRoles'), '') <> 'object'
       or coalesce(jsonb_typeof(p_policy -> 'version'), '') <> 'number' then
      raise exception 'invalid policy';
    end if;
  end if;

  v_hash := sha256(convert_to(p_owner_key, 'UTF8'));
  insert into public.rooms (id, owner_key_hash) values (p_room_id, v_hash)
  on conflict (id) do nothing;

  update public.rooms r set
    owner_key_hash = v_hash,
    title = coalesce(p_title, r.title),
    policy = coalesce(p_policy, r.policy),
    policy_version = coalesce((p_policy ->> 'version')::bigint, r.policy_version)
  where r.id = p_room_id and (r.owner_key_hash is null or r.owner_key_hash = v_hash);
  return found;
end;
$$;

-- History rows go with the room (on delete cascade). Unclaimed rooms cannot be deleted here.
create or replace function public.delete_room(p_room_id text, p_owner_key text)
returns boolean
language plpgsql security definer set search_path = public
as $$
begin
  delete from public.rooms r
  where r.id = p_room_id and r.owner_key_hash = sha256(convert_to(p_owner_key, 'UTF8'));
  return found;
end;
$$;

create or replace function public.save_room_version(p_room_id text, p_label text, p_data jsonb)
returns table (id uuid, room_id text, label text, data jsonb, created_at timestamptz)
language plpgsql security definer set search_path = public
as $$
#variable_conflict use_column
begin
  if p_room_id is null or p_room_id !~ '^[A-Za-z0-9_-]{6,64}$' then
    raise exception 'invalid room id';
  end if;
  if not public.is_board_snapshot(p_data, 2097152) then
    raise exception 'invalid snapshot';
  end if;
  insert into public.rooms (id) values (p_room_id) on conflict do nothing;
  return query
    insert into public.room_versions as v (room_id, label, data)
    values (p_room_id, left(coalesce(p_label, 'Save'), 120), p_data)
    returning v.id, v.room_id, v.label, v.data, v.created_at;
end;
$$;

create or replace function public.list_room_versions(p_room_id text, p_limit int default 40)
returns table (id uuid, room_id text, label text, data jsonb, created_at timestamptz)
language sql stable security definer set search_path = public
as $$
  select v.id, v.room_id, v.label, v.data, v.created_at
  from public.room_versions v
  where v.room_id = p_room_id
  order by v.created_at desc
  limit least(greatest(coalesce(p_limit, 40), 1), 40);
$$;

create or replace function public.get_room_version(p_room_id text, p_version_id uuid)
returns table (id uuid, room_id text, label text, data jsonb, created_at timestamptz)
language sql stable security definer set search_path = public
as $$
  select v.id, v.room_id, v.label, v.data, v.created_at
  from public.room_versions v
  where v.room_id = p_room_id and v.id = p_version_id;
$$;

-- Only the fields of a board snapshot, within a size limit.
create or replace function public.is_board_snapshot(p_data jsonb, p_max_bytes int)
returns boolean
language sql immutable set search_path = public
as $$
  select case
    when p_data is null or jsonb_typeof(p_data) <> 'object' then false
    else octet_length(p_data::text) <= p_max_bytes
      and (p_data - array[
        'version', 'mapId', 'layerId', 'customImage', 'customImageName', 'customMapMeta',
        'slides', 'activeSlideId', 'boards', 'activeKey', 'elements', 'squads', 'vehicles', 'playerPool'
      ]) = '{}'::jsonb
  end;
$$;

-- 3. Share links: same rule.
drop policy if exists "shares_read" on public.shares;
revoke select, update, delete on table public.shares from public, anon, authenticated;
-- "not valid": existing rows are left alone, new ones are checked. Larger limit
-- than history because shares keep inline custom map images.
alter table public.shares drop constraint if exists shares_data_shape;
alter table public.shares add constraint shares_data_shape
  check (public.is_board_snapshot(data, 8388608)) not valid;

create or replace function public.get_share(p_id text)
returns jsonb
language sql stable security definer set search_path = public
as $$
  select s.data from public.shares s
  where s.id = p_id and (s.expires_at is null or s.expires_at > now());
$$;

-- 4. Uploaded images: public URLs keep working, listing other people's files does not.
drop policy if exists "plan_images_read" on storage.objects;
create policy "plan_images_read" on storage.objects
  for select using (bucket_id = 'plan-images' and (storage.foldername(name))[1] = auth.uid()::text);

revoke all on function
  public.get_room(text),
  public.save_room(text, text, text, jsonb),
  public.delete_room(text, text),
  public.save_room_version(text, text, jsonb),
  public.list_room_versions(text, int),
  public.get_room_version(text, uuid),
  public.get_share(text)
from public;
grant execute on function
  public.get_room(text),
  public.save_room(text, text, text, jsonb),
  public.delete_room(text, text),
  public.save_room_version(text, text, jsonb),
  public.list_room_versions(text, int),
  public.get_room_version(text, uuid),
  public.get_share(text)
to anon, authenticated;

commit;

notify pgrst, 'reload schema';
