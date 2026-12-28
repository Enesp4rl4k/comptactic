import { nanoid } from 'nanoid'
import { supabase, isSupabaseConfigured } from './supabase'
import { FREE_ROOM_VERSION_MAX, isSupabaseFreeTier } from './supabaseTier'
import type { BoardSnapshot } from '../types'

const LOCAL_KEY = (roomId: string) => `comptactic:room-versions:${roomId}`
const localMax = () => (isSupabaseFreeTier() ? FREE_ROOM_VERSION_MAX : 40)

/** Drop heavy inline map images from cloud snapshots (URLs kept). */
function snapshotForCloud(data: BoardSnapshot): BoardSnapshot {
  const img = data.customImage
  if (!img || /^https?:\/\//.test(img)) return data
  return { ...data, customImage: null, customImageName: data.customImageName ?? null }
}

export interface RoomVersionRow {
  id: string
  roomId: string
  label: string
  data: BoardSnapshot
  createdAt: string
}

interface CloudRow {
  id: string
  room_id: string
  label: string
  data: BoardSnapshot
  created_at: string
}

function fromCloud(r: CloudRow): RoomVersionRow {
  return { id: r.id, roomId: r.room_id, label: r.label, data: r.data, createdAt: r.created_at }
}

function loadLocal(roomId: string): RoomVersionRow[] {
  try {
    const raw = localStorage.getItem(LOCAL_KEY(roomId))
    const arr = raw ? (JSON.parse(raw) as RoomVersionRow[]) : []
    return Array.isArray(arr) ? arr : []
  } catch {
    return []
  }
}

function saveLocal(roomId: string, rows: RoomVersionRow[]) {
  localStorage.setItem(LOCAL_KEY(roomId), JSON.stringify(rows.slice(0, localMax())))
}

/** Append a snapshot; never removes later versions when restoring an older one. */
export async function appendRoomVersion(
  roomId: string,
  label: string,
  data: BoardSnapshot,
): Promise<RoomVersionRow> {
  const row: RoomVersionRow = {
    id: nanoid(12),
    roomId,
    label: label.trim() || 'Save',
    data: structuredClone(isSupabaseConfigured ? snapshotForCloud(data) : data),
    createdAt: new Date().toISOString(),
  }

  if (supabase && isSupabaseConfigured) {
    const { data: inserted, error } = await supabase
      .rpc('save_room_version', { p_room_id: roomId, p_label: row.label, p_data: snapshotForCloud(row.data) })
      .maybeSingle<CloudRow>()
    if (!error && inserted) return fromCloud(inserted)
  }

  const next = [row, ...loadLocal(roomId)]
  saveLocal(roomId, next)
  return row
}

export async function listRoomVersions(roomId: string): Promise<RoomVersionRow[]> {
  if (supabase && isSupabaseConfigured) {
    const { data, error } = await supabase.rpc('list_room_versions', { p_room_id: roomId, p_limit: localMax() })
    const rows = data as CloudRow[] | null
    if (!error && rows?.length) return rows.map(fromCloud)
  }
  return loadLocal(roomId).sort((a, b) => b.createdAt.localeCompare(a.createdAt))
}

export async function getRoomVersion(versionId: string, roomId: string): Promise<RoomVersionRow | null> {
  if (supabase && isSupabaseConfigured) {
    const { data, error } = await supabase
      .rpc('get_room_version', { p_room_id: roomId, p_version_id: versionId })
      .maybeSingle<CloudRow>()
    if (!error && data) return fromCloud(data)
  }
  return loadLocal(roomId).find((v) => v.id === versionId) ?? null
}
