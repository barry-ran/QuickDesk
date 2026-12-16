import assert from 'node:assert/strict'
import test from 'node:test'
import { withAdmin, stamp } from './admin-browser.mjs'
import { zh } from '../src/i18n/management.js'

test('group search, explicit clears, named deletion and device links work on compact and wide screens', async () => {
  await withAdmin(async ({ page, visit, errors, origin }) => {
    const groups = [
      { id: 7, name: '华东门店', color: '#2762dc', deviceCount: 9, createdAt: stamp, description: '收银终端' },
      { id: 38, name: '仓储', color: '#00897b', deviceCount: 0, createdAt: stamp, description: '' },
    ]
    const writes = []
    await page.route(origin + '/v1/admin/groups**', async route => {
      const request = route.request()
      const method = request.method()
      if (method === 'GET') return route.fulfill({ json: { groups } })
      const id = Number(new URL(request.url()).pathname.split('/').at(-1))
      const data = request.postDataJSON()
      writes.push({ method, id, data })
      if (method === 'PATCH') {
        const row = groups.find(g => g.id === id)
        Object.assign(row, data)
        return route.fulfill({ json: row })
      }
      if (method === 'POST') groups.push({ id: 42, ...data, deviceCount: 0, createdAt: stamp })
      if (method === 'DELETE') groups.splice(groups.findIndex(g => g.id === id), 1)
      return route.fulfill({ json: { status: 'ok' } })
    })
    await visit('device-groups')
    const search = page.getByPlaceholder(zh.groupSearch)
    const button = name => page.getByRole('button', { name, exact: true })
    const dialog = page.locator('.group-page .el-dialog:visible')
    await search.fill('收银终端')
    await page.getByText('华东门店', { exact: true }).first().waitFor()
    assert.equal(await page.locator('.group-page .el-table__row').count(), 1)
    await button('编辑').click()
    await dialog.locator('textarea').fill('')
    await dialog.getByRole('button', { name: '保存' }).click()
    await dialog.waitFor({ state: 'hidden' })
    assert.deepEqual(writes[0], { method: 'PATCH', id: 7, data: { description: '' } })

    await button('新增分组').click()
    const input = dialog.locator('input.el-input__inner').first()
    const save = dialog.getByRole('button', { name: '保存' })
    await input.fill('   ')
    await save.click()
    await dialog.getByText(zh.groupRequired).waitFor()
    await input.fill(' 华东门店 ')
    await save.click()
    await dialog.getByText(zh.groupDuplicate).waitFor()
    assert.equal(writes.length, 1)
    await input.fill(' 测试分组 ')
    await save.click()
    await dialog.waitFor({ state: 'hidden' })
    assert.equal(writes[1].data.name, '测试分组')

    await page.setViewportSize({ width: 390, height: 810 })
    await search.fill('#42')
    const row = page.locator('.group-list article').first()
    await row.getByText('测试分组').waitFor()
    await row.getByRole('button', { name: '删除' }).click()
    const confirm = page.locator('.el-message-box')
    await confirm.getByText(/测试分组.*#42/).waitFor()
    await confirm.getByRole('button', { name: '取消' }).click()
    assert.equal(writes.length, 2)
    await row.getByRole('button', { name: '删除' }).click()
    await confirm.getByRole('button', { name: '删除', exact: true }).click()
    await page.getByText(zh.noMatching).waitFor()
    assert.equal(writes[2].id, 42)
    await search.fill('#7')
    await row.getByText('华东门店').waitFor()
    assert.equal(await page.locator('.app-main').evaluate(el => el.scrollWidth <= el.clientWidth), true)
    assert.match(await row.locator('.members').innerText(), /9/)
    await Promise.all([
      page.waitForRequest(r => new URL(r.url()).pathname === '/v1/admin/devices' && new URL(r.url()).searchParams.get('group_id') === '7'),
      row.locator('.members').click(),
    ])
    assert.match(page.url(), /devices\?group_id=7/)
    assert.deepEqual(errors, [])
  })
})
