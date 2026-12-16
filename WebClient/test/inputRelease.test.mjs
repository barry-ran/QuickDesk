import test from 'node:test'
import assert from 'node:assert/strict'
import { JSDOM } from 'jsdom'
import { MouseHandler } from '../js/input/mouse-handler.js'
import { KeyboardHandler } from '../js/input/keyboard-handler.js'

test('only remote presses are released once on letterbox, outside, blur, cancel and display changes', () => {
  const { window } = new JSDOM('<video tabindex="0"></video>')
  globalThis.document = window.document
  const video = document.querySelector('video')
  video.getBoundingClientRect = () => ({ left: 0, top: 0, width: 200, height: 200 })
  const clicks = [], keys = []
  const mouse = new MouseHandler(video, { sendMouseEvent: e => clicks.push(e) })
  const keyboard = new KeyboardHandler(video, { sendKeyEvent: e => keys.push(e) })
  mouse.setRemoteDisplay(200, 100)
  mouse.enable()
  keyboard.enable()
  const button = (type, y = 100, target = video) => target.dispatchEvent(
    new window.MouseEvent(type, { clientX: 100, clientY: y, bubbles: true }))
  button('mousedown', 10)
  button('mouseup')
  assert.equal(clicks.length, 0)
  for (const end of [() => button('mouseup', 0), () => button('mouseup', 220, document.body),
    () => window.dispatchEvent(new window.Event('pointercancel')),
    () => mouse.setRemoteDisplay(200, 100, -200), () => mouse.disable()]) {
    button('mousedown')
    video.dispatchEvent(new window.KeyboardEvent('keydown', { code: 'ShiftLeft' }))
    end()
    window.dispatchEvent(new window.Event('blur'))
    button('mouseup')
    assert.deepEqual(clicks.splice(0).map(e => e.buttonDown), [true, false])
    assert.deepEqual(keys.splice(0).map(e => e.pressed), [true, false])
  }
  keyboard.disable()
  window.close()
})
