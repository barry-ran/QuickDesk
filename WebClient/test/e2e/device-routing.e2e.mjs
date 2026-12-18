import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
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
  browser = await chromium.launch({ headless: true,
    executablePath: process.env.QD_BROWSER_EXECUTABLE || process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE })
})
after(async () => { await browser?.close(); await server?.close() })

async function fixture(t, { storageFailure = false, pending } = {}) {
  const context = await browser.newContext()
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(8000)
  const calls = []
  const devices = [
    { device_id: '100000001', device_name: 'First', online: true, logged_in: true, access_code: 'old' },
    { device_id: '100000002', device_name: 'Second', online: true, logged_in: true },
    { device_id: '100000003', device_name: 'Third', online: false, logged_in: false },
    { device_id: '100000004', device_name: 'Fourth', online: true, logged_in: false },
    { device_id: '100000005', device_name: 'Fifth', logged_in: true },
  ]
  const favorites = devices.map(({ device_id, device_name }) => ({
    device_id, device_name: 'Saved ' + device_name,
    access_password: device_id === '100000001' ? '' : 'old',
  }))
  favorites.push({ device_id: '100000006', device_name: 'Other', access_password: 'old' })
  await context.routeWebSocket('wss://fixture.invalid/**', () => {})
  await context.route('**/*', async route => {
    const request = route.request()
    const url = new URL(request.url())
    if (url.origin === new URL(base).origin) return route.continue()
    if (url.hostname !== 'fixture.invalid') return route.abort()
    const path = url.pathname
    if (path === '/v1/me') return route.fulfill({ json: { id: 7, username: 'Owner' } })
    if (path === '/v1/me/devices') {
      await pending
      return route.fulfill({ json: { items: devices } })
    }
    if (path === '/v1/me/favorites') return route.fulfill({ json: { items: favorites } })
    if (path.endsWith('/access/capabilities')) {
      return route.fulfill({ json: { version: 2, online: true, host_supported: true } })
    }
    if (request.method() === 'POST') {
      calls.push([path, request.postDataJSON()?.role])
      return route.fulfill({ status: 403, json: { code: 'FORBIDDEN' } })
    }
    return route.fulfill({ json: { items: [] } })
  })
  await page.addInitScript(broken => {
    if (broken) indexedDB.open = () => { throw new DOMException('Denied', 'SecurityError') }
    localStorage.setItem('quickdesk_lang', 'en-US')
    localStorage.setItem('quickdesk_signaling_url', 'wss://fixture.invalid')
    localStorage.setItem('quickdesk_user_info', '{"id":7}')
    localStorage.setItem('quickdesk_user_access_token', 'fixture')
  }, storageFailure)
  await page.goto(base + '#/devices')
  const row = name => page.locator('.device-item').filter({ has: page.getByText(name, { exact: true }) })
  const action = (name, button = 'Connect') => row(name).getByRole('button', { name: button, exact: true })
  await action('Saved Second').waitFor()
  return { page, action, calls }
}

test('favorites wait for ownership and use account grants even with an obsolete password', async t => {
  const list = Promise.withResolvers()
  const { page, action, calls } = await fixture(t, { pending: list.promise })
  try {
    assert.equal(await page.locator('.device-status').count(), 0)
    assert.ok(await action('Saved Second').isDisabled())
  } finally {
    list.resolve()
  }
  for (const [name, button] of [['First', 'Connect'], ['Saved First', 'View only'], ['Saved Second', 'Files only']]) {
    const response = page.waitForResponse(r => r.url().endsWith('/access/connect'))
    await action(name, button).click()
    await response
  }
  assert.deepEqual(calls, [
    ['/v1/me/devices/100000001/access/connect', 'control'],
    ['/v1/me/devices/100000001/access/connect', 'view'],
    ['/v1/me/devices/100000002/access/connect', 'file'],
  ])
  for (const name of ['Third', 'Fourth', 'Fifth']) {
    assert.equal(await action(name).count(), 0)
    assert.ok(await action('Saved ' + name).isDisabled())
  }
  await page.evaluate(async () => {
    const { userSync } = await import('/src/api/userSync.js')
    userSync._lastCheck = Date.now() - 120_000
    userSync._notifyStatus()
  })
  await page.locator('.device-status.unknown').first().waitFor()
  assert.equal(await action('First').count(), 0)
  assert.ok(await action('Saved First').isDisabled())
})

test('a trust storage failure blocks saved passwords but not account access', async t => {
  const { page, action, calls } = await fixture(t, { storageFailure: true })
  await action('First').waitFor()
  assert.ok(await action('Other').isDisabled())
  const response = page.waitForResponse(r => r.url().endsWith('/access/connect'))
  await action('Saved First').click()
  await response
  assert.deepEqual(calls, [['/v1/me/devices/100000001/access/connect', 'control']])
  await page.evaluate(() => {
    delete indexedDB.open
    window.dispatchEvent(new Event('focus'))
  })
  const verified = page.waitForResponse(r => r.url().endsWith('/access-code:verify'))
  await action('Other').click()
  await verified
  assert.equal(calls.at(-1)[0], '/v1/devices/100000006/access-code:verify')
})
