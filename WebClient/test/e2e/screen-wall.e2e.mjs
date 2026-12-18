import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'
import { createServer } from 'vite'

let server, browser, base
before(async () => {
  server = await createServer({
    root: fileURLToPath(new URL('../../', import.meta.url)),
    server: { host: '127.0.0.1', port: 0, hmr: false },
  })
  await server.listen()
  base = server.resolvedUrls.local[0]
  const executablePath = process.env.QD_BROWSER_EXECUTABLE || process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE
  browser = await chromium.launch({ headless: true, executablePath })
})
after(async () => {
  await browser?.close()
  await server?.close()
})

// The Vue page still owns video elements, first-frame state, and cleanup.
// Only replace the remote transport with a local, moving test pattern.
function startWallPreview({ deviceId, account, accessCode, onStream, onEndpoint }) {
  if (!account && !accessCode) throw new Error('missing fixture credentials')
  if (account && accessCode) throw new Error('account preview used a cached access code')
  const canvas = document.createElement('canvas')
  canvas.width = window.testPortrait ? 360 : 640
  canvas.height = window.testPortrait ? 640 : 360
  const ctx = canvas.getContext('2d')
  const index = Number(deviceId.slice(-1))
  const color = ['#49cdb3', '#68abff', '#b094ff', '#ffad66', '#edd262'][index - 1]
  let tick = 0
  function paint() {
    ctx.fillStyle = '#101a26'
    ctx.fillRect(0, 0, 640, 360)
    ctx.fillStyle = '#a9bacc'
    ctx.font = '18px sans-serif'
    ctx.fillText('RENDER    /    NODE 0' + index, 34, 44)
    ctx.fillText('GPU', 34, 106)
    ctx.font = 'bold 50px sans-serif'
    ctx.fillStyle = '#f8fbff'
    ctx.fillText(55 + index * 8 + '%', 32, 163)
    ctx.strokeStyle = '#273749'
    for (let i = 0; i < 4; ++i) {
      ctx.beginPath()
      ctx.moveTo(34, 190 + i * 43)
      ctx.lineTo(606, 190 + i * 43)
      ctx.stroke()
    }
    ctx.fillStyle = color
    for (let i = 0; i < 52; ++i) {
      const height = 65 + 27 * Math.sin(i * index * .25) + 18 * Math.cos(i * 1.4 + index)
      ctx.fillRect(34 + i * 11, 319 - height, 7, height)
    }
    ctx.fillRect(555, 32, 10 + tick++ % 5 * 9, 8)
  }
  const stream = canvas.captureStream(5)
  const timer = setInterval(paint, 200)
  paint()
  window.wallStreams.push({ deviceId, track: stream.getVideoTracks()[0] })
  queueMicrotask(() => {
    onStream(stream)
    onEndpoint?.({
      stream, width: canvas.width, height: canvas.height, originX: 0, originY: 0,
      send(event) { window.wallSent.push({ deviceId, event }); return true },
    })
  })
  return () => {
    clearInterval(timer)
    stream.getTracks().forEach(track => track.stop())
  }
}

async function openWall(page, locale, extra = 0, mockStream = true) {
  const names = locale === 'zh-CN'
    ? ['上海 · 渲染工作站 01', '上海 · 渲染工作站 02', '上海 · 渲染工作站 03', '深圳 · 渲染工作站 04']
    : ['Studio 01', 'Studio 02', 'Studio 03', 'Studio 04']
  const devices = names.map((device_name, i) => ({
    device_id: '70000' + (i + 1), device_name, online: i !== 3, logged_in: i !== 3,
    ...(i === 1 ? { access_code: 'obsolete-code' } : {}), os: 'Windows',
  }))
  const favorites = [
    { device_id: '700001', device_name: 'Old saved name', access_password: 'obsolete-password' },
    { device_id: '700004', device_name: 'Duplicate', access_password: 'fixture-password' },
    { device_id: '700005', device_name: 'Studio 05', access_password: 'fixture-password' },
  ]
  for (let i = 0; i < extra; ++i) {
    favorites.push({ device_id: '80000' + i, device_name: 'Test ' + i, access_password: 'test-code' })
  }
  await page.addInitScript(lang => {
    localStorage.setItem('quickdesk_signaling_url', location.origin.replace('http:', 'ws:'))
    localStorage.setItem('quickdesk_lang', lang)
    window.wallStreams = []
    window.wallSent = []
  }, locale)
  await page.route('**/v1/**', route => {
    const path = new URL(route.request().url()).pathname
    const fixtures = {
      '/v1/features': { sms_enabled: false, register_enabled: false },
      '/v1/me/devices': { items: devices },
      '/v1/me/favorites': { items: favorites },
      '/v1/devices/700001/access/capabilities': { version: 2, online: true, host_supported: true },
      '/v1/me/devices/700001/access/connect': {
        session_code: 'QDI1-' + '3'.repeat(26), signal_token: 'fixture-once', invite_role: 'control',
      },
    }
    return path in fixtures ? route.fulfill({ json: fixtures[path] }) : route.abort()
  })
  if (mockStream) await page.route('**/src/utils/wallPreview.js*', route => route.fulfill({
    contentType: 'text/javascript', body: 'export ' + startWallPreview.toString(),
  }))
  await page.goto(base + '#/wall')
  await page.locator('.nav-header').waitFor()
  await page.getByText(locale === 'zh-CN' ? '登录后可' : 'Sign in to add').waitFor()
  assert.equal(await page.getByTestId('wall-add').isVisible(), false)
  await page.evaluate(async () => {
    const { authState } = await import('/src/store/auth.js')
    localStorage.setItem('quickdesk_user_info', JSON.stringify({ id: 7 }))
    localStorage.setItem('quickdesk_user_access_token', 'fixture')
    authState.userInfo = { id: 7, username: 'Studio' }
    authState.isLoggedIn = true
  })
  await page.getByTestId('wall-add').waitFor()
}

async function checkWidth(page) {
  const overflow = await page.evaluate(() =>
    [document.documentElement, ...document.querySelectorAll('.content-area, .wall-picker, .wall-tile')]
      .filter(el => el.scrollWidth > el.clientWidth + 1)
      .map(el => [el.className, el.clientWidth, el.scrollWidth]))
  assert.deepEqual(overflow, [])
}

async function waitForStop(page) {
  await page.waitForFunction(() => wallStreams.length && wallStreams.every(s => s.track.readyState === 'ended'))
}

async function addAll(page, count = 5) {
  await page.getByTestId('wall-add').click()
  const choices = page.locator('.wall-picker input[type=checkbox]')
  await choices.nth(count - 1).waitFor()
  for (let i = 0; i < count; ++i) await choices.nth(i).check()
  await page.getByTestId('wall-submit').click()
}

test('wall focus stays read-only until explicit takeover and Escape releases the original device', async t => {
  const page = await browser.newPage()
  t.after(() => page.close())
  await openWall(page, 'en-US')
  await addAll(page, 2)
  await page.getByTestId('wall-start').click()
  const first = page.locator('[data-device="700001"][data-state="live"] .preview')
  await first.dblclick()
  await page.keyboard.press('a')
  assert.equal(await page.evaluate(() => wallSent.length), 0)
  await page.getByTestId('wall-takeover').click()
  await first.locator('video.operating').waitFor()
  await page.keyboard.down('b')
  await page.keyboard.press('Escape')
  await page.keyboard.up('b')
  await page.keyboard.press('c')
  assert.deepEqual(await page.evaluate(() => wallSent.filter(item => item.event.keyEvent)
    .map(item => [item.deviceId, item.event.keyEvent.pressed])), [['700001', true], ['700001', false]])
  assert.equal(await page.locator('.main').count(), 1)
})

test('group control reviews first, delivers input to selected endpoints only, pauses and exits on Escape', async t => {
  const context = await browser.newContext({ viewport: { width: 1366, height: 854 } })
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(7000)
  const errors = []
  page.on('pageerror', err => errors.push(err.message))
  await openWall(page, 'zh-CN')
  await addAll(page, 3)
  await page.getByTestId('wall-start').click()
  await page.waitForFunction(() => document.querySelectorAll('[data-state="live"]').length === 3)
  for (const id of ['700001', '700003']) await page.locator('.tile-head input[value="' + id + '"]').check()
  const consoleView = page.getByTestId('wall-group-console')
  const start = page.getByTestId('wall-group-start')
  await page.getByTestId('wall-group-control').click()
  await consoleView.locator('video').waitFor()
  await consoleView.locator('video').click()
  await page.keyboard.press('a')
  assert.deepEqual(await page.evaluate(() => wallSent), [], 'review cannot inject input')
  if (process.env.QD_WALL_SCREENSHOTS) {
    await page.mouse.move(0, 0)
    await page.screenshot({ path: join(process.env.QD_WALL_SCREENSHOTS, 'QuickDesk-Web-Group.png') })
  }
  await start.click()
  const pause = page.getByTestId('wall-group-pause')
  await pause.waitFor()
  await consoleView.locator('video').click()
  await page.keyboard.press('a')
  await pause.click()
  const sent = await page.evaluate(() => wallSent)
  assert.deepEqual(sent.filter(s => s.event.keyEvent?.pressed).map(s => s.deviceId), ['700001', '700003'])
  assert.deepEqual(sent.filter(s => s.event.mouseEvent?.buttonDown).map(s => s.deviceId), ['700001', '700003'])
  await page.keyboard.press('b')
  assert.equal(await page.evaluate(() => wallSent.length), sent.length)
  await start.click()
  await pause.waitFor()
  await page.keyboard.press('Escape')
  await consoleView.waitFor({ state: 'hidden' })
  assert.equal(await page.locator('.wall-tile.checked').count(), 2)
  assert.deepEqual(errors, [])
})

test('auto sizing reacts to real stream geometry, free zoom, splitter drag and custom dimensions persist', async t => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 760 } })
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(6500)
  await openWall(page, 'en-US')
  await addAll(page, 3)
  const grid = page.getByTestId('wall-grid')
  const cells = page.locator('.wall-cells')
  assert.equal(await grid.inputValue(), 'auto')
  assert.equal(await cells.getAttribute('data-columns'), '2')
  await page.evaluate(() => { window.testPortrait = true })
  await page.getByTestId('wall-start').click()
  await page.locator('.wall-cells[data-columns="3"]').waitFor()
  assert.equal(await page.locator('video').first().evaluate(el => getComputedStyle(el).objectFit), 'contain')
  await page.setViewportSize({ width: 545, height: 920 })
  await page.locator('.wall-cells[data-columns="2"]').waitFor()
  await page.setViewportSize({ width: 1280, height: 760 })
  await page.locator('.wall-cells[data-columns="3"]').waitFor()
  await page.keyboard.press('Control+-')
  assert.equal(await grid.inputValue(), 'zoom')
  await page.keyboard.press('Control+0')
  assert.equal(await grid.inputValue(), 'auto')
  await cells.hover()
  await page.keyboard.down('Control')
  await page.mouse.wheel(0, -60)
  await page.keyboard.up('Control')
  await page.waitForFunction(() => document.querySelector('[data-testid="wall-grid"]').value === 'zoom')
  await grid.selectOption('custom')
  const dialog = page.getByRole('dialog')
  await dialog.getByRole('spinbutton').nth(0).fill('4')
  await dialog.getByRole('spinbutton').nth(1).fill('3')
  await dialog.locator('button.primary').click()
  assert.equal(await page.locator('.wall-tile:visible').count(), 12)
  const divider = page.locator('.splitter.column').first()
  const before = await divider.boundingBox()
  await page.mouse.move(before.x + 4, before.y + 35)
  await page.mouse.down()
  await page.mouse.move(before.x + 44, before.y + 35, { steps: 4 })
  await page.mouse.up()
  const after = await divider.boundingBox()
  assert.ok(after.x > before.x + 36)
  await page.locator('.nav-items a[href="#/remote"]').click()
  await waitForStop(page)
  await page.locator('.nav-items a[href="#/wall"]').click()
  await divider.waitFor()
  assert.equal(await grid.inputValue(), 'custom')
  await page.waitForFunction(x => Math.abs(document.querySelector('.splitter.column').getBoundingClientRect().x - x) < 2, after.x)
  assert.equal(await page.evaluate(() => wallStreams.length), 3)
})

test('group and page shortcuts, edge scrolling, stable marquee and lost focus cleanup', async t => {
  const context = await browser.newContext({ viewport: { width: 390, height: 810 } })
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(6000)
  await openWall(page, 'en-US', 7)
  await addAll(page, 12)
  await page.getByTestId('wall-grid').selectOption('9')
  await page.keyboard.press('Control+a')
  await page.getByText('Selected 12', { exact: true }).waitFor()
  await page.getByText('3 on other pages').waitFor()
  await page.keyboard.press('Control+Shift+a')
  await page.getByText('Selected 9', { exact: true }).waitFor()
  assert.equal(await page.getByText('3 on other pages').count(), 0)
  await page.keyboard.press('Escape')

  const viewport = page.locator('.wall-surface')
  const preview = page.locator('.wall-tile .preview')
  const first = await preview.first().boundingBox()
  const box = await viewport.boundingBox()
  const position = () => viewport.evaluate(el => el.scrollTop)
  async function stopped() {
    const scroll = await position()
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
    assert.equal(await position(), scroll)
    assert.equal(await page.locator('.marquee').count(), 0)
  }
  await page.mouse.move(first.x + 20, first.y + 30)
  await page.mouse.down()
  await page.mouse.move(first.x + 90, box.y + box.height - 3)
  await page.waitForFunction(() => document.querySelector('.wall-surface').scrollTop > 520)
  assert.equal((await viewport.boundingBox()).y, box.y, 'selection does not move the toolbar')
  assert.ok((await page.locator('.marquee').boundingBox()).y < box.y - 300)
  await page.mouse.up()
  await stopped()
  assert.ok(await page.locator('.wall-tile.checked').count() >= 4)
  assert.equal(await page.locator('.wall-tile input').first().isChecked(), true)
  await preview.last().scrollIntoViewIfNeeded()
  const last = await preview.last().boundingBox()
  const bottom = await position()
  const top = (await viewport.boundingBox()).y
  await page.mouse.move(last.x + 20, last.y + 28)
  await page.mouse.down()
  await page.mouse.move(last.x + 90, top + 2)
  await page.waitForFunction(before => document.querySelector('.wall-surface').scrollTop < before - 140, bottom)
  await page.evaluate(() => window.dispatchEvent(new Event('blur')))
  await stopped()
  await page.mouse.up()
  assert.equal(await page.locator('.wall-tile input').first().isChecked(), true, 'blur cancels the uncommitted box')
})

test('selection, locked positions, focus strip, immersion and automatic pause on a new incident', async t => {
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 } })
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(6500)
  await page.clock.install()
  await openWall(page, 'en-US')
  await addAll(page)
  await page.getByTestId('wall-grid').selectOption('4')
  const tile = id => page.locator('.wall-tile[data-device="' + id + '"]')
  const preview = id => tile(id).locator('.preview')
  const button = name => page.getByRole('button', { name, exact: true })
  const selected = () => page.locator('.wall-tile.checked').count()
  const select = action => page.getByTestId('wall-selection').selectOption(action)
  await preview('700001').click({ modifiers: ['Control'], position: { x: 32, y: 28 } })
  await preview('700003').click({ modifiers: ['Shift'], position: { x: 32, y: 28 } })
  assert.equal(await selected(), 3)
  await select('invert')
  assert.equal(await selected(), 1)
  await page.getByText('1 on other pages').waitFor()
  await select('online')
  assert.equal(await selected(), 3)
  await select('all')
  await page.getByText('Selected 5', { exact: true }).waitFor()
  await select('clear')
  const left = await preview('700001').boundingBox()
  const right = await preview('700002').boundingBox()
  await page.mouse.move(left.x + 8, left.y + 24)
  await page.mouse.down()
  await page.mouse.move(right.x + 20, right.y + 50, { steps: 4 })
  await page.mouse.up()
  assert.equal(await selected(), 2)
  await page.keyboard.press('Escape')
  await tile('700001').locator('.more').click()
  await button('Lock position').click()
  await tile('700001').locator('.more').click()
  assert.equal(await button('Remove from wall').isDisabled(), true)
  await page.keyboard.press('Escape')
  await preview('700001').dblclick({ position: { x: 30, y: 28 } })
  await page.getByTestId('wall-pin-focus').click()
  await preview('700002').click()
  assert.equal(await page.locator('.wall-tile.main').getAttribute('data-device'), '700001')
  await page.getByTestId('wall-pin-focus').click()
  await preview('700002').click()
  assert.equal(await page.locator('.wall-tile.main').getAttribute('data-device'), '700002')
  await page.getByTestId('wall-dock').selectOption('bottom')
  assert.equal(await page.locator('.splitter.row').count(), 1)
  await page.keyboard.press('Escape')
  await page.getByTestId('wall-immersive').click()
  await page.mouse.move(500, 400)
  await page.clock.fastForward(3000)
  await page.locator('.screen-wall.immersive:not(.revealed)').waitFor()
  assert.equal(await page.locator('.tile-head input').count(), 0)
  await page.mouse.move(510, 390)
  await page.locator('.screen-wall.immersive.revealed').waitFor()
  await page.keyboard.press('Escape')
  await page.getByTestId('wall-settings').click()
  await page.getByRole('spinbutton').fill('5')
  await button('Done').click()
  await button('Auto page · 5 s').click()
  await page.clock.fastForward(5100)
  await tile('700005').waitFor()
  await page.evaluate(async () => {
    const { userSync } = await import('/src/api/userSync.js')
    const devices = Array.from({ length: 4 }, (_, i) => ({ device_id: '70000' + (i + 1), online: i === 1 || i === 2, logged_in: i === 1 || i === 2 }))
    userSync.dispatchEvent(new CustomEvent('devices-changed', { detail: { devices } }))
  })
  await button('Auto page · 5 s').waitFor()
  await page.locator('.highlight[data-device="700001"][data-state="offline"]').waitFor()
  await page.getByTestId('wall-incidents').click()
  const issues = page.getByRole('dialog')
  assert.equal(await issues.locator('.wall-picker strong').count(), 2)
  await issues.getByRole('button', { name: /700004/ }).click()
  await page.locator('.highlight[data-device="700004"]').waitFor()
})

test('wall groups, rotation, search, slot editing and explicit control transfer', async t => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 } })
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(8000)
  await page.clock.install()
  const errors = []
  page.on('pageerror', err => errors.push(err.message))
  await openWall(page, 'en-US')
  const button = name => page.getByRole('button', { name, exact: true })
  const groups = page.locator('select.groups')
  const dialog = page.getByRole('dialog')
  const tile = id => page.locator('.wall-tile[data-device="' + id + '"]')
  const currentGroup = () => groups.locator('option:checked').innerText()
  const visibleIds = () => page.locator('.wall-tile:visible').evaluateAll(els => els.map(el => el.dataset.device))
  async function changeGroup(action, name) {
    await button('Manage groups').click()
    await button(action).click()
    await dialog.getByRole('textbox').fill(name)
    await dialog.locator('button.primary').click()
    assert.equal(await currentGroup(), name)
  }
  await changeGroup('New group', 'Lab')
  await page.getByTestId('wall-add').click()
  const choices = page.locator('.wall-picker input[type=checkbox]')
  await choices.nth(4).waitFor()
  for (const choice of await choices.all()) await choice.check()
  await page.getByTestId('wall-submit').click()
  await page.getByTestId('wall-grid').selectOption('4')
  await changeGroup('Save as group', 'Copy')
  await changeGroup('Rename group', 'Night shift')
  assert.deepEqual(await groups.locator('option').allTextContents(), ['Default wall', 'Lab', 'Night shift'])

  await button('Auto page · 10 s').click()
  await page.clock.fastForward(10_100)
  await tile('700005').waitFor()
  await tile('700005').locator('.device-name').click()
  await button('Auto page · 10 s').waitFor()
  await page.clock.fastForward(10_100)
  assert.equal(await tile('700005').isVisible(), true)
  assert.equal(await page.evaluate(() => wallStreams.length), 0, 'rotation never starts connections')
  await button('Find in group').click()
  await dialog.getByRole('searchbox').fill('700001')
  await dialog.getByRole('searchbox').press('Enter')
  await page.locator('.highlight[data-device="700001"]').waitFor()

  await tile('700001').locator('.more').click()
  await dialog.getByRole('combobox').selectOption('2')
  assert.deepEqual(await visibleIds(), ['700003', '700002', '700001', '700004'])
  await tile('700002').locator('.more').click()
  await button('Remove from wall').click()
  assert.deepEqual(await visibleIds(), ['700003', '', '700001', '700004'])
  await page.getByTestId('wall-add').click()
  await choices.first().waitFor()
  assert.equal(await choices.count(), 1)
  assert.equal(await choices.first().inputValue(), '700002', 'removed device stays in the catalog')
  await page.keyboard.press('Escape')

  // Keep the actual verification call and launcher. No remote page scripts or
  // signaling requests run in the popup.
  const verified = []
  page.on('request', req => {
    if (/access-code:verify|access\/connect/.test(req.url())) {
      verified.push([new URL(req.url()).pathname, req.postDataJSON()])
    }
  })
  await context.route('**/remote.html*', route => route.fulfill({ contentType: 'text/html', body: '<main>Fixture</main>' }))
  await tile('700001').locator('.preview button').click()
  await tile('700001').locator('video').waitFor()
  assert.equal(verified.length, 0)
  await tile('700001').locator('.more').click()
  const popupReady = page.waitForEvent('popup')
  await dialog.getByRole('button', { name: 'Open control' }).click()
  const popup = await popupReady
  await popup.getByText('Fixture').waitFor()
  assert.deepEqual(verified, [['/v1/me/devices/700001/access/connect', { role: 'control' }]])
  const url = new URL(popup.url())
  assert.equal(url.searchParams.get('device'), '700001')
  assert.equal(url.searchParams.get('st'), null)
  assert.ok(!url.href.includes('fixture-once'))
  assert.doesNotMatch(url.href, /fixture-code|access_code/)
  assert.doesNotMatch(await page.evaluate(() => JSON.stringify(localStorage)), /fixture-code|fixture-once/)
  const key = 'quickdesk_remote_handoff__' + url.searchParams.get('ref')
  const handoff = await popup.evaluate(key => JSON.parse(sessionStorage.getItem(key)), key)
  assert.equal(handoff.signal_token, 'fixture-once')
  assert.equal(handoff.access_code, 'QDI1-' + '3'.repeat(26))
  assert.equal(handoff.access_source, 'grant')
  assert.equal(await page.evaluate(key => sessionStorage.getItem(key), key), null)
  await popup.close()
  await groups.selectOption({ label: 'Lab' })
  await waitForStop(page)
  assert.deepEqual(await visibleIds(), ['700001', '700002', '700003', '700004'], 'copy edits are independent')
  await groups.selectOption({ label: 'Night shift' })
  await button('Manage groups').click()
  await button('Delete group').click()
  await dialog.locator('button.danger').click()
  assert.deepEqual(await groups.locator('option').allTextContents(), ['Default wall', 'Lab'])
  assert.equal(await currentGroup(), 'Default wall')
  assert.deepEqual(errors, [])
})

for (const [locale, width, height] of [
  ['zh-CN', 1366, 854], ['zh-CN', 390, 844], ['en-US', 1024, 768], ['en-US', 320, 740],
]) {
  test(`screen wall ${locale} ${width}×${height}`, async t => {
    const mobile = width <= 600
    const context = await browser.newContext({ viewport: { width, height }, hasTouch: mobile, isMobile: mobile })
    t.after(() => context.close())
    const page = await context.newPage()
    page.setDefaultTimeout(8000)
    const errors = []
    page.on('pageerror', err => errors.push(err.message))
    const control = name => page.getByTestId('wall-' + name)
    const tiles = page.locator('.wall-tile:visible:not([data-device=""])')
    const first = page.locator('.wall-tile[data-device="700001"]')
    await openWall(page, locale)
    await checkWidth(page)
    await control('add').click()
    const choices = page.locator('.wall-picker input[type=checkbox]')
    await choices.nth(4).waitFor()
    assert.equal(await choices.count(), 5)
    await checkWidth(page)
    for (const choice of await choices.all()) await choice.check()
    await control('submit').click()
    await first.waitFor()
    await control('grid').selectOption('4')
    assert.equal(await tiles.count(), 4)
    await control('next').click()
    await page.getByRole('button', { name: locale === 'zh-CN' ? '隐藏空位' : 'Hide empty slots' }).click()
    assert.equal(await page.locator('.wall-tile:visible').count(), 1)
    assert.equal(await tiles.count(), 1)
    assert.equal(await tiles.first().getAttribute('data-device'), '700005')
    assert.equal(await control('add').count(), 1)
    await control('prev').click()
    for (const size of ['6', '9']) {
      await control('grid').selectOption(size)
      assert.equal(await tiles.count(), 5)
      assert.equal(await control('next').isVisible(), false)
      await checkWidth(page)
    }
    await control('grid').selectOption('4')
    const checkbox = first.locator('input[type=checkbox]')
    await checkbox.check()
    await checkWidth(page)
    await control('next').click()
    await page.getByText(locale === 'zh-CN' ? '其他页 1 台' : '1 on other pages').waitFor()
    await control('prev').click()
    assert.equal(await checkbox.isChecked(), true)
    await checkbox.uncheck()
    await control('start').click()
    // Chromium can pause autoplay outside the viewport even with a decoded first frame.
    await page.waitForFunction(() =>
      [...document.querySelectorAll('.wall-tile[data-state="live"] video')].filter(v => v.videoWidth > 0 && v.srcObject.active).length === 4)
    await page.waitForFunction(() => !document.querySelector('.wall-tile video').paused)
    assert.equal(await page.locator('.wall-tile video:visible').count(), 3)
    const started = await page.evaluate(() => wallStreams.map(s => s.deviceId))
    assert.deepEqual(started.sort(), ['700001', '700002', '700003', '700005'],
      'connect the entire group, skipping known offline devices')
    await checkWidth(page)
    if (process.env.QD_WALL_SCREENSHOTS && locale === 'zh-CN') {
      await page.mouse.move(0, 0)
      await page.locator('.content-area').evaluate(el => el.scrollTop = 0)
      await page.screenshot({ path: join(process.env.QD_WALL_SCREENSHOTS,
        mobile ? 'QuickDesk-Web-Mobile.png' : 'QuickDesk-Web.png') })
      if (!mobile) {
        await control('grid').selectOption('auto')
        await page.waitForFunction(() => [...document.querySelectorAll('video')].every(el => !el.paused))
        await page.screenshot({ path: join(process.env.QD_WALL_SCREENSHOTS, 'QuickDesk-Web-Auto.png') })
        await control('grid').selectOption('4')
      }
    }
    await control('next').click()
    const lastVideo = page.locator('.wall-tile[data-device="700005"] video')
    await lastVideo.scrollIntoViewIfNeeded()
    await page.waitForFunction(() => !document.querySelector('.wall-tile[data-device="700005"] video').paused)
    await control('prev').click()
    assert.equal(await page.evaluate(() => wallStreams.length), started.length, 'paging reuses the same streams')
    await first.locator('.preview').dblclick()
    assert.equal(await page.locator('.main[data-device="700001"]').count(), 1)
    assert.ok(await page.locator('.thumb:visible').count() > 0)
    if (process.env.QD_WALL_SCREENSHOTS && locale === 'zh-CN') {
      await page.mouse.move(0, 0)
      await first.locator('video').waitFor()
      await page.screenshot({ path: join(process.env.QD_WALL_SCREENSHOTS,
        mobile ? 'QuickDesk-Web-Mobile-Focus.png' : 'QuickDesk-Web-Focus.png') })
    }
    await page.keyboard.press('Escape')
    assert.equal(await tiles.count(), 4)
    await control('stop').click()
    await waitForStop(page)
    await control('start').click()
    await page.waitForFunction(() => wallStreams.some(s => s.track.readyState === 'live'))
    await page.locator('.nav-items a[href="#/remote"]').click()
    await waitForStop(page)
    const attempts = await page.evaluate(() => wallStreams.length)
    await page.locator('.nav-items a[href="#/wall"]').click()
    await first.waitFor()
    await control('start').waitFor()
    assert.equal(await page.evaluate(() => wallStreams.length), attempts, 'no automatic reconnect')
    assert.equal(await control('grid').inputValue(), '4')
    const saved = await page.evaluate(() => JSON.stringify([localStorage, sessionStorage]))
    assert.match(saved, /700005/)
    assert.doesNotMatch(saved, /access_code|accessCode|access_password|fixture-code|fixture-password/)
    await control('start').click()
    await page.waitForFunction(() => wallStreams.some(s => s.track.readyState === 'live'))
    await page.evaluate(() => {
      localStorage.removeItem('quickdesk_user_info')
      window.dispatchEvent(new StorageEvent('storage', { key: 'quickdesk_user_info' }))
    })
    await waitForStop(page)
    assert.equal(await tiles.count(), 0)
    assert.deepEqual(errors, [])
  })
}

test('large batches require explicit confirmation and keep all 36 streams across 4×4 and 6×6 layouts', async t => {
  const context = await browser.newContext({ viewport: { width: 1680, height: 1050 } })
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(8000)
  await openWall(page, 'en-US', 32)
  await page.getByTestId('wall-add').click()
  const choices = page.locator('.wall-picker input[type=checkbox]')
  await choices.nth(36).waitFor()
  for (const choice of await choices.all()) await choice.check()
  await page.getByTestId('wall-submit').click()
  await page.getByTestId('wall-grid').selectOption('16')
  await page.getByTestId('wall-start').click()
  const dialog = page.getByRole('dialog')
  assert.equal(await dialog.locator('.wall-picker p').count(), 36)
  assert.equal(await page.evaluate(() => wallStreams.length), 0)
  await dialog.getByRole('button', { name: 'Cancel' }).click()
  assert.equal(await page.evaluate(() => wallStreams.length), 0)
  await page.getByTestId('wall-start').click()
  await dialog.locator('button.primary').click()
  await page.waitForFunction(() => wallStreams.length === 36 && document.querySelectorAll('[data-state="live"]').length === 36)
  assert.equal(await page.locator('.wall-tile:visible').count(), 16)
  await page.getByTestId('wall-grid').selectOption('36')
  assert.equal(await page.locator('.wall-tile:visible').count(), 36)
  assert.equal(await page.locator('.wall-cells').getAttribute('data-columns'), '6')
  assert.equal(await page.locator('.wall-cells').getAttribute('data-rows'), '6')
  await checkWidth(page)
  await page.locator('.wall-tile[data-device="700001"] input').check()
  await page.getByRole('button', { name: 'Stop selected (1)' }).click()
  const live = await page.evaluate(() => wallStreams.filter(s => s.track.readyState === 'live').map(s => s.deviceId))
  assert.equal(live.length, 35)
  assert.ok(!live.includes('700001'))
})

// The page and wallPreview use their real protobuf, layout and video paths.
// Only the RTC peer and HTTP/ICE responses are fixtures.
class DualScreenPeer extends EventTarget {
  decode(kind, detail) { this.dispatchEvent(new CustomEvent(kind, { detail })) }
  async connect() {
    this.streams = []
    window.controlPackets = []
    const control = Object.assign(new EventTarget(), {
      label: 'control', readyState: 'open', send: bytes => window.controlPackets.push(bytes),
    })
    this.decode('datachannel', { channel: control })
    this.decode('datachannel', { channel: { label: 'event', readyState: 'open', send() {} } })
    const bytes = Uint8Array.of(82, 20, 10, 7, 10, 1, 65, 32, 120, 40, 90, 10, 9, 10, 1, 66, 16, 120, 32, 105, 40, 75)
    control.dispatchEvent(new MessageEvent('message', { data: bytes.buffer }))
    for (const id of ['A', 'B']) {
      const canvas = document.createElement('canvas')
      canvas.width = id === 'A' ? 480 : 320
      canvas.height = 270
      const ctx = canvas.getContext('2d')
      ctx.fillStyle = id === 'A' ? 'red' : 'blue'
      const stream = canvas.captureStream(5)
      const timer = setInterval(() => ctx.fillRect(0, 0, canvas.width, canvas.height), 180)
      this.streams.push({ stream, timer })
      this.decode('track', { track: stream.getVideoTracks()[0], streams: [{ id }] })
    }
  }
  disconnect() {
    for (const { stream, timer } of this.streams || []) {
      clearInterval(timer)
      stream.getTracks().forEach(track => track.stop())
    }
  }
}

test('monitor selection replaces video elements and sends only preview bounds with real control packets', async t => {
  const context = await browser.newContext({ viewport: { width: 1280, height: 820 }, deviceScaleFactor: 2 })
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(8000)
  const errors = []
  page.on('pageerror', err => errors.push(err.message))
  await page.route('**/js/protocol/session.js*', route => route.fulfill({
    contentType: 'text/javascript',
    body: 'export const SessionState = {}; export const Session = ' + DualScreenPeer.toString(),
  }))
  await openWall(page, 'en-US', 0, false)
  await page.route('**/v1/ice-config', route => route.fulfill({ json: { ice_servers: [] } }))
  await addAll(page, 1)
  await page.getByTestId('wall-start').click()
  const selector = page.locator('.tile-head select')
  const video = page.locator('.wall-tile video')
  await video.waitFor()
  assert.equal(await selector.inputValue(), 'A')
  const original = await video.elementHandle()
  assert.equal(await video.evaluate(el => el.videoWidth), 480)
  await selector.selectOption('B')
  await page.waitForFunction(() => document.querySelector('.wall-tile[data-state="live"] video')?.videoWidth === 320)
  assert.equal(await original.evaluate(el => el.isConnected), false)
  await selector.selectOption('A')
  await page.waitForFunction(() => document.querySelector('.wall-tile[data-state="live"] video')?.videoWidth === 480)
  const packets = await page.evaluate(async () => {
    const { decodeControlMessage } = await import('/js/protocol/protobuf-messages.js')
    return controlPackets.map(decodeControlMessage)
  })
  assert.equal(packets.some(msg => msg.clientResolution), false)
  const controls = packets.filter(packet => packet.videoControl).map(packet => packet.videoControl)
  assert.ok(controls.some(item => item.previewStreamId === 'B' && item.previewMaxWidth > 1024))
  assert.equal(controls.at(-1).previewStreamId, 'A')
  assert.deepEqual(errors, [])
})

test('actual preview client handles a rejected code without automatically retrying', async t => {
  const context = await browser.newContext()
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(8000)
  const requests = []
  await openWall(page, 'en-US', 0, false)
  await page.route('**/v1/devices/*/access-code:verify', route => {
    requests.push(route.request().postDataJSON().code)
    return route.fulfill({ status: 403, json: { code: 'INVALID_CODE' } })
  })
  await page.getByTestId('wall-add').click()
  await page.locator('.wall-picker input[value="700005"]').check()
  await page.getByTestId('wall-submit').click()
  await page.getByTestId('wall-start').click()
  const enter = page.getByRole('button', { name: 'Enter access code', exact: true })
  await enter.click()
  const password = page.locator('dialog input[type=password]')
  await password.fill('local-fixture-only')
  await password.press('Enter')
  await enter.click()
  assert.equal(await password.inputValue(), '')
  assert.deepEqual(requests, ['fixture-password', 'local-fixture-only'])
  assert.doesNotMatch(await page.evaluate(() => JSON.stringify([sessionStorage, localStorage])), /local-fixture-only/)
  assert.equal(await page.getByTestId('wall-start').count(), 0)
})
