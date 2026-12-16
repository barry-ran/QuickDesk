import assert from 'node:assert/strict'
import { test } from 'node:test'
import { fitGrid, gridPlan, pageSize, rangeSelection, resizePair, trackSizes } from '../src/utils/wallGeometry.js'
import { addToWall, fixedGrids, swapSlots, wallLayout } from '../src/utils/wallWorkspace.js'

test('auto fit scores contained pixels rather than imposing the source or window aspect on all screens', () => {
  assert.deepEqual(fitGrid(1000, 600, [0]), [1, 1])
  assert.deepEqual(fitGrid(1024, 650, Array(4).fill(16 / 9)), [2, 2])
  assert.deepEqual(fitGrid(1024, 650, Array(4).fill(9 / 16)), [4, 1])
  assert.deepEqual(fitGrid(700, 650, [16 / 9, 16 / 9]), [1, 2])
  assert.deepEqual(fitGrid(1300, 650, [16 / 9, 16 / 9]), [2, 1])
  assert.deepEqual(fitGrid(340, 650, [16 / 9, 9 / 16, NaN]), [1, 3])
  for (let n = 1; n <= 16; n++) {
    const [cols, rows] = fitGrid(1234, 730, Array.from({ length: n }, (_, i) => i % 2 ? 9 / 16 : 16 / 9))
    assert.ok(cols * rows >= n && cols * (rows - 1) < n)
  }
})

test('every fixed and custom layout preserves page capacity on mobile and allows vertical scrolling', () => {
  for (const grid of Object.keys(fixedGrids).map(Number)) {
    const prefs = wallLayout({ mode: 'fixed', grid })
    assert.equal(pageSize(prefs), grid)
    const { columns, rows } = gridPlan(1500, 900, prefs, Array(grid), false, 40)
    assert.deepEqual([columns, rows], fixedGrids[grid])
    assert.equal(gridPlan(310, 550, prefs, Array(grid), false, 40).rows, grid)
  }
  const custom = wallLayout({ mode: 'custom', columns: 5, rows: 3 })
  assert.equal(pageSize(custom), 15)
  const result = addToWall([], ['A', 'B'], 15, 0, 13)
  assert.equal(result.first, 13)
  assert.equal(swapSlots(result.slots, 0, 14, 15)[14], 'B')
  assert.equal(gridPlan(950, 520, wallLayout({ mode: 'zoom', zoom: 650 }), Array(10), false, 40).columns, 1)
})

test('dragging a divider clamps adjacent tracks and leaves the others unchanged', () => {
  const sizes = trackSizes(3, 916, [], 145)
  assert.deepEqual(sizes, [300, 300, 300])
  const weights = resizePair(sizes, 1, -400, 145)
  const restored = trackSizes(3, 916, weights, 145)
  assert.deepEqual(restored.map(Math.round), [300, 145, 455])
  assert.deepEqual(trackSizes(2, 508, weights, 145), [250, 250])
  assert.deepEqual(trackSizes(3, 616, weights, 145), [200, 200, 200])
  assert.deepEqual(sizes, [300, 300, 300])
})

test('range selection follows device order across pages and permits adding to the current selection', () => {
  const ids = ['a', 'b', 'c', 'd', 'e', 'f']
  assert.deepEqual(rangeSelection(ids, 'f', 'c'), ['c', 'd', 'e', 'f'])
  assert.deepEqual(rangeSelection(ids, 'b', 'e', ['a', 'b']), ['a', 'b', 'c', 'd', 'e'])
  assert.deepEqual(rangeSelection(ids, 'missing', 'e'), ['e'])
})
