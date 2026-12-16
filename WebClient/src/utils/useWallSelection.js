import { computed, onScopeDispose, ref, watch } from 'vue'
import { clamp, rangeSelection } from './wallGeometry.js'

export function useWallSelection(members, here, focus) {
  const checked = ref([])
  const highlight = ref('')
  const rectangle = ref(null)
  // Do not resize the toolbar or expose batch actions until the mouse is up.
  const preview = ref(null)
  const marked = computed(() => preview.value ?? checked.value)
  const checkedHere = computed(() => here.value.filter(id => checked.value.includes(id)).length)
  const otherCount = computed(() => checked.value.length - checkedHere.value)
  let anchor = ''
  let drag
  let frame
  let suppressClick = false
  function selectPage() {
    const rest = checked.value.filter(id => !here.value.includes(id))
    checked.value = checkedHere.value === here.value.length ? rest : rest.concat(here.value)
  }
  function pick(id, event) {
    if (suppressClick) return
    const additive = event.ctrlKey || event.metaKey
    if (event.shiftKey) {
      checked.value = rangeSelection(members.value, anchor || highlight.value, id, additive ? checked.value : [])
    } else {
      anchor = id
      if (additive) checked.value = checked.value.includes(id)
        ? checked.value.filter(item => item !== id) : checked.value.concat(id)
    }
    highlight.value = id
  }
  function cancelBox() {
    cancelAnimationFrame(frame)
    frame = null
    if (drag) {
      drag.viewport.removeEventListener('scroll', draw)
      drag.parent.removeEventListener('lostpointercapture', cancelBox)
      if (drag.parent.hasPointerCapture(drag.pointer)) drag.parent.releasePointerCapture(drag.pointer)
    }
    drag = null
    rectangle.value = null
    preview.value = null
    window.removeEventListener('pointermove', move)
    window.removeEventListener('pointerup', commit)
    window.removeEventListener('pointercancel', cancelBox)
    window.removeEventListener('blur', cancelBox)
  }
  function commit(event) {
    if (event.pointerId !== drag.pointer) return
    if (preview.value) checked.value = preview.value
    cancelBox()
  }
  function startBox(event) {
    cancelBox()
    suppressClick = false
    if (event.pointerType !== 'mouse' || event.button !== 0 || focus.value ||
        event.target.closest('button,input,select,.device-name,[role=separator]')) return
    const parent = event.currentTarget
    const origin = parent.getBoundingClientRect()
    drag = {
      x: event.clientX - origin.left, y: event.clientY - origin.top, parent,
      viewport: parent.parentElement, pointer: event.pointerId,
      keep: event.ctrlKey || event.metaKey ? checked.value : [],
    }
    window.addEventListener('pointermove', move)
    window.addEventListener('pointerup', commit)
    window.addEventListener('pointercancel', cancelBox)
    window.addEventListener('blur', cancelBox)
  }
  function move(event) {
    if (event.pointerId !== drag.pointer) return
    if (!(event.buttons & 1)) return cancelBox()
    drag.clientX = event.clientX
    drag.clientY = event.clientY
    if (!rectangle.value) {
      const origin = drag.parent.getBoundingClientRect()
      if (Math.hypot(event.clientX - origin.left - drag.x, event.clientY - origin.top - drag.y) < 5) return
      suppressClick = true
      drag.parent.setPointerCapture(event.pointerId)
      drag.parent.addEventListener('lostpointercapture', cancelBox)
      drag.viewport.addEventListener('scroll', draw)
    }
    draw()
    if (frame == null) frame = requestAnimationFrame(scrollEdge)
  }
  function scrollEdge() {
    frame = null
    if (!drag) return
    const { viewport, clientY } = drag
    const bounds = viewport.getBoundingClientRect()
    const top = Math.max(0, bounds.top)
    const bottom = Math.min(window.innerHeight, bounds.bottom)
    const edge = Math.min(48, (bottom - top) / 3)
    const delta = Math.min(0, clientY - top - edge) + Math.max(0, clientY - bottom + edge)
    if (!delta || edge <= 0) return
    const before = viewport.scrollTop
    viewport.scrollTop += Math.sign(delta) * Math.ceil(16 * Math.min(1, Math.abs(delta) / edge))
    if (viewport.scrollTop !== before) {
      draw()
      frame = requestAnimationFrame(scrollEdge)
    }
  }
  function draw() {
    if (!drag) return
    const { x, y, clientX, clientY, parent, keep } = drag
    const origin = parent.getBoundingClientRect()
    // Anchor in content coordinates. Screen coordinates move under a stationary
    // pointer as the viewport scrolls, including wheel and touchpad scrolling.
    const endX = clamp(clientX - origin.left, 0, origin.width)
    const endY = clamp(clientY - origin.top, 0, origin.height)
    const width = Math.abs(endX - x)
    const height = Math.abs(endY - y)
    const left = Math.min(endX, x)
    const top = Math.min(endY, y)
    rectangle.value = {
      left: left + 'px', top: top + 'px',
      width: width + 'px', height: height + 'px',
    }
    const selected = new Set(keep)
    for (const el of parent.querySelectorAll('.wall-tile[data-device]')) {
      if (!el.dataset.device || !el.offsetWidth) continue
      const rect = el.getBoundingClientRect()
      if (rect.left <= origin.left + left + width && origin.left + left <= rect.right &&
          rect.top <= origin.top + top + height && origin.top + top <= rect.bottom)
        selected.add(el.dataset.device)
    }
    preview.value = [...selected]
  }
  watch(members, ids => {
    if (!ids.includes(anchor)) anchor = ''
    if (!ids.includes(highlight.value)) highlight.value = ''
    checked.value = checked.value.filter(id => ids.includes(id))
    cancelBox()
  })
  onScopeDispose(cancelBox)
  return { checked, marked, highlight, checkedHere, otherCount, selectPage, pick, rectangle, startBox, cancelBox }
}
