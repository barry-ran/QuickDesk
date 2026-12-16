import { KeyboardHandler } from '../../js/input/keyboard-handler.js'
import { MouseHandler } from '../../js/input/mouse-handler.js'

// Snapshot both the channel identity and its display geometry. Reconnecting the
// same device ID must never authorize the replacement connection.
export function reviewMember(id, endpoint) {
  const session = endpoint(id)
  if (!session) return null
  const { stream, width, height, originX, originY } = session
  const track = stream?.getVideoTracks?.()[0]
  if (!track || track.readyState !== 'live' || track.muted || !track.enabled ||
      ![width, height, originX, originY].every(Number.isSafeInteger) ||
      width < 1 || height < 1 || typeof session.send !== 'function') return null
  return { id, session, stream, track, width, height, originX, originY }
}

export function matchesReview(rows, endpoint, single = false) {
  if ((single ? rows.length !== 1 : rows.length < 2) || rows.some(row => !row?.session || !row.id) ||
      new Set(rows.map(row => row.id)).size !== rows.length ||
      new Set(rows.map(row => row.session)).size !== rows.length) return false
  return rows.every(row => {
    const now = reviewMember(row.id, endpoint)
    return now && row.session === now.session && row.stream === now.stream && row.track === now.track &&
      row.width === now.width && row.height === now.height &&
      row.originX === now.originX && row.originY === now.originY
  })
}

function coordinate(value, from, size, to, extent) {
  const relative = (value - from) / Math.max(1, size - 1)
  return to + Math.round(Math.max(0, Math.min(1, relative)) * (extent - 1))
}

// Invoked only by the explicit Start / Resume action. MouseHandler handles the
// letterbox on the local video. Normalize its desktop coordinates for each peer.
export function startGroupInput(video, rows, sourceId, endpoint, onStop, single = false) {
  const source = rows.find(row => row?.id === sourceId)
  const width = video.videoWidth
  const height = video.videoHeight
  const targets = rows.map(row => ({ row, keys: new Set(), buttons: new Set() }))
  const events = new AbortController()
  let active = true

  function audit() {
    if (!active) return false
    if (!source || source.stream !== video.srcObject || !width || !height ||
        video.videoWidth !== width || video.videoHeight !== height || !matchesReview(rows, endpoint, single)) {
      stop('changed')
    } else if (document.hidden || !document.hasFocus() || document.activeElement !== video ||
               video.paused || video.readyState < 2) {
      stop('paused')
    }
    return active
  }

  function send(row, event) {
    try { return row.session.send(event) === true } catch { return false }
  }

  function forward(input, isMouse) {
    if (!audit()) return
    if (isMouse && (!Number.isFinite(input.x) || !Number.isFinite(input.y))) return
    const code = isMouse ? input.button : input.usbKeycode
    const down = isMouse ? input.buttonDown : input.pressed
    if (down !== undefined && !code) return
    for (const { row, buttons, keys } of targets) {
      if (!active) return
      const held = isMouse ? buttons : keys
      if (down === false && !held.has(code)) continue
      const event = isMouse ? { mouseEvent: {
        ...input,
        x: coordinate(input.x, source.originX, source.width, row.originX, row.width),
        y: coordinate(input.y, source.originY, source.height, row.originY, row.height),
      } } : { keyEvent: input }
      if (down) held.add(code)
      if (!send(row, event)) return stop('changed')
      if (down === false) held.delete(code)
    }
  }
  const keyboard = new KeyboardHandler(video, { sendKeyEvent: e => forward(e, false) })
  const mouse = new MouseHandler(video, { sendMouseEvent: e => forward(e, true) })

  function stop(reason = 'paused') {
    if (!active) return
    active = false
    events.abort()
    mouse.disable()
    keyboard.disable()
    // Release only to the original recipients, even on partial send failure.
    // Omitting coordinates keeps each pointer in place at the end of a drag.
    for (const { row, buttons, keys } of targets) {
      for (const button of buttons) send(row, { mouseEvent: { button, buttonDown: false } })
      for (const usbKeycode of [...keys].reverse()) send(row, { keyEvent: { usbKeycode, pressed: false } })
    }
    onStop(reason)
  }

  if (!audit()) return null
  const options = { signal: events.signal }
  const pause = () => stop()
  for (const event of ['blur', 'pagehide', 'pointercancel']) window.addEventListener(event, pause, options)
  document.addEventListener('visibilitychange', pause, options)
  document.addEventListener('fullscreenchange', pause, options)
  for (const event of ['blur', 'waiting', 'pause']) video.addEventListener(event, pause, options)
  video.addEventListener('resize', audit, options)
  for (const { track } of rows) {
    track.addEventListener('ended', () => stop('changed'), options)
    track.addEventListener('mute', pause, options)
  }
  window.addEventListener('keydown', event => {
    if (event.key !== 'Escape') return
    event.preventDefault()
    event.stopImmediatePropagation()
    stop('exit')
  }, { capture: true, signal: events.signal })
  // MouseHandler ignores the black bars. A release there or outside the video
  // must still release all held buttons instead of leaving a remote drag active.
  window.addEventListener('mouseup', event => {
    // DOM buttons 0..4 correspond to MouseButton 1..5. Do not interrupt a
    // legitimate second button that remains down after the first is released.
    if (targets.some(target => target.buttons.has(event.button + 1))) stop()
  }, options)
  mouse.setRemoteDisplay(source.width, source.height, source.originX, source.originY)
  mouse.enable()
  keyboard.enable()
  return { stop, audit }
}
