import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'
import { JSDOM } from 'jsdom'
import { matchesReview, reviewMember, startGroupInput } from '../src/utils/wallGroupInput.js'

const dom = new JSDOM('<main></main>', { url: 'https://localhost', pretendToBeVisual: true })
const { window } = dom
const { document, KeyboardEvent, MouseEvent } = window
Object.assign(globalThis, { window, document, AbortController: window.AbortController,
  Element: window.Element, SVGElement: window.SVGElement })
window.HTMLDialogElement.prototype.showModal ??= function () { this.open = true }
window.HTMLDialogElement.prototype.close ??= function () { this.open = false }
Object.defineProperties(window.HTMLVideoElement.prototype, {
  srcObject: { writable: true, value: null },
  videoWidth: { value: 1280 }, videoHeight: { value: 720 },
  readyState: { value: 4 }, paused: { value: false },
})
const click = (video, type, x = 640, y = 450) =>
  video.dispatchEvent(new MouseEvent(type, { clientX: x, clientY: y, button: 0, bubbles: true }))
const key = (video, code = 'KeyA') =>
  video.dispatchEvent(new KeyboardEvent('keydown', { code, key: code, bubbles: true, cancelable: true }))

function session(width, height, originX, originY) {
  const track = Object.assign(new window.EventTarget(), { readyState: 'live', enabled: true, muted: false })
  return {
    width, height, originX, originY, events: [], stream: { getVideoTracks: () => [track] },
    send(event) { this.events.push(event); return true },
  }
}
function setup() {
  const a = session(1280, 720, -1280, 50)
  const b = session(1920, 1080, 100, -1200)
  const sessions = new Map([['A', a], ['B', b]])
  const endpoint = id => sessions.get(id)
  const rows = ['A', 'B'].map(id => reviewMember(id, endpoint))
  const video = document.createElement('video')
  video.tabIndex = -1
  video.srcObject = a.stream
  video.getBoundingClientRect = () => ({ left: 0, top: 0, width: 1280, height: 900 })
  document.body.append(video)
  video.focus()
  const stops = []
  const begin = () => startGroupInput(video, rows, 'A', endpoint, reason => stops.push(reason))
  return { a, b, sessions, endpoint, rows, video, stops, begin }
}

test('read-only review, letterbox and signed origin mapping, drag and modifier release', () => {
  const { a, b, video, begin, stops } = setup()
  click(video, 'mousedown')
  key(video)
  assert.equal(a.events.length + b.events.length, 0)
  const input = begin()
  click(video, 'mousedown', 100, 0)
  assert.equal(a.events.length + b.events.length, 0)
  click(video, 'mousedown', 1280, 810)
  assert.deepEqual(a.events[0].mouseEvent, { x: -1, y: 769, button: 1, buttonDown: true })
  assert.deepEqual(b.events[0].mouseEvent, { x: 2019, y: -121, button: 1, buttonDown: true })
  key(video, 'ShiftLeft')
  click(video, 'mouseup', 100, 0)
  assert.deepEqual(stops, ['paused'])
  for (const device of [a, b]) {
    assert.deepEqual(device.events.at(-2).mouseEvent, { button: 1, buttonDown: false })
    assert.deepEqual(device.events.at(-1).keyEvent, { usbKeycode: 0x700e1, pressed: false })
  }
  key(video)
  input.stop()
  assert.equal(a.events.length, 4)
})

test('a missing, duplicated or muted member cannot be armed', () => {
  const { rows, endpoint, b, begin, stops } = setup()
  assert.equal(matchesReview([rows[0], null], endpoint), false)
  assert.equal(matchesReview([rows[0], rows[0]], endpoint), false)
  b.stream.getVideoTracks()[0].muted = true
  assert.equal(begin(), null)
  assert.deepEqual(stops, ['changed'])
})

test('geometry changes, track replacement and same-ID reconnection never inherit consent', () => {
  for (const change of [
    ({ b }) => { b.width++ },
    ({ b }) => { b.originX-- },
    ({ b }) => { b.stream = session(1920, 1080, 100, -1200).stream },
    ({ sessions }) => { sessions.set('B', session(1920, 1080, 100, -1200)) },
  ]) {
    const state = setup()
    const { a, b, sessions, endpoint, rows, video, stops, begin } = state
    begin()
    key(video)
    change(state)
    key(video, 'KeyB')
    assert.deepEqual(stops, ['changed'])
    assert.deepEqual(a.events.map(e => e.keyEvent.pressed), [true, false])
    assert.deepEqual(b.events, a.events)
    if (sessions.get('B') !== b) assert.equal(sessions.get('B').events.length, 0)
    assert.equal(matchesReview(rows, endpoint), false)
    assert.equal(begin(), null)
  }
})

test('blur, emergency escape and partial transmission failure release held input', () => {
  const { a, b, video, stops, begin } = setup()
  begin()
  key(video)
  window.dispatchEvent(new window.Event('blur'))
  key(video)
  assert.equal(a.events.length, 2)
  begin()
  key(video)
  key(video, 'Escape')
  assert.equal(a.events.length, 4)
  assert.deepEqual(a.events, b.events)
  b.send = () => false
  begin()
  key(video)
  assert.deepEqual(stops, ['paused', 'exit', 'changed'])
  assert.deepEqual(a.events.map(e => e.keyEvent.pressed), [true, false, true, false, true, false])
})

test('Vue console requires confirmation, switching source pauses, and changing selection closes', async () => {
  const { createApp, h, nextTick, ref } = await import('vue')
  const { createI18n } = await import('vue-i18n')
  const { compileScript, parse } = await import('vue/compiler-sfc')
  const source = await readFile(new URL('../src/components/WallGroupControl.vue', import.meta.url), 'utf8')
  const { descriptor } = parse(source)
  const script = compileScript(descriptor, { id: 'group-input', inlineTemplate: true }).content
    .replace(/from (['"])(.*?)\1/g, (_, quote, name) =>
      'from ' + JSON.stringify(name.startsWith('.') ? new URL('../src/components/' + name, import.meta.url).href : import.meta.resolve(name)))
  const { default: component } = await import('data:text/javascript;base64,' + Buffer.from(script).toString('base64'))
  const { a, b, endpoint } = setup()
  const ids = ref(['A', 'B'])
  const controlTargets = []
  const app = createApp(() => h(component, {
    ids: ids.value, sessions: { endpoint, setControlTargets: (list, id) => controlTargets.push([list, id]) },
    catalog: new Map(), groupId: 0, focusId: '', scope: 'user',
  }))
  app.use(createI18n({ legacy: false, locale: 'en' }))
  app.mount('main')
  const get = selector => document.querySelector('main ' + selector)
  const action = id => get('[data-testid="wall-group-' + id + '"]').click()
  try {
    action('control')
    await nextTick()
    const video = get('video')
    assert.equal(video.srcObject, a.stream)
    video.dispatchEvent(new window.Event('loadeddata'))
    await nextTick()
    key(video)
    assert.equal(a.events.length, 0)
    action('start')
    await nextTick()
    key(video)
    get('aside button').click()
    await nextTick()
    assert.deepEqual(a.events.map(e => e.keyEvent.pressed), [true, false])
    const switched = get('video')
    assert.equal(switched.srcObject, b.stream)
    switched.dispatchEvent(new window.Event('loadeddata'))
    await nextTick()
    key(switched)
    assert.equal(a.events.length, 2)
    action('start')
    key(switched)
    ids.value = ['B']
    await nextTick()
    assert.equal(get('dialog').open, false)
    assert.equal(a.events.length, 4)
    assert.deepEqual(a.events, b.events)
    assert.deepEqual(controlTargets, [[['A', 'B'], 'A'], [['A', 'B'], 'B'], [[], '']])
  } finally {
    app.unmount()
    dom.window.close()
  }
})
