import { CursorRenderer } from '../../js/ui/cursor-renderer.js'

// Attach only while operating. Passive previews use the host-composited
// pointer position and must not draw a second local cursor on the video.
const renderers = new WeakMap()
function update(el, { value, oldValue }) {
  if (value === oldValue) return
  if (!value) return clear(el)
  if (!renderers.has(el)) renderers.set(el, new CursorRenderer(el))
  renderers.get(el).updateCursor(value)
}
function clear(el) {
  renderers.get(el)?.destroy()
  renderers.delete(el)
}
export const vWallCursor = { mounted: update, updated: update, unmounted: clear }
