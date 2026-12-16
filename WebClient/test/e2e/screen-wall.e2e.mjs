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
function startWallPreview({ deviceId, accessCode, onStream }) {
  if (!accessCode) throw new Error('missing fixture credentials')
  const canvas = document.createElement('canvas')
  canvas.width = 640
  canvas.height = 360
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
  queueMicrotask(() => onStream(stream))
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
    access_code: 'fixture-code-' + i, os: 'Windows',
  }))
  const favorites = [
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
  }, locale)
  await page.route('**/v1/**', route => {
    const path = new URL(route.request().url()).pathname
    const fixtures = {
      '/v1/features': { sms_enabled: false, register_enabled: false },
      '/v1/me/devices': { items: devices },
      '/v1/me/favorites': { items: favorites },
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
  await page.route('**/v1/devices/*/access-code:verify', route => {
    verified.push([new URL(route.request().url()).pathname, route.request().postDataJSON()])
    return route.fulfill({ json: { signal_token: 'fixture-once' } })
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
  assert.deepEqual(verified, [['/v1/devices/700001/access-code:verify', { code: 'fixture-code-0' }]])
  const url = new URL(popup.url())
  assert.equal(url.searchParams.get('device'), '700001')
  assert.equal(url.searchParams.get('st'), 'fixture-once')
  assert.doesNotMatch(url.href, /fixture-code|access_code/)
  assert.doesNotMatch(await page.evaluate(() => JSON.stringify(localStorage)), /fixture-code|fixture-once/)
  const handoff = await popup.evaluate(() => JSON.parse(sessionStorage.getItem('quickdesk_remote_handoff__fixture-once')))
  assert.equal(handoff.access_code, 'fixture-code-0')
  assert.equal(await page.evaluate(() => sessionStorage.getItem('quickdesk_remote_handoff__fixture-once')), null)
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
    }
    await control('next').click()
    const lastVideo = page.locator('.wall-tile[data-device="700005"] video')
    await lastVideo.scrollIntoViewIfNeeded()
    await page.waitForFunction(() => !document.querySelector('.wall-tile[data-device="700005"] video').paused)
    await control('prev').click()
    assert.equal(await page.evaluate(() => wallStreams.length), started.length, 'paging reuses the same streams')
    await first.locator('.preview').dblclick()
    assert.equal(await tiles.count(), 1)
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
    await page.evaluate(() => window.dispatchEvent(new StorageEvent('storage', { key: 'quickdesk_user_info' })))
    await waitForStop(page)
    assert.equal(await tiles.count(), 0)
    assert.deepEqual(errors, [])
  })
}

test('large batches require an explicit preview list and can be stopped by selection', async t => {
  const context = await browser.newContext()
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(8000)
  await openWall(page, 'en-US', 7)
  await page.getByTestId('wall-add').click()
  const choices = page.locator('.wall-picker input[type=checkbox]')
  await choices.nth(11).waitFor()
  for (const choice of await choices.all()) await choice.check()
  await page.getByTestId('wall-submit').click()
  await page.getByTestId('wall-start').click()
  const dialog = page.getByRole('dialog')
  assert.equal(await dialog.locator('.wall-picker p').count(), 9)
  assert.equal(await page.evaluate(() => wallStreams.length), 0)
  await dialog.locator('button.primary').click()
  await page.waitForFunction(() => wallStreams.length === 9)
  await page.locator('.wall-tile[data-device="700001"] input').check()
  await page.getByRole('button', { name: 'Stop selected (1)' }).click()
  const live = await page.evaluate(() => wallStreams.filter(s => s.track.readyState === 'live').map(s => s.deviceId))
  assert.equal(live.length, 8)
  assert.ok(!live.includes('700001'))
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
  await page.locator('.wall-picker input[value="700001"]').check()
  await page.getByTestId('wall-submit').click()
  await page.getByTestId('wall-start').click()
  const enter = page.getByRole('button', { name: 'Enter access code', exact: true })
  await enter.click()
  const password = page.locator('dialog input[type=password]')
  await password.fill('local-fixture-only')
  await password.press('Enter')
  await enter.click()
  assert.equal(await password.inputValue(), '')
  assert.deepEqual(requests, ['fixture-code-0', 'local-fixture-only'])
  assert.doesNotMatch(await page.evaluate(() => JSON.stringify([sessionStorage, localStorage])), /local-fixture-only/)
  assert.equal(await page.getByTestId('wall-start').count(), 0)
})
