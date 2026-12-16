import assert from 'node:assert/strict'
import test from 'node:test'
import { withAdmin, stamp } from './admin-browser.mjs'
import { zh, en } from '../src/i18n/management.js'

test('management translations match', () => {
  assert.deepEqual(Object.keys(zh).sort(), Object.keys(en).sort())
})

test('account creation, status, cursor rollback and filtered audit export', async () => {
  await withAdmin(async ({ page, visit, errors, origin }) => {
    page.setDefaultTimeout(5000)
    const writes = []
    const reads = []
    let failNext = true
    let legacy = false
    const account = {
      id: 31, username: 'DemoAccount', phone: '', email: '', level: 'V2',
      device_count: 5, channel_type: '全球', status: true, created_at: stamp,
    }
    await page.route(origin + '/v1/admin/users**', async route => {
      const request = route.request()
      const url = new URL(request.url())
      const params = Object.fromEntries(url.searchParams)
      if (request.method() !== 'GET') {
        writes.push({ method: request.method(), body: request.postDataJSON() })
        return route.fulfill({ json: { status: 'ok' } })
      }
      if (url.pathname.endsWith('/details')) {
        return route.fulfill({ json: { user: account, sessions_available: false, devices: [], connection_history: [] } })
      }
      reads.push(params)
      if (legacy) {
        return route.fulfill({ json: { users: [{
          id: 34, username: 'LegacyAccount', phone: '', email: 'legacy@example.invalid', level: 'V1',
          deviceCount: 7, channelType: '全球', status: true, createdAt: stamp,
        }] } })
      }
      if (params.cursor === 'next' && failNext) {
        failNext = false
        return route.fulfill({ status: 503, json: { code: 'UNAVAILABLE' } })
      }
      const data = params.cursor ? { ...account, id: 30, username: 'SecondPage' } : account
      return route.fulfill({ json: { items: [data], total: 2, next_cursor: params.cursor ? '' : 'next' } })
    })
    const audit = []
    await page.route(origin + '/v1/admin/audit-logs**', async route => {
      const url = new URL(route.request().url())
      audit.push(Object.fromEntries(url.searchParams))
      if (url.pathname.endsWith(':export')) {
        return route.fulfill({ body: 'id,action\n1,user.create', contentType: 'text/csv' })
      }
      return route.fulfill({ json: {
        items: [{ id: 1, action: 'user.create', created_at: stamp, admin_id: 9, admin_username: '' }], total: 1,
      } })
    })
    await visit('users')
    const button = name => page.getByRole('button', { name, exact: true })
    await page.getByText('DemoAccount', { exact: true }).first().waitFor()
    await button('下一页').click()
    await button('重新加载').click()
    await button('下一页').click()
    await page.getByText('SecondPage', { exact: true }).first().waitFor()
    await button('上一页').click()
    await page.getByText('DemoAccount', { exact: true }).first().waitFor()
    assert.deepEqual(reads.map(p => p.cursor), [undefined, 'next', undefined, 'next', undefined])

    await page.locator('.users-page .el-table__body .el-switch').first().click()
    await page.locator('.el-message-box').getByRole('button', { name: '取消' }).click()
    assert.equal(writes.length, 0)
    await button('新增用户').click()
    const dialog = page.locator('.el-dialog:visible')
    const field = label => dialog.locator('.el-form-item').filter({ hasText: label })
    await field('用户名').locator('input').fill('FreshAccount')
    await field('密码').locator('input').fill('DemoSecret123')
    await field('设备数量').locator('input').fill('8')
    await dialog.locator('.el-switch').click()
    await dialog.getByRole('button', { name: '确定' }).click()
    await dialog.waitFor({ state: 'hidden' })
    assert.equal(writes[0].method, 'POST')
    assert.equal(writes[0].body.device_count, 8)
    assert.equal(writes[0].body.status, false)
    assert.equal(writes[0].body.id, undefined)

    await page.locator('.users-page .el-table__body').getByRole('button', { name: '编辑' }).first().click()
    await field('设备数量').locator('input').fill('0')
    await dialog.getByRole('button', { name: '确定' }).click()
    await dialog.waitFor({ state: 'hidden' })
    assert.deepEqual(writes[1], { method: 'PATCH', body: { device_count: 0 } })

    await page.getByText('DemoAccount', { exact: true }).first().click()
    await page.getByText(zh.sessionUnavailable).waitFor()
    await visit('audit-logs')
    await page.getByText('#9', { exact: true }).first().waitFor()
    await page.locator('.audit-page .filter-bar .el-select').first().click()
    await page.locator('.el-select-dropdown__item:visible').filter({ hasText: '创建用户' }).first().click()
    const actor = page.getByPlaceholder(zh.actorHint)
    await actor.fill('#9')
    await Promise.all([
      page.waitForResponse(res => res.url().includes('admin=%239')),
      actor.press('Enter'),
    ])
    await page.getByPlaceholder('开始日期').click()
    const day = page.locator('.el-date-range-picker__content.is-left td.available:not(.prev-month):not(.next-month)').first()
    await day.click()
    await Promise.all([
      page.waitForResponse(res => res.url().includes('date_before=')),
      day.click(),
    ])
    const filtered = audit.at(-1)
    assert.equal(Date.parse(filtered.date_before) - Date.parse(filtered.date_from), 86400000)
    await button(zh.exportMatching).hover()
    await Promise.all([
      page.waitForEvent('download'),
      page.locator('.el-dropdown-menu__item:visible').filter({ hasText: 'CSV' }).first().click(),
    ])
    assert.equal(audit.at(-1).date_from, filtered.date_from)
    assert.equal(audit.at(-1).date_before, filtered.date_before)
    assert.equal(audit.at(-1).format, 'csv')
    assert.equal(audit.at(-1).admin, '#9')
    assert.equal(audit.at(-1).action, 'user.create')
    assert.equal(audit.at(-1).cursor, undefined)
    await page.setViewportSize({ width: 390, height: 810 })
    await page.locator('.audit-list article').first().waitFor()
    assert.equal(await page.locator('.audit-list article').first().locator('strong').innerText(), zh.event_user_create)
    legacy = true
    await visit('users')
    const row = page.locator('.small-account').first()
    await row.getByText('LegacyAccount').waitFor()
    assert.match(await row.innerText(), /全球.*7/)
    await button('新增用户').click()
    const box = await dialog.locator('.el-dialog__footer').boundingBox()
    assert.ok(box && box.y + box.height <= 810)
    await dialog.getByRole('button', { name: '取消' }).click()
    await visit('users/31')
    await page.getByText(zh.sessionUnavailable).waitFor()
    assert.equal(await page.locator('.app-main').evaluate(el => el.scrollWidth <= el.clientWidth), true)
    assert.deepEqual(errors, [])
  })
})
