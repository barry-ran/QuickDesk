import { fixedGrids } from './wallWorkspace.js'

export const gap = 8
export const clamp = (value, min, max) => Math.min(max, Math.max(min, value))

// Compare the visible image area after object-fit: contain, not cell area.
// Reserve the tile chrome and gaps and prefer a fuller last row on a tie.
export function fitGrid(width, height, aspects, header = 40) {
  const n = Math.max(1, aspects.length)
  const limit = Math.min(n, 6, Math.max(1, Math.floor((width + gap) / (176 + gap))))
  let best = -1
  let columns = 1
  for (let c = 1; c <= limit; c++) {
    const rows = Math.ceil(n / c)
    const h = Math.max(90, (height + gap) / rows - gap - header)
    let area = 0
    for (const [i, ratio] of aspects.entries()) {
      const rowCount = Math.min(c, n - Math.floor(i / c) * c)
      const w = Math.max(1, (width + gap) / rowCount - gap - 8)
      const aspect = Number.isFinite(ratio) && ratio > 0 ? ratio : 16 / 9
      area += Math.min(w / aspect, h) ** 2 * aspect
    }
    const score = area * Math.min(1, height / (rows * (90 + header + gap) - gap)) * (n / (c * rows)) ** .15
    if (score > best) {
      best = score
      columns = c
    }
  }
  return [columns, Math.ceil(n / columns)]
}

export function pageSize(layout) {
  if (layout.mode === 'fixed') return layout.grid
  if (layout.mode === 'custom') return layout.columns * layout.rows
  return 16
}

export function gridPlan(width, height, layout, aspects, hideEmpty, header) {
  const count = Math.max(1, aspects.length)
  const narrow = width < 426 ? 1 : Math.floor((width + gap) / (166 + gap))
  let columns, rows
  let minHeight = 138
  if (layout.mode === 'zoom') {
    columns = Math.min(count, narrow, Math.max(1, Math.round(width / layout.zoom)))
    rows = Math.ceil(count / columns)
    minHeight = Math.max(138, Math.round((width / columns - gap) * 9 / 16) + header)
  } else if (layout.mode === 'auto' || hideEmpty) {
    const fit = fitGrid(width, height, aspects, header)
    columns = fit[0]
    rows = fit[1]
  } else {
    const requested = layout.mode === 'custom' ? layout.columns : fixedGrids[layout.grid][0]
    columns = Math.min(narrow, requested)
    rows = Math.ceil(count / columns)
  }
  if (width < 480 && columns === 1) minHeight = Math.max(minHeight, width * 9 / 16 + header)
  return { columns, rows, height: Math.max(height, rows * (minHeight + gap) - gap) }
}

// A splitter borrows only from its two neighbors. Keyboard and pointer
// adjustments share exactly the same bounds and persisted normalized weights.
export function trackSizes(count, length, weights, minimum) {
  const available = Math.max(1, length - gap * (count - 1))
  const total = weights.reduce((sum, value) => sum + value, 0)
  if (weights.length === count && total > 0) {
    const sizes = weights.map(weight => available * weight / total)
    if (sizes.every(value => value >= minimum - .01)) return sizes
  }
  return Array(count).fill(available / count)
}

export function resizePair(sizes, index, delta, minimum) {
  const next = sizes.slice()
  const difference = clamp(delta, minimum - next[index], next[index + 1] - minimum)
  next[index] += difference
  next[index + 1] -= difference
  const total = next.reduce((sum, value) => sum + value, 0)
  return next.map(px => px / total)
}

export function rangeSelection(order, anchor, target, selected = []) {
  const first = order.indexOf(anchor)
  const last = order.indexOf(target)
  const range = first < 0 ? [target] : order.slice(Math.min(first, last), Math.max(first, last) + 1)
  return [...new Set([...selected, ...range])]
}
