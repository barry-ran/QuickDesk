import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'
import { createServer } from 'vite'

let browser, server, base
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

async function fixture(t) {
  const context = await browser.newContext()
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(12_000)
  const requests = []
  const row = { id: 'one', role: 'view', expires_at: '2030-12-01T00:00:00Z', remaining: 1, max_uses: 1 }
  let created = false
  await context.route('**/*', route => {
    const req = route.request()
    const url = new URL(req.url())
    if (url.origin === new URL(base).origin) {
      if (url.pathname === '/second-tab') return route.fulfill({ contentType: 'text/html', body: '<p>Local tab</p>' })
      return route.continue()
    }
    if (url.hostname !== 'test.invalid') return route.abort()
    const path = url.pathname
    requests.push([req.method(), path])
    if (path === '/v1/me/devices') return route.fulfill({ json: { items: [
      { device_id: '123', device_name: 'Fixture', online: true, logged_in: true, access_code: 'saved' },
    ] } })
    if (path.endsWith('/invitations') && req.method() === 'POST') {
      created = true
      return route.fulfill({ status: 201, json: { ...row, code: 'QDI1-' + 'a'.repeat(26) } })
    }
    if (path.endsWith('/invitations')) return route.fulfill({ json: { items: created ? [row] : [] } })
    if (path.endsWith('/invitations/one') && req.method() === 'DELETE') {
      created = false
      return route.fulfill({ status: 204 })
    }
    return route.fulfill({ json: { items: [] } })
  })
  await page.addInitScript(() => {
    localStorage.setItem('quickdesk_lang', 'en-US')
    localStorage.setItem('quickdesk_signaling_url', 'wss://test.invalid')
  })
  await page.goto(base + '#/remote')
  await page.getByPlaceholder('Enter access code').waitFor()
  const other = await context.newPage()
  await other.goto(base + 'second-tab')
  await page.bringToFront()
  const login = async () => {
    await page.evaluate(async () => {
      const { updateAuthState } = await import('/src/store/auth.js')
      localStorage.setItem('quickdesk_user_info', JSON.stringify({ id: 7, username: 'owner' }))
      localStorage.setItem('quickdesk_user_access_token', 'fixture')
      updateAuthState()
    })
    await page.locator('.nav-items a[href="#/devices"]').click()
    await page.getByRole('button', { name: 'Invitation' }).click()
  }
  return { page, other, login, requests }
}

test('invitation management, revocation and cross-tab identity invalidation', async t => {
  const { page, other, login, requests } = await fixture(t)
  await login()
  const dialog = page.getByRole('dialog')
  const create = dialog.getByRole('button', { name: 'Create code' })
  await create.click()
  await dialog.locator('code').waitFor()
  page.once('dialog', prompt => prompt.accept())
  await dialog.getByRole('button', { name: 'Revoke' }).click()
  await dialog.locator('code').waitFor({ state: 'detached' })
  assert.ok(requests.some(([method, path]) => method === 'DELETE' && path.endsWith('/invitations/one')))
  await create.click()
  await dialog.locator('code').waitFor()
  await other.evaluate(() => localStorage.setItem('quickdesk_user_info', JSON.stringify({ id: 8 })))
  await dialog.waitFor({ state: 'hidden' })
  assert.equal(await page.locator('dialog code').count(), 0)
  assert.equal(await page.evaluate(() => JSON.stringify(localStorage).includes('QDI1-')), false)
})

test('a late invitation response cannot reopen a previous server or account', async t => {
  const { page, other, login } = await fixture(t)
  await login()
  await page.evaluate(async () => {
    const { userApi } = await import('/src/api/userApi.js')
    userApi.createInvitation = () => new Promise(resolve => { window.reply = resolve })
  })
  await page.getByRole('button', { name: 'Create code' }).click()
  await page.waitForFunction(() => !!window.reply)
  await other.evaluate(() => localStorage.setItem('quickdesk_signaling_url', 'wss://other.invalid'))
  await page.getByRole('dialog').waitFor({ state: 'hidden' })
  await page.evaluate(() => window.reply({ ok: true, data: { id: 'late', code: 'fixture-late' } }))
  assert.equal(await page.locator('dialog code').count(), 0)
})

test('editing either connection field invalidates pending verification even if the network ignores abort', async t => {
  const { page } = await fixture(t)
  await page.evaluate(async () => {
    const { userApi } = await import('/src/api/userApi.js')
    window.attempts = []
    window.open = url => window.attempts.push(url)
    userApi.verifyAccessCode = () => new Promise(resolve => { window.reply = resolve })
  })
  const id = page.getByLabel('Device ID or LAN IP')
  const secret = page.getByPlaceholder('Enter access code')
  const connect = page.getByRole('button', { name: 'Connect', exact: true })
  for (const changeId of [true, false]) {
    await id.fill('123456789')
    await secret.fill('QDI1-' + '1'.repeat(26))
    await connect.click()
    await page.waitForFunction(() => !!window.reply)
    if (changeId) {
      await id.fill('987654321')
      assert.equal(await secret.inputValue(),'')
    }
    else await secret.fill('QDI1-' + '2'.repeat(26))
    const value = await secret.inputValue()
    await page.evaluate(() => {
      window.reply({ ok: true, data: { signal_token: 'fixture', invite_role: 'view' } })
      window.reply = null
    })
    assert.equal(await secret.inputValue(), value)
    assert.deepEqual(await page.evaluate(() => window.attempts), [])
  }
})
