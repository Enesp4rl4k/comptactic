import { nanoid } from 'nanoid'

/**
 * Secret proving that this browser created the room. Never put in a link or
 * broadcast to peers; the database stores only its SHA-256.
 */
export function roomOwnerKey(roomId: string): string | null {
  const storageKey = 'ct:room-key:' + roomId
  const existing = localStorage.getItem(storageKey)
  if (existing) return existing
  if (localStorage.getItem('ct:host:' + roomId) !== '1') return null
  const key = nanoid(32)
  localStorage.setItem(storageKey, key)
  return key
}
