// Uses only the built admin bundle and intercepted fixture requests.
import assert from 'node:assert/strict'
import { withAdmin, stamp } from './admin-browser.mjs'

await withAdmin(async ({page, errors, visit, origin}) => {
  const supported = ['device.online.changed', 'session.revoked', 'turn.config.changed', 'device.secret.rotated']
  const hook = {
    id:17, name:'门店告警', url:'https://unit.invalid', url_fingerprint:'1020aa77',
    secret_set:true, enabled:true, events:'["device_online","device.online.changed"]'
  }
  const tests = []
  const patches = []
  await page.route(origin + '/v1/admin/webhooks**', async route => {
    const req = route.request()
    const path = new URL(req.url()).pathname
    if (req.method() === 'GET') return route.fulfill({json:{items:[hook],supported_events:supported}})
    if (req.method() === 'PATCH') {
      const patch = req.postDataJSON()
      patches.push(patch)
      if (patch.enabled === false) return route.fulfill({status:500,json:{code:'INTERNAL_ERROR'}})
      return route.fulfill({json:{...hook,...patch}})
    }
    if (req.method() === 'POST' && path === '/v1/admin/webhooks/17/test') {
      tests.push(req.headers()['x-webhook-fingerprint'])
      const result = {delivered:false,reason:'http',http_status:503,recorded:true,last_triggered:stamp}
      return route.fulfill({status:502,json:{code:'WEBHOOK_DELIVERY_FAILED', result}})
    }
    return route.abort()
  })
  await visit('webhooks')
  page.setDefaultTimeout(6000)
  const card = page.locator('.webhooks-page')
  await card.getByText('门店告警').waitFor()
  assert.match(await card.innerText(), /未支持 · device_online/)
  const toggle = card.locator('.el-switch')
  await toggle.click()
  await page.getByText(/保存失败/).waitFor()
  assert.equal(await toggle.locator('[role=switch]').getAttribute('aria-checked'), 'true')
  await card.getByRole('button',{name:'编辑'}).click()
  const editor = page.getByRole('dialog')
  await editor.locator('input[maxlength="100"]').fill('门店通知')
  await editor.locator('.el-dialog__footer .el-button--primary').click()
  await card.getByText('门店通知').waitFor()
  assert.deepEqual(patches, [
    {enabled:false}, {name:'门店通知',enabled:true,events:['device_online','device.online.changed']}
  ])
  await card.getByRole('button',{name:'测试'}).click()
  await page.getByRole('button',{name:'取消'}).click()
  assert.deepEqual(tests, [])
  await card.getByRole('button',{name:'测试'}).click()
  await page.getByRole('button',{name:'发送测试'}).click()
  await card.getByText('HTTP 503').waitFor()
  assert.deepEqual(tests, [hook.url_fingerprint])
  assert.deepEqual(errors, [])
  console.log('Webhook receiver, edit, rollback, cancellation and failed delivery passed')
})
