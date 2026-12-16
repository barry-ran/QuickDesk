const keyPrefix = 'quickdesk_wall_v1:'
export const fixedGrids = {
  1: [1, 1], 2: [2, 1], 4: [2, 2], 6: [3, 2], 9: [3, 3],
  12: [4, 3], 16: [4, 4], 25: [5, 5], 36: [6, 6],
}

export function wallKey(server, userId) {
  const user = typeof userId === 'string' ? userId.trim()
    : Number.isSafeInteger(userId) && userId > 0 ? String(userId) : ''
  if (!user || user === '0' || typeof server !== 'string') return ''
  try {
    const url = new URL(server)
    // Neither credentials nor ephemeral tokens belong in a storage key.
    if (!['wss:', 'ws:', 'https:', 'http:'].includes(url.protocol) ||
        url.username || url.password || url.search || url.hash) return ''
    return keyPrefix + JSON.stringify([url.href.replace(/\/$/, ''), user])
  } catch {
    return ''
  }
}

function validGrid(size) {
  return Number.isInteger(size) && fixedGrids[size] ? size : 4
}

// Layout preferences never include live streams, credentials, selection, or a
// running rotation. Legacy workspaces used one fixed grid for every group.
export function wallLayout(input = {}, slots = []) {
  const number = (value, min, max, fallback) =>
    Number.isInteger(value) && value >= min && value <= max ? value : fallback
  const weights = values => Array.isArray(values) && values.length <= 36 &&
    values.every(v => Number.isFinite(v) && v > 0 && v <= 1) ? values.slice() : []
  return {
    mode: ['auto', 'zoom', 'custom', 'fixed'].includes(input.mode) ? input.mode : 'auto',
    grid: validGrid(input.grid),
    columns: number(input.columns, 1, 6, 3),
    rows: number(input.rows, 1, 6, 2),
    zoom: number(input.zoom, 160, 800, 320),
    widths: weights(input.widths), heights: weights(input.heights),
    hidden: input.hidden === true,
    locked: input.locked === true,
    pins: normalizedSlots(input.pins).filter(id => id && slots.includes(id)),
    dock: input.dock === 'bottom' ? 'bottom' : 'right',
    split: number(input.split, 45, 85, 72),
    seconds: number(input.seconds, 3, 300, 10),
    pauseOnError: input.pauseOnError !== false,
    showNames: input.showNames === true,
  }
}

function storedGroup(row, name) {
  const slots = normalizedSlots(row?.slots)
  const group = { name, slots }
  if (row?.layout && typeof row.layout === 'object') group.layout = wallLayout(row.layout, slots)
  return group
}

function trimEnd(slots) {
  while (slots.length && !slots.at(-1)) slots.pop()
  return slots
}

function normalizedSlots(slots) {
  if (!Array.isArray(slots)) return []
  const seen = new Set()
  // Invalid or duplicate entries leave holes so other devices keep their positions.
  return trimEnd(Array.from(slots, value => {
    const id = typeof value === 'string' ? value.trim() : ''
    if (!id || seen.has(id)) return ''
    seen.add(id)
    return id
  }))
}

// Apply the same allowlist on both sides of localStorage. Never serialize a
// device record, connection state, or an arbitrary field from the application.
function workspace(value) {
  const rows = Array.isArray(value?.groups) ? value.groups : []
  const groups = [storedGroup(rows[0], '')]
  let active = 0
  const names = new Set()
  for (let i = 1; i < Math.min(rows.length, 24); i++) {
    const row = rows[i]
    if (typeof row?.name !== 'string') continue
    const name = row.name.trim().slice(0, 32)
    if (!name || names.has(name.toLowerCase())) continue
    names.add(name.toLowerCase())
    if (value.active === i) active = groups.length
    groups.push(storedGroup(row, name))
  }
  return { gridSize: validGrid(value?.gridSize), active, groups }
}

export function readWall(key, withLayouts = false) {
  let raw
  if (typeof key === 'string' && key.startsWith(keyPrefix)) {
    try {
      raw = JSON.parse(localStorage.getItem(key))
    } catch { /* corrupt data or storage unavailable */ }
  }
  const value = workspace(raw)
  if (withLayouts) {
    for (const group of value.groups) {
      group.layout ??= wallLayout(raw?.gridSize ? { mode: 'fixed', grid: value.gridSize } : {})
    }
  }
  return value
}

export function saveWall(key, value) {
  if (typeof key !== 'string' || !key.startsWith(keyPrefix)) return false
  try {
    localStorage.setItem(key, JSON.stringify(workspace(value)))
    return true
  } catch {
    return false
  }
}

export function addToWall(slots, ids, gridSize, page, preferredSlot = -1) {
  const next = normalizedSlots(slots)
  const seen = new Set(next)
  const size = Number.isInteger(gridSize) && gridSize > 0 && gridSize <= 36 ? gridSize : 4
  const lastPage = Math.max(0, Math.ceil(next.length / size) - 1)
  const start = Number.isInteger(page) && page >= 0 ? Math.min(page, lastPage) * size : 0
  const end = start + size
  let first = -1
  let cursor = start
  for (const id of normalizedSlots(ids)) {
    if (!id || seen.has(id)) continue
    while (cursor < end && next[cursor]) cursor++
    const preferred = first === -1 && Number.isInteger(preferredSlot) &&
      preferredSlot >= start && preferredSlot < end && !next[preferredSlot]
    const index = preferred ? preferredSlot : cursor < end ? cursor : next.length
    while (next.length < index) next.push('')
    next[index] = id
    seen.add(id)
    if (first === -1) first = index
  }
  return { slots: next, first }
}

export function swapSlots(slots, from, to, pageSize = 9) {
  const next = normalizedSlots(slots)
  // The last visible page can include empty targets beyond the stored tail.
  if (!Number.isInteger(pageSize) || pageSize < 1 || pageSize > 36 ||
      !Number.isInteger(from) || !next[from] || !Number.isInteger(to) ||
      to < 0 || from === to || to >= Math.ceil(next.length / pageSize) * pageSize) return next
  while (next.length <= to) next.push('')
  const previous = next[to]
  next[to] = next[from]
  next[from] = previous
  return trimEnd(next)
}

export function removeSlot(slots, index) {
  const next = normalizedSlots(slots)
  if (Number.isInteger(index) && index >= 0 && index < next.length) next[index] = ''
  return trimEnd(next)
}
