// Weight the actual preview rectangles. A small background tile must not
// get the same share of the encoder budget as a full-screen source.
export function videoTargets(rows, options) {
  const plans = rows.map(row => {
    const area = (row.size?.width || 320) * (row.size?.height || 180)
    const base = area < 32000 ? 3 : area < 80000 ? 5 : area < 200000 ? 8 : 10
    const rate = row.focus ? 24 : row.secondary ? 3 : Math.min(base, rows.length > 4 ? 5 : 10)
    const enable = row.visible || !row.ready
    const weight = Math.max(1, Math.min(8, Math.sqrt(area / 40000)))
    return {
      id: row.id, enable, fps: enable ? options.fps || rate : 1,
      weight: enable ? row.focus ? 12 : row.pinned ? Math.max(4, weight) : weight : 0,
    }
  })
  const sum = plans.reduce((total, item) => total + item.weight, 0)
  for (const item of plans) {
    item.bps = options.mbps && item.weight ? Math.max(32000,
      Math.round(options.mbps * 1000000 * item.weight / sum)) : 0
  }
  return plans
}
