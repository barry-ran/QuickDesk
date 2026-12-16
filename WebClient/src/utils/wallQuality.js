// Weight the actual preview rectangles. A small background tile must not
// get the same share of the encoder budget as a full-screen source.
export const presets = {
  economy: { fps: 3, mbps: 5 },
  balanced: { fps: 0, mbps: 20 },
  detail: { fps: 15, mbps: 50 },
}

export function nextBudget(limit, previous, measured, congestion) {
  if (!limit || measured < 0) return limit
  const current = Math.min(limit, previous || limit)
  if (congestion || measured > limit * 1.12) return Math.max(limit * .4, current * .8)
  return Math.min(limit, current + limit * .05)
}

function pixelBounds(row, scale) {
  const w = Math.max(1, row.size?.width || 320)
  const h = Math.max(1, row.size?.height || 180)
  const limit = row.focus ? 3840 : row.secondary ? 960 : 1920
  const factor = Math.min(Math.max(0.5, scale || 1), limit / Math.max(w, h))
  const even = px => Math.max(64, Math.ceil(px * factor / 2) * 2)
  return { width: even(w), height: even(h) }
}

export function videoTargets(rows, options) {
  const plans = rows.map(row => {
    const bounds = pixelBounds(row, options.pixelRatio)
    const area = bounds.width * bounds.height
    const base = area < 32000 ? 3 : area < 80000 ? 5 : area < 200000 ? 8 : 10
    const rate = row.focus ? 24 : row.secondary ? 3 : Math.min(base, rows.length > 4 ? 5 : 10)
    const enable = !options.hidden && (row.visible || !row.ready)
    const weight = Math.max(1, Math.min(8, Math.sqrt(area / 40000)))
    return {
      id: row.id, enable, ...bounds, fps: enable ? options.fps || rate : 0, bps: 0,
      weight: enable ? row.focus ? 12 : row.pinned ? Math.max(4, weight) : weight : 0,
    }
  })
  const active = plans.filter(item => item.enable)
  const budget = Math.round((options.mbps || 0) * 1e6)
  if (active.length && budget > 0) {
    // Reserve a small base rate only when the shared budget permits. Rounding
    // cumulative shares prevents per-stream rounding from leaking bits.
    const floor = Math.min(32000, Math.floor(budget * 0.30 / active.length))
    const remaining = budget - floor * active.length
    const sum = active.reduce((total, item) => total + item.weight, 0)
    let weight = 0, allocated = 0
    for (const item of active) {
      weight += item.weight
      const end = Math.round(remaining * weight / sum)
      item.bps = floor + end - allocated
      allocated = end
    }
  }
  return plans
}

export function linkHealth(job, now) {
  if (job?.status !== 'live') return ''
  if (job.visible === false) return 'paused'
  if (job.lost) return 'unstable'
  if (job.pinging && now - Math.max(job.pinging, job.pong || 0) > 12_000) return 'unresponsive'
  const since = Math.max(job.lastFrame, job.resumed || 0)
  if (now - since < 10_000) return 'live'
  if (job.undecodedSince && now - job.undecodedSince >= 10_000 && now - job.lastPayload < 4_000) return 'stalled'
  if (job.pong > since || (!job.pinging && job.lastHeartbeat > since && now - job.lastHeartbeat < 20_000)) return 'static'
  if (job.lastCheck > since && now - Math.max(since, job.lastHeartbeat || 0) > 20_000) return 'unresponsive'
  return 'unknown'
}
