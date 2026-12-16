import { computed, onScopeDispose, ref, shallowRef, watch } from 'vue'
import { clamp, gap, gridPlan, resizePair, trackSizes } from './wallGeometry.js'

export function useWallDisplay(layout, focus, members, here, immersive, slotsOnPage) {
  const surface = ref(null)
  const width = ref(1000)
  const height = ref(600)
  const sizes = shallowRef({})
  const ratios = ref(new Map())
  const inView = ref(new Set())
  const stripStart = ref(0)
  const vertical = computed(() => width.value > 560 && layout.value.dock === 'right')
  const stripLimit = computed(() => clamp(Math.floor((vertical.value ? height.value : width.value) / 158), 1, 6))
  const others = computed(() => members.value.filter(id => id !== focus.value))
  const stripPages = computed(() => Math.ceil(others.value.length / stripLimit.value))
  const secondaryIds = computed(() => focus.value
    ? others.value.slice(stripStart.value * stripLimit.value, (stripStart.value + 1) * stripLimit.value) : [])
  const pinnedIds = computed(() => layout.value.pins)
  const visibleIds = computed(() => (focus.value ? [focus.value, ...secondaryIds.value] : here.value)
    .filter(id => inView.value.has(id)))
  function shiftStrip(direction) {
    const count = stripPages.value
    if (count) stripStart.value = (stripStart.value + direction + count) % count
  }
  watch([focus, stripPages], () => { stripStart.value = 0 }, { flush: 'sync' })

  // Observe preview boxes independently from video dimensions. Bitrate
  // targets follow the rendered size, layout follows the source aspect.
  const resize = new ResizeObserver(entries => {
    const frames = { ...sizes.value }
    for (const { target, contentRect } of entries) {
      if (target === surface.value) {
        width.value = Math.max(1, Math.floor(contentRect.width))
        height.value = Math.max(1, Math.floor(contentRect.height))
      } else if (target.isConnected && target.dataset.frame) {
        frames[target.dataset.frame] = { width: Math.round(contentRect.width), height: Math.round(contentRect.height) }
      }
    }
    sizes.value = frames
  })
  const visibility = new IntersectionObserver(entries => {
    for (const { target, isIntersecting } of entries) {
      const id = target.dataset.frame
      if (isIntersecting && target.isConnected) inView.value.add(id)
      else inView.value.delete(id)
    }
  })
  watch(surface, (el, old) => {
    if (old) resize.unobserve(old)
    if (el) resize.observe(el)
  })
  const vFrame = {
    mounted(el) { resize.observe(el); visibility.observe(el) },
    unmounted(el) {
      resize.unobserve(el)
      visibility.unobserve(el)
      inView.value.delete(el.dataset.frame)
      const frames = { ...sizes.value }
      delete frames[el.dataset.frame]
      sizes.value = frames
    },
  }
  function observeRatio(id, video) {
    if (video.videoWidth > 0 && video.videoHeight > 0) {
      ratios.value.set(id, video.videoWidth / video.videoHeight)
    }
  }
  const shape = computed(() => {
    const l = layout.value
    const thumbnails = secondaryIds.value.length
    if (focus.value) {
      const split = vertical.value ? [2, thumbnails] : [thumbnails, 2]
      return { columns: thumbnails ? split[0] : 1, rows: thumbnails ? split[1] : 1, height: height.value }
    }
    return gridPlan(width.value, height.value, l, slotsOnPage.value.map(id => ratios.value.get(id)),
      l.hidden && here.value.length > 0, immersive.value && !l.showNames ? 4 : 40)
  })
  const axes = computed(() => {
    const l = layout.value
    const { columns, rows, height: h } = shape.value
    function axis(x, count, length, weights) {
      const main = !!focus.value && vertical.value === x
      const min = main ? Math.min(138, (length - gap) * .15) : x ? 135 : 105
      const parts = focus.value ? main ? [l.split / 100, 1 - l.split / 100] : [] : weights
      const sizes = trackSizes(count, length, parts, min)
      return { x, sizes, min, editable: (!focus.value || main) && !l.locked }
    }
    return [axis(true, columns, width.value, l.widths), axis(false, rows, h, l.heights)]
  })
  const gridStyle = computed(() => ({
    gridTemplateColumns: axes.value[0].sizes.map(s => s + 'px').join(' '),
    gridTemplateRows: axes.value[1].sizes.map(s => s + 'px').join(' '),
    height: shape.value.height + 'px',
  }))
  // Only a compact view may share the remaining row. Fixed desks and locked
  // positions retain their real empty slots across reconnects and page changes.
  const partial = computed(() => {
    if (focus.value || (layout.value.mode !== 'auto' && !layout.value.hidden) ||
        slotsOnPage.value.some(id => !id)) return 0
    return slotsOnPage.value.length % shape.value.columns
  })
  function position(id) {
    if (!focus.value) {
      if (!partial.value || !id) return
      const i = slotsOnPage.value.indexOf(id) - (slotsOnPage.value.length - partial.value)
      if (i < 0) return
      const step = (width.value + gap) / partial.value
      return { gridColumn: '1 / -1', gridRow: shape.value.rows, marginLeft: step * i + 'px', width: step - gap + 'px' }
    }
    if (id === focus.value) return vertical.value
      ? { gridColumn: '1', gridRow: '1 / -1' } : { gridRow: '1', gridColumn: '1 / -1' }
    const pos = secondaryIds.value.indexOf(id) + 1
    return vertical.value ? { gridColumn: '2', gridRow: pos } : { gridRow: '2', gridColumn: pos }
  }
  const splitters = computed(() => axes.value.flatMap(axis => {
    if (!axis.editable) return []
    let position = 0
    return axis.sizes.slice(0, -1).map((size, index) => {
      position += size
      const style = axis.x ? { left: position + 'px' } : { top: position + 'px' }
      if (axis.x && partial.value) style.bottom = (axes.value[1].sizes.at(-1) + gap) + 'px'
      position += gap
      return { ...axis, index, style }
    })
  }))

  function adjust(splitter, delta) {
    const { sizes, x, min, index } = splitter
    const next = resizePair(sizes, index, delta, min)
    if (focus.value) layout.value.split = clamp(Math.round(next[0] * 100), 45, 85)
    else layout.value[x ? 'widths' : 'heights'] = next
  }
  function resetSplits() {
    if (focus.value) layout.value.split = 72
    else layout.value.widths = layout.value.heights = []
  }
  let drag
  function startResize(event, splitter) {
    if (!event.isPrimary || event.button !== 0) return
    const el = event.currentTarget
    el.setPointerCapture(event.pointerId)
    drag = { splitter, start: splitter.x ? event.clientX : event.clientY }
  }
  function onResize(event) {
    if (!drag || !event.currentTarget.hasPointerCapture(event.pointerId)) return
    const { splitter, start } = drag
    adjust(splitter, (splitter.x ? event.clientX : event.clientY) - start)
  }
  function stopResize() { drag = null }
  onScopeDispose(() => { resize.disconnect(); visibility.disconnect() })
  return {
    surface, vFrame, sizes, observeRatio, ratios, visibleIds, pinnedIds, secondaryIds,
    gridStyle, position, splitters, startResize, onResize, stopResize, adjust, resetSplits,
    stripPages, stripStart, shiftStrip, shape, vertical,
  }
}
