import { supabase, isSupabaseConfigured } from './supabase'
import { roomMetaPollMs } from './supabaseTier'
import { roomOwnerKey } from './roomKey'
import type { RoomPolicy } from './roomPolicy'

export interface RoomMeta {
  id: string
  title: string
  policy: RoomPolicy | null
  policyVersion: number
}

function client() {
  if (!supabase) return null
  return supabase
}

interface CloudRoom {
  id: string
  title: string | null
  policy: RoomPolicy | null
  policy_version: number | null
}

export async function fetchRoomMeta(roomId: string): Promise<RoomMeta | null> {
  const sb = client()
  if (!sb) return null
  const { data, error } = await sb.rpc('get_room', { p_room_id: roomId }).maybeSingle<CloudRoom>()
  if (error || !data) return null
  return {
    id: data.id,
    title: data.title ?? 'Untitled room',
    policy: data.policy?.roomId ? data.policy : null,
    policyVersion: Number(data.policy_version) || 0,
  }
}

/** Only the browser that created the room holds its key; others cannot change title or policy. */
export async function upsertRoomTitle(roomId: string, title: string): Promise<void> {
  const sb = client()
  const key = roomOwnerKey(roomId)
  if (!sb || !key) return
  await sb.rpc('save_room', { p_room_id: roomId, p_owner_key: key, p_title: title.trim() || 'Untitled room' })
}

export async function upsertRoomPolicy(policy: RoomPolicy): Promise<void> {
  const sb = client()
  const key = roomOwnerKey(policy.roomId)
  if (!sb || !key) return
  await sb.rpc('save_room', { p_room_id: policy.roomId, p_owner_key: key, p_policy: policy })
}

/** Direct table reads are closed (so rooms cannot be listed), which rules out postgres_changes: poll. */
export function subscribeRoomMeta(roomId: string, onChange: (meta: RoomMeta) => void): () => void {
  return pollRoomMeta(roomId, onChange, roomMetaPollMs())
}

/** Poll room row on an interval (saves Realtime quota on Free). */
export function pollRoomMeta(roomId: string, onChange: (meta: RoomMeta) => void, intervalMs: number): () => void {
  let lastKey = ''
  const tick = async () => {
    const meta = await fetchRoomMeta(roomId)
    if (!meta) return
    const key = `${meta.policyVersion}|${meta.title}`
    if (key === lastKey) return
    lastKey = key
    onChange(meta)
  }
  void tick()
  const id = setInterval(() => void tick(), intervalMs)
  return () => clearInterval(id)
}

export function isRoomCloudEnabled() {
  return isSupabaseConfigured
}
